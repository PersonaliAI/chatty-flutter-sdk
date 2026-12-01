import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'chatty_api.dart';
import 'chatty_session.dart';

enum ChattyRole { user, assistant, agent }

class ChattyMessage {
  final String id;
  final ChattyRole role;
  final String text;
  final String createdAt;
  final String? fileUrl;

  ChattyMessage({
    String? id,
    required this.role,
    required this.text,
    String? createdAt,
    this.fileUrl,
  })  : id = id ?? _randomId(),
        createdAt = createdAt ?? DateTime.now().toUtc().toIso8601String();

  ChattyMessage copyWith({String? text}) => ChattyMessage(
        id: id,
        role: role,
        text: text ?? this.text,
        createdAt: createdAt,
        fileUrl: fileUrl,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'role': role.name,
        'text': text,
        'createdAt': createdAt,
        if (fileUrl != null) 'fileUrl': fileUrl,
      };

  factory ChattyMessage.fromJson(Map<String, dynamic> json) {
    return ChattyMessage(
      id: json['id'] as String? ?? _randomId(),
      role: ChattyRole.values.firstWhere(
        (r) => r.name == (json['role'] as String? ?? 'user'),
        orElse: () => ChattyRole.user,
      ),
      text: json['text'] as String? ?? '',
      createdAt: json['createdAt'] as String?,
      fileUrl: (json['fileUrl'] as String?)?.isNotEmpty == true ? json['fileUrl'] as String : null,
    );
  }

  static String _randomId() {
    final r = Random.secure();
    const chars = '0123456789abcdef';
    return List.generate(32, (_) => chars[r.nextInt(chars.length)]).join();
  }
}

/// Drives a full Chatty conversation: loads bot theme/config, manages the
/// persistent session id & visitor credential, sends messages (with SSE
/// streaming), and polls for human-agent replies every 4s — the native-SDK
/// equivalent of widget.js's embed iframe lifecycle.
class ChattyController extends ChangeNotifier {
  final String botId;
  final String baseUrl;
  final String? host;
  final String hostKey;
  final Duration pollInterval;
  final String visitorTimezone;
  final void Function(ChattyMessage message)? onMessage;

  late final ChattyClient _client;
  final bool _ownsClient;
  final ChattyStorage? _storage;
  String? _sessionId;
  String _lastPollAt = DateTime.now().toUtc().toIso8601String();
  Timer? _pollTimer;
  bool _polling = false;
  bool _disposed = false;

  ChattyTheme? theme;
  bool ready = false;
  List<ChattyMessage> messages = [];
  bool sending = false;
  bool aiPaused = false;
  String? error;

  /// Active conversation session id once initialized.
  String? get sessionId => _sessionId;

  /// Active credentialed visitor token, if authenticated via [identify].
  String? get visitorToken => _client.visitorToken;

  ChattyController({
    required this.botId,
    this.baseUrl = chattyDefaultBaseUrl,
    this.host,
    this.hostKey = 'app',
    this.pollInterval = const Duration(seconds: 4),
    String? visitorTimezone,
    this.onMessage,
    ChattyClient? client,
    http.Client? httpClient,
    ChattyStorage? storage,
  })  : visitorTimezone =
            (visitorTimezone != null && visitorTimezone.trim().isNotEmpty) ? visitorTimezone.trim() : 'UTC',
        _ownsClient = client == null,
        _storage = storage {
    _client = client ?? ChattyClient(botId, baseUrl: baseUrl, host: host, client: httpClient);
    _init();
  }

  String get _msgPrefsKey => 'chatty_msgs_${botId}_$hostKey';

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<String> _ensureAnonymousIdentity({
    bool newConversation = false,
    bool forceNewFallback = false,
  }) async {
    try {
      final identity = await _client.ensureIdentity(newConversation: newConversation);
      if (identity.sessionId.isNotEmpty && identity.visitorToken.isNotEmpty) {
        await ChattySession.setVisitorToken(
          botId,
          identity.visitorToken,
          hostKey: hostKey,
          storage: _storage,
        );
        await ChattySession.setSessionId(
          botId,
          identity.sessionId,
          hostKey: hostKey,
          storage: _storage,
        );
        return identity.sessionId;
      }
    } catch (_) {
      // Fall back to local session ID when offline or targeting legacy backends
      // without POST /api/widget/identity.
    }
    if (forceNewFallback) {
      return ChattySession.newSession(botId, hostKey: hostKey, storage: _storage);
    }
    return ChattySession.getOrCreateSessionId(botId, hostKey: hostKey, storage: _storage);
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;

    final cachedJson = prefs.getString(_msgPrefsKey);
    if (cachedJson != null) {
      try {
        final arr = jsonDecode(cachedJson) as List<dynamic>;
        messages = arr.map((e) => ChattyMessage.fromJson(e as Map<String, dynamic>)).toList();
      } catch (_) {
        messages = [];
      }
    }
    _notify();

    try {
      final savedToken = await ChattySession.getVisitorToken(
        botId,
        hostKey: hostKey,
        storage: _storage,
      );
      if (_disposed) return;
      if (savedToken != null && _client.visitorToken == null) {
        _client.setVisitorToken(savedToken);
      }

      final savedSessionId = await ChattySession.getSessionId(
        botId,
        hostKey: hostKey,
        storage: _storage,
      );
      if (_disposed) return;

      final fetchedTheme = await _client.getTheme();
      if (_disposed) return;

      // Bootstrap a credentialed anonymous `ci-` session (`X-Chatty-Visitor`) whenever
      // either sessionId or visitorToken is absent so live-agent polling never hits 401.
      if (savedSessionId == null || _client.visitorToken == null) {
        _sessionId = await _ensureAnonymousIdentity();
      } else {
        _sessionId = savedSessionId;
      }
      if (_disposed) return;

      final welcome = fetchedTheme.welcomeMessage != null && fetchedTheme.welcomeMessage!.isNotEmpty
          ? [ChattyMessage(id: 'welcome', role: ChattyRole.assistant, text: fetchedTheme.welcomeMessage!)]
          : <ChattyMessage>[];
      final wasEmpty = messages.isEmpty;
      if (wasEmpty) messages = welcome;
      theme = fetchedTheme;
      ready = true;
      _notify();
      if (wasEmpty && welcome.isNotEmpty) await _persistMessages(messages);
      if (_disposed) return;
      _startPolling();
    } catch (e) {
      if (_disposed) return;
      error = e.toString();
      _notify();
    }
  }

  Future<void> _persistMessages(List<ChattyMessage> msgs) async {
    if (_disposed) return;
    final toStore = msgs.length > 100 ? msgs.sublist(msgs.length - 100) : msgs;
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    await prefs.setString(_msgPrefsKey, jsonEncode(toStore.map((m) => m.toJson()).toList()));
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) => _pollOnce());
  }

  /// Executes a single non-overlapping poll cycle.
  @visibleForTesting
  Future<void> pollNow() => _pollOnce();

  Future<void> _pollOnce() async {
    final sid = _sessionId;
    if (_disposed || _polling || sid == null) return;
    _polling = true;
    try {
      final res = await _client.poll(sid, _lastPollAt);
      if (_disposed) return;
      if (res.messages.isNotEmpty) {
        _lastPollAt = res.messages.last.createdAt;
        final newMsgs = res.messages
            .map((m) {
              final sender = m.sender.trim().toLowerCase();
              final role = (sender == 'human' || sender == 'agent')
                  ? ChattyRole.agent
                  : ChattyRole.assistant;
              return ChattyMessage(
                role: role,
                text: m.content,
                createdAt: m.createdAt,
              );
            })
            .toList();
        messages = [...messages, ...newMsgs];
        await _persistMessages(messages);
        if (_disposed) return;
        aiPaused = res.aiPaused;
        _notify();
        for (final m in newMsgs) {
          if (_disposed) break;
          onMessage?.call(m);
        }
      } else if (aiPaused != res.aiPaused) {
        aiPaused = res.aiPaused;
        _notify();
      }
    } catch (_) {
      // silent — polling failures shouldn't surface as user-facing errors
    } finally {
      _polling = false;
    }
  }

  /// Exchanges a host-signed identity JWT for a credentialed visitor session
  /// (`POST /api/widget/identity`) and binds all subsequent requests via `X-Chatty-Visitor`.
  Future<ChattyIdentity> identify(String identityToken) async {
    final identity = await _client.identify(identityToken);
    if (_disposed) return identity;
    if (identity.visitorToken.isNotEmpty) {
      await ChattySession.setVisitorToken(
        botId,
        identity.visitorToken,
        hostKey: hostKey,
        storage: _storage,
      );
    }
    if (identity.sessionId.isNotEmpty) {
      await ChattySession.setSessionId(
        botId,
        identity.sessionId,
        hostKey: hostKey,
        storage: _storage,
      );
      _sessionId = identity.sessionId;
    }
    if (_disposed) return identity;

    final welcome = theme?.welcomeMessage != null && theme!.welcomeMessage!.isNotEmpty
        ? [ChattyMessage(id: 'welcome', role: ChattyRole.assistant, text: theme!.welcomeMessage!)]
        : <ChattyMessage>[];
    messages = welcome;
    aiPaused = false;
    error = null;
    _lastPollAt = DateTime.now().toUtc().toIso8601String();
    _notify();
    await _persistMessages(welcome);
    return identity;
  }

  /// Revokes the active visitor credential (`POST /api/widget/identity/logout`),
  /// clears stored tokens, and immediately bootstraps a fresh anonymous `ci-` session.
  Future<void> logout() async {
    try {
      await _client.logout();
    } catch (_) {
      // Always clear local credentials even if the network call fails.
    } finally {
      await ChattySession.clearSession(botId, hostKey: hostKey, storage: _storage);
    }
    if (_disposed) return;
    await clearChat();
  }

  /// Registers a native/OneSignal push token bound to the active bot & session.
  Future<Map<String, dynamic>> registerPushToken({
    String? externalId,
    String? subscriptionId,
    String platform = 'flutter',
    String channel = 'push',
    Map<String, dynamic> metadata = const {},
  }) {
    return _client.registerPushToken(
      sessionId: _sessionId,
      externalId: externalId,
      subscriptionId: subscriptionId,
      platform: platform,
      channel: channel,
      metadata: metadata,
    );
  }

  /// Submits per-message thumbs feedback (`'up'` or `'down'`).
  Future<void> submitFeedback(String rating) async {
    final sid = _sessionId;
    if (sid == null) return;
    await _client.submitFeedback(sid, rating);
  }

  /// Submits post-chat CSAT feedback (1..5 stars + optional comment).
  Future<void> submitCsat(int rating, {String? comment}) async {
    final sid = _sessionId;
    if (sid == null) return;
    await _client.submitCsat(sid, rating, comment: comment);
  }

  Future<void> sendTextStream(String text) async {
    final trimmed = text.trim();
    final sid = _sessionId;
    if (_disposed || sid == null || trimmed.isEmpty) return;

    final userMsg = ChattyMessage(role: ChattyRole.user, text: trimmed);
    final assistantId = ChattyMessage._randomId();
    final placeholder = ChattyMessage(id: assistantId, role: ChattyRole.assistant, text: '');

    messages = [...messages, userMsg, placeholder];
    sending = true;
    error = null;
    _notify();
    // Persist user turn before streaming; assistant text is persisted once after completion.
    await _persistMessages(messages.where((m) => m.id != assistantId).toList());
    if (_disposed) return;

    var receivedTokens = false;
    try {
      final result = await _client.sendMessageStream(
        sid,
        trimmed,
        visitorTimezone: visitorTimezone,
        onToken: (token) {
          if (_disposed) return;
          receivedTokens = true;
          messages = messages
              .map((m) => m.id == assistantId ? m.copyWith(text: m.text + token) : m)
              .toList();
          _notify();
        },
        onPaused: () {
          if (_disposed) return;
          aiPaused = true;
          _notify();
        },
      );
      if (_disposed) return;

      if (result.aiPaused) {
        aiPaused = true;
      }

      // Sync canonical reply from done event if provided and non-empty.
      if (result.reply.isNotEmpty) {
        messages = messages
            .map((m) => m.id == assistantId ? m.copyWith(text: result.reply) : m)
            .toList();
      } else if (!receivedTokens) {
        // Remove empty placeholder if the stream ended with no text (e.g. silent pause).
        messages = messages.where((m) => m.id != assistantId).toList();
      }

      // Persist once after streaming completes (not on every token).
      await _persistMessages(messages);
      if (_disposed) return;
      _notify();

      final finished = messages.where((m) => m.id == assistantId).firstOrNull;
      if (finished != null && finished.text.isNotEmpty) {
        onMessage?.call(finished);
      }
    } catch (e) {
      if (_disposed) return;
      if (e is ChattyRateLimitException ||
          e is ChattyDomainNotAllowedException ||
          e is ChattyStreamException) {
        messages = messages.where((m) => m.id != assistantId).toList();
        await _persistMessages(messages);
        if (_disposed) return;
        error = e.toString();
        _notify();
      } else {
        // Remove the user + partial assistant turn and fall back to non-streaming POST /chat.
        messages = messages.where((m) => m.id != userMsg.id && m.id != assistantId).toList();
        await _persistMessages(messages);
        if (_disposed) return;
        _notify();
        await sendText(trimmed);
      }
    } finally {
      if (!_disposed) {
        sending = false;
        _notify();
      }
    }
  }

  Future<void> sendText(String text) async {
    final trimmed = text.trim();
    final sid = _sessionId;
    if (_disposed || sid == null || trimmed.isEmpty) return;

    messages = [...messages, ChattyMessage(role: ChattyRole.user, text: trimmed)];
    sending = true;
    error = null;
    _notify();
    await _persistMessages(messages);
    if (_disposed) return;

    try {
      final res = await _client.sendMessage(sid, trimmed, visitorTimezone: visitorTimezone);
      if (_disposed) return;
      aiPaused = res.aiPaused;
      if (!res.aiPaused && res.reply.isNotEmpty) {
        final reply = ChattyMessage(role: ChattyRole.assistant, text: res.reply);
        messages = [...messages, reply];
        await _persistMessages(messages);
        if (_disposed) return;
        onMessage?.call(reply);
      }
      _notify();
    } catch (e) {
      if (_disposed) return;
      error = e.toString();
      _notify();
    } finally {
      if (!_disposed) {
        sending = false;
        _notify();
      }
    }
  }

  /// Clears the local conversation and bootstraps a fresh credentialed session —
  /// the native equivalent of web's header "clear chat" button.
  Future<void> clearChat() async {
    if (_disposed) return;
    final hasActiveToken = _client.visitorToken != null && _client.visitorToken!.isNotEmpty;
    _sessionId = await _ensureAnonymousIdentity(
      newConversation: hasActiveToken,
      forceNewFallback: true,
    );
    if (_disposed) return;
    final welcome = theme?.welcomeMessage != null && theme!.welcomeMessage!.isNotEmpty
        ? [ChattyMessage(id: 'welcome', role: ChattyRole.assistant, text: theme!.welcomeMessage!)]
        : <ChattyMessage>[];
    messages = welcome;
    aiPaused = false;
    error = null;
    _notify();
    await _persistMessages(welcome);
    if (_disposed) return;
    _lastPollAt = DateTime.now().toUtc().toIso8601String();
  }

  /// Uploads a recorded voice note for server-side transcription (mic
  /// button). Errors are swallowed to null since a failed transcription
  /// shouldn't surface as a chat error banner.
  Future<String?> transcribeVoiceNote(XFile file, String mimeType) async {
    try {
      final text = await _client.transcribe(file, mimeType);
      return text.trim().isNotEmpty ? text : null;
    } catch (_) {
      return null;
    }
  }

  /// Uploads a recorded voice note from raw bytes for server-side transcription.
  Future<String?> transcribeVoiceBytes(
    Uint8List bytes, {
    required String filename,
    required String mimeType,
  }) async {
    try {
      final text = await _client.transcribeBytes(bytes, filename: filename, mimeType: mimeType);
      return text.trim().isNotEmpty ? text : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> sendImage(XFile file, String mimeType, {String caption = ''}) async {
    final sid = _sessionId;
    if (_disposed || sid == null) return;
    messages = [...messages, ChattyMessage(role: ChattyRole.user, text: caption, fileUrl: file.path)];
    sending = true;
    error = null;
    _notify();
    await _persistMessages(messages);
    if (_disposed) return;

    try {
      final res = await _client.sendMedia(sid, file, mimeType, text: caption, visitorTimezone: visitorTimezone);
      if (_disposed) return;
      aiPaused = res.aiPaused;
      if (!res.aiPaused && res.reply.isNotEmpty) {
        final reply = ChattyMessage(role: ChattyRole.assistant, text: res.reply);
        messages = [...messages, reply];
        await _persistMessages(messages);
        if (_disposed) return;
        onMessage?.call(reply);
      }
      _notify();
    } catch (e) {
      if (_disposed) return;
      error = e.toString();
      _notify();
    } finally {
      if (!_disposed) {
        sending = false;
        _notify();
      }
    }
  }

  Future<void> sendImageBytes(
    Uint8List bytes, {
    required String filename,
    required String mimeType,
    String caption = '',
    String? previewUrl,
  }) async {
    final sid = _sessionId;
    if (_disposed || sid == null) return;
    messages = [...messages, ChattyMessage(role: ChattyRole.user, text: caption, fileUrl: previewUrl)];
    sending = true;
    error = null;
    _notify();
    await _persistMessages(messages);
    if (_disposed) return;

    try {
      final res = await _client.sendMediaBytes(
        sid,
        bytes,
        filename: filename,
        mimeType: mimeType,
        text: caption,
        visitorTimezone: visitorTimezone,
      );
      if (_disposed) return;
      aiPaused = res.aiPaused;
      if (!res.aiPaused && res.reply.isNotEmpty) {
        final reply = ChattyMessage(role: ChattyRole.assistant, text: res.reply);
        messages = [...messages, reply];
        await _persistMessages(messages);
        if (_disposed) return;
        onMessage?.call(reply);
      }
      _notify();
    } catch (e) {
      if (_disposed) return;
      error = e.toString();
      _notify();
    } finally {
      if (!_disposed) {
        sending = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    if (_ownsClient) {
      _client.close();
    }
    super.dispose();
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
