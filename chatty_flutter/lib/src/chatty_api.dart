import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

const String chattyDefaultBaseUrl = 'https://api.chatty.personaliai.com';

/// One section's optional bg/text/icon hex overrides — mirrors
/// SectionColorsInput in bots_api.py / WidgetColorScheme in
/// chatty/src/lib/color-contrast.ts.
class ChattySectionColors {
  final String? bg;
  final String? text;
  final String? icon;

  const ChattySectionColors({this.bg, this.text, this.icon});

  factory ChattySectionColors.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ChattySectionColors();
    return ChattySectionColors(
      bg: json['bg'] as String?,
      text: json['text'] as String?,
      icon: json['icon'] as String?,
    );
  }
}

/// Per-element color overrides set via the dashboard's widget customizer (or
/// the MCP `customize_widget_styling` tool) — mirrors WidgetColorScheme in
/// chatty/src/lib/color-contrast.ts and buildColorSchemeCss's !important
/// rules exactly: when a section's bg+text are both set, it silently wins
/// over the design preset's own colors, same as on web.
class ChattyColorScheme {
  final ChattySectionColors? header;
  final ChattySectionColors? botBubble;
  final ChattySectionColors? userBubble;
  final ChattySectionColors? inputBar;
  final ChattySectionColors? sendBtn;
  final ChattySectionColors? launcher;

  const ChattyColorScheme({
    this.header,
    this.botBubble,
    this.userBubble,
    this.inputBar,
    this.sendBtn,
    this.launcher,
  });

  factory ChattyColorScheme.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ChattyColorScheme();
    final sendBtnJson =
        (json['sendBtn'] ?? json['sendButton']) as Map<String, dynamic>?;
    return ChattyColorScheme(
      header: ChattySectionColors.fromJson(json['header'] as Map<String, dynamic>?),
      botBubble: ChattySectionColors.fromJson(json['botBubble'] as Map<String, dynamic>?),
      userBubble: ChattySectionColors.fromJson(json['userBubble'] as Map<String, dynamic>?),
      inputBar: ChattySectionColors.fromJson(json['inputBar'] as Map<String, dynamic>?),
      sendBtn: ChattySectionColors.fromJson(sendBtnJson),
      launcher: ChattySectionColors.fromJson(json['launcher'] as Map<String, dynamic>?),
    );
  }
}

class ChattyTheme {
  final String? name;
  final String? primaryColor;
  final String? widgetStyle;
  final String? logoUrl;
  final String? welcomeMessage;
  final String? sendButtonStyle;
  final List<String> conversationStarters;
  final String? teaserMessage;
  final String? avatarIcon;
  final String? avatarUrl;
  final ChattyColorScheme? colorScheme;

  /// Shows a small "AI"/"Human agent" label above assistant/agent bubbles —
  /// mirrors web's showSenderTag in EmbedClient.tsx.
  final bool showSenderTag;

  /// Paid-plan white-label flag; hides the "Powered by Chatty" footer when true.
  final bool hideBranding;
  final bool voiceEnabled;

  const ChattyTheme({
    this.name,
    this.primaryColor,
    this.widgetStyle,
    this.logoUrl,
    this.welcomeMessage,
    this.sendButtonStyle,
    this.conversationStarters = const [],
    this.teaserMessage,
    this.avatarIcon,
    this.avatarUrl,
    this.colorScheme,
    this.showSenderTag = false,
    this.hideBranding = false,
    this.voiceEnabled = false,
  });

  factory ChattyTheme.fromJson(Map<String, dynamic> json) {
    return ChattyTheme(
      name: json['name'] as String?,
      primaryColor: json['primary_color'] as String?,
      widgetStyle: json['widget_style'] as String?,
      logoUrl: json['logo_url'] as String?,
      welcomeMessage: json['welcome_message'] as String?,
      sendButtonStyle: json['send_button_style'] as String?,
      conversationStarters: (json['conversation_starters'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      teaserMessage: json['teaser_message'] as String?,
      avatarIcon: json['avatar_icon'] as String?,
      avatarUrl: json['avatar_url'] as String?,
      colorScheme: ChattyColorScheme.fromJson(json['color_scheme'] as Map<String, dynamic>?),
      showSenderTag: json['show_sender_tag'] == true,
      hideBranding: json['hide_branding'] == true,
      voiceEnabled: json['voice_enabled'] == true,
    );
  }
}

/// Credentialed visitor identity returned by `POST /api/widget/identity`.
class ChattyIdentity {
  final String visitorToken;
  final String sessionId;
  final String expiresAt;

  const ChattyIdentity({
    required this.visitorToken,
    required this.sessionId,
    required this.expiresAt,
  });

  factory ChattyIdentity.fromJson(Map<String, dynamic> json) => ChattyIdentity(
        visitorToken: json['visitor_token'] as String? ?? '',
        sessionId: json['session_id'] as String? ?? '',
        expiresAt: json['expires_at'] as String? ?? '',
      );
}

class ChattyVoiceToken {
  final String serverUrl;
  final String participantToken;
  final String roomName;
  final String participantName;

  const ChattyVoiceToken({
    required this.serverUrl,
    required this.participantToken,
    required this.roomName,
    required this.participantName,
  });

  factory ChattyVoiceToken.fromJson(Map<String, dynamic> json) => ChattyVoiceToken(
        serverUrl: json['serverUrl'] as String? ?? '',
        participantToken: json['participantToken'] as String? ?? '',
        roomName: json['roomName'] as String? ?? '',
        participantName: json['participantName'] as String? ?? '',
      );
}

/// Public voice-agent configuration returned by `GET /api/widget/voice/config`.
class ChattyVoiceConfig {
  final bool enabled;
  final String mode;
  final String welcomeMessage;
  final bool expressionEnabled;
  final String visualizer;
  final String agentName;
  final String sttLanguage;
  final int maxDurationMinutes;

  const ChattyVoiceConfig({
    required this.enabled,
    required this.mode,
    required this.welcomeMessage,
    required this.expressionEnabled,
    required this.visualizer,
    required this.agentName,
    required this.sttLanguage,
    required this.maxDurationMinutes,
  });

  factory ChattyVoiceConfig.fromJson(Map<String, dynamic> json) => ChattyVoiceConfig(
        enabled: json['enabled'] == true,
        mode: json['mode'] as String? ?? 'pipeline',
        welcomeMessage: json['welcome_message'] as String? ?? '',
        expressionEnabled: json['expression_enabled'] != false,
        visualizer: json['visualizer'] as String? ?? 'wave',
        agentName: json['agent_name'] as String? ?? 'chatty-voice-agent',
        sttLanguage: json['stt_language'] as String? ?? 'en-US',
        maxDurationMinutes: (json['max_duration_minutes'] as num?)?.toInt() ?? 15,
      );
}

/// Result returned when [ChattyClient.sendMessageStream] finishes.
class ChattyStreamResult {
  final String reply;
  final bool aiPaused;

  const ChattyStreamResult({
    required this.reply,
    this.aiPaused = false,
  });
}

class ChattyChatResponse {
  final String reply;
  final String sessionId;
  final bool aiPaused;
  final String? fileUrl;
  final String? fileType;

  const ChattyChatResponse({
    required this.reply,
    required this.sessionId,
    this.aiPaused = false,
    this.fileUrl,
    this.fileType,
  });

  factory ChattyChatResponse.fromJson(Map<String, dynamic> json) {
    return ChattyChatResponse(
      reply: json['reply'] as String? ?? '',
      sessionId: json['session_id'] as String? ?? '',
      aiPaused: json['ai_paused'] == true,
      fileUrl: json['file_url'] as String?,
      fileType: json['file_type'] as String?,
    );
  }
}

class ChattyPollMessage {
  final String content;
  final String createdAt;
  final String sender;
  final String? senderName;
  final String? senderAvatar;

  const ChattyPollMessage({
    required this.content,
    required this.createdAt,
    required this.sender,
    this.senderName,
    this.senderAvatar,
  });
}

class ChattyPollResponse {
  final List<ChattyPollMessage> messages;
  final bool aiPaused;
  final String? assignedAgentName;
  final String? assignedAgentAvatar;

  const ChattyPollResponse({
    required this.messages,
    required this.aiPaused,
    this.assignedAgentName,
    this.assignedAgentAvatar,
  });

  factory ChattyPollResponse.fromJson(Map<String, dynamic> json) {
    final arr = json['messages'] as List<dynamic>? ?? const [];
    return ChattyPollResponse(
      messages: arr.map((e) {
        final m = e as Map<String, dynamic>;
        return ChattyPollMessage(
          content: m['content'] as String? ?? '',
          createdAt: m['created_at'] as String? ?? '',
          sender: m['sender'] as String? ?? '',
          senderName: m['sender_name'] as String?,
          senderAvatar: m['sender_avatar'] as String?,
        );
      }).toList(),
      aiPaused: json['ai_paused'] == true,
      assignedAgentName: json['assigned_agent_name'] as String?,
      assignedAgentAvatar: json['assigned_agent_avatar'] as String?,
    );
  }
}

/// The backend can't cryptographically verify a native app's identity the way
/// it verifies a browser's Referer for the web widget, so a bot with
/// allowed_domains configured always rate-limits mobile SDK traffic at the
/// stricter "unverified" tier (5 msgs/120s per bot+IP) rather than the normal
/// tier (30 msgs/60s) — it does NOT reject on a mismatched `host`. The `host`
/// field this client sends is advisory only; the backend doesn't trust it.
class ChattyRateLimitException implements Exception {
  @override
  String toString() =>
      'Chatty: rate limit exceeded — 30 msgs/60s normally, or 5 msgs/120s per bot+IP if allowed_domains is set (mobile traffic always gets this stricter tier)';
}

/// Thrown when a widget/voice request is rejected with HTTP 403 (e.g.
/// mismatched visitor credential or disallowed origin).
class ChattyDomainNotAllowedException implements Exception {
  @override
  String toString() => 'Chatty: request rejected (403)';
}

class ChattyRequestException implements Exception {
  final int statusCode;
  final String? detail;
  ChattyRequestException(this.statusCode, [this.detail]);
  @override
  String toString() => detail != null && detail!.isNotEmpty
      ? 'Chatty request failed ($statusCode): $detail'
      : 'Chatty request failed: $statusCode';
}

/// Thrown when the SSE stream emits an explicit `{"type": "error", "detail": "..."}` event.
class ChattyStreamException implements Exception {
  final String detail;
  ChattyStreamException(this.detail);
  @override
  String toString() => 'Chatty stream error: $detail';
}

/// HTTP client for the Chatty widget & voice API (`/api/widget/*`).
///
/// Reuses an underlying [http.Client] across calls to avoid per-request TCP/TLS
/// teardown; call [close] when the client is no longer needed (if you did not
/// supply your own [client]).
///
/// Supports optional credentialed visitor identity via [ensureIdentity] /
/// [identify] / [logout], automatically attaching the `X-Chatty-Visitor` header
/// to all widget and voice requests once set.
class ChattyClient {
  final String botId;
  final String baseUrl;
  final String? host;

  final http.Client _client;
  final bool _ownsClient;
  String? _visitorToken;

  // Default http.Client has no built-in timeout — a chat reply can involve
  // RAG retrieval, a scheduling tool-calling round trip (availability check,
  // booking, notification side effects), and model-fallback retries before
  // the first byte comes back.
  static const _timeout = Duration(seconds: 120);

  ChattyClient(
    this.botId, {
    this.baseUrl = chattyDefaultBaseUrl,
    this.host,
    http.Client? client,
    String? visitorToken,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _visitorToken =
            (visitorToken != null && visitorToken.trim().isNotEmpty) ? visitorToken.trim() : null;

  /// Current `X-Chatty-Visitor` credential token, if initialized.
  String? get visitorToken => _visitorToken;

  /// Sets or clears the `X-Chatty-Visitor` credential token attached to widget
  /// and voice requests.
  void setVisitorToken(String? token) {
    _visitorToken = (token != null && token.trim().isNotEmpty) ? token.trim() : null;
  }

  /// Releases the underlying [http.Client] if this instance created it.
  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  Uri _buildUri(String path, [Map<String, String>? queryParameters]) {
    final normalizedBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$normalizedBase$normalizedPath');
    if (queryParameters == null || queryParameters.isEmpty) {
      return uri;
    }
    return uri.replace(
      queryParameters: {
        ...uri.queryParameters,
        ...queryParameters,
      },
    );
  }

  Map<String, String> _headers({bool json = false}) {
    return <String, String>{
      if (json) 'Content-Type': 'application/json',
      if (_visitorToken != null && _visitorToken!.isNotEmpty) 'X-Chatty-Visitor': _visitorToken!,
    };
  }

  /// Exchanges an anonymous or signed host-app identity JWT for a credentialed
  /// visitor session (`POST /api/widget/identity`) and stores the returned
  /// `visitor_token` for subsequent `X-Chatty-Visitor` requests.
  Future<ChattyIdentity> ensureIdentity({
    String? identityToken,
    bool newConversation = false,
  }) async {
    final body = <String, dynamic>{
      'bot_id': botId,
      if (identityToken != null && identityToken.isNotEmpty) 'identity_token': identityToken,
      if (newConversation) 'new_conversation': true,
    };
    final json = await _post(_buildUri('/api/widget/identity'), body);
    final identity = ChattyIdentity.fromJson(json);
    if (identity.visitorToken.isNotEmpty) {
      _visitorToken = identity.visitorToken;
    }
    return identity;
  }

  /// Convenience wrapper around [ensureIdentity] for signed contact identity tokens.
  Future<ChattyIdentity> identify(String identityToken) =>
      ensureIdentity(identityToken: identityToken);

  /// Revokes the active credentialed visitor session (`POST /api/widget/identity/logout`)
  /// and always clears the locally held `X-Chatty-Visitor` token.
  Future<void> logout() async {
    try {
      if (_visitorToken != null && _visitorToken!.isNotEmpty) {
        await _post(_buildUri('/api/widget/identity/logout'), {'bot_id': botId});
      }
    } finally {
      _visitorToken = null;
    }
  }

  Future<ChattyTheme> getTheme() async {
    final uri = _buildUri('/api/widget/theme', {
      'bot_id': botId,
      't': DateTime.now().millisecondsSinceEpoch.toString(),
    });
    final json = await _get(uri);
    return ChattyTheme.fromJson(json);
  }

  Future<ChattyChatResponse> sendMessage(
    String sessionId,
    String text, {
    String visitorTimezone = 'UTC',
  }) async {
    final body = <String, dynamic>{
      'bot_id': botId,
      'session_id': sessionId,
      'text': text,
      'visitor_timezone': visitorTimezone,
      if (host != null) 'host': host,
    };
    final json = await _post(_buildUri('/api/widget/chat'), body);
    return ChattyChatResponse.fromJson(json);
  }

  /// Uploads an image/document attachment from raw bytes (works on Mobile, Desktop, and Web).
  Future<ChattyChatResponse> sendMediaBytes(
    String sessionId,
    Uint8List bytes, {
    required String filename,
    required String mimeType,
    String text = '',
    String visitorTimezone = 'UTC',
  }) async {
    final uri = _buildUri('/api/widget/chat/media');
    final request = http.MultipartRequest('POST', uri)
      ..headers.addAll(_headers())
      ..fields['bot_id'] = botId
      ..fields['session_id'] = sessionId
      ..fields['text'] = text
      ..fields['visitor_timezone'] = visitorTimezone;
    if (host != null) request.fields['host'] = host!;
    request.files.add(http.MultipartFile.fromBytes(
      'file',
      bytes,
      filename: filename.isNotEmpty ? filename : 'upload',
      contentType: _parseMediaType(mimeType),
    ));
    final streamed = await _client.send(request).timeout(_timeout);
    final response = await http.Response.fromStream(streamed);
    return ChattyChatResponse.fromJson(_decode(response));
  }

  /// Uploads an image/document attachment from a cross-platform [XFile].
  Future<ChattyChatResponse> sendMedia(
    String sessionId,
    XFile file,
    String mimeType, {
    String text = '',
    String visitorTimezone = 'UTC',
  }) async {
    final bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : 'upload';
    return sendMediaBytes(
      sessionId,
      bytes,
      filename: filename,
      mimeType: mimeType,
      text: text,
      visitorTimezone: visitorTimezone,
    );
  }

  /// Server-side speech-to-text from raw audio bytes (works on Mobile, Desktop, and Web).
  Future<String> transcribeBytes(
    Uint8List bytes, {
    required String filename,
    required String mimeType,
  }) async {
    final uri = _buildUri('/api/widget/transcribe');
    final request = http.MultipartRequest('POST', uri)
      ..headers.addAll(_headers())
      ..fields['bot_id'] = botId;
    request.files.add(http.MultipartFile.fromBytes(
      'file',
      bytes,
      filename: filename.isNotEmpty ? filename : 'voice.m4a',
      contentType: _parseMediaType(mimeType),
    ));
    final streamed = await _client.send(request).timeout(_timeout);
    final response = await http.Response.fromStream(streamed);
    final json = _decode(response);
    return json['text'] as String? ?? '';
  }

  /// Server-side speech-to-text for the mic button. Accepts wav/mp3/ogg/aac/
  /// aiff/flac (not webm) up to 10MB. Returns the transcribed text, or "" if
  /// speech wasn't detected.
  Future<String> transcribe(XFile file, String mimeType) async {
    final bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : 'voice.m4a';
    return transcribeBytes(bytes, filename: filename, mimeType: mimeType);
  }

  /// Creates a short-lived LiveKit participant token for the official
  /// `livekit_client` package. API keys and provider credentials stay server-side.
  Future<ChattyVoiceToken> createVoiceToken(
    String sessionId, {
    String participantName = 'Visitor',
    String visitorTimezone = 'UTC',
    String? roomNonce,
    String? voiceLanguage,
  }) async {
    final json = await _post(_buildUri('/api/widget/voice/token'), {
      'bot_id': botId,
      'session_id': sessionId,
      'participant_name': participantName,
      'visitor_timezone': visitorTimezone,
      if (roomNonce != null && roomNonce.isNotEmpty) 'room_nonce': roomNonce,
      if (voiceLanguage != null && voiceLanguage.isNotEmpty) 'voice_language': voiceLanguage,
    });
    return ChattyVoiceToken.fromJson(json);
  }

  /// Resets the conversation history for a voice session (`POST /api/widget/voice/reset`).
  Future<Map<String, dynamic>> resetVoiceSession(String sessionId) async {
    return _post(_buildUri('/api/widget/voice/reset'), {
      'bot_id': botId,
      'session_id': sessionId,
    });
  }

  /// Fetches the bot's public voice-agent configuration (`GET /api/widget/voice/config`).
  Future<ChattyVoiceConfig> getVoiceConfig() async {
    final json = await _get(_buildUri('/api/widget/voice/config', {'bot_id': botId}));
    return ChattyVoiceConfig.fromJson(json);
  }

  /// Registers a native or OneSignal push subscription (`POST /api/widget/notifications/register`).
  Future<Map<String, dynamic>> registerPushToken({
    String? sessionId,
    String? externalId,
    String? subscriptionId,
    String platform = 'flutter',
    String channel = 'push',
    Map<String, dynamic> metadata = const {},
  }) async {
    return _post(_buildUri('/api/widget/notifications/register'), {
      'bot_id': botId,
      if (sessionId != null && sessionId.isNotEmpty) 'session_id': sessionId,
      if (externalId != null && externalId.isNotEmpty) 'external_id': externalId,
      if (subscriptionId != null && subscriptionId.isNotEmpty) 'subscription_id': subscriptionId,
      'platform': platform,
      'channel': channel,
      'metadata': metadata,
    });
  }

  /// Submits per-message thumbs feedback (`'up'` or `'down'`) via `POST /api/widget/feedback`.
  Future<Map<String, dynamic>> submitFeedback(String sessionId, String rating) async {
    if (rating != 'up' && rating != 'down') {
      throw ArgumentError.value(rating, 'rating', "rating must be 'up' or 'down'");
    }
    return _post(_buildUri('/api/widget/feedback'), {
      'bot_id': botId,
      'session_id': sessionId,
      'rating': rating,
    });
  }

  /// Submits a post-chat CSAT rating (1..5 stars + optional comment) via `POST /api/widget/csat`.
  Future<Map<String, dynamic>> submitCsat(
    String sessionId,
    int rating, {
    String? comment,
  }) async {
    if (rating < 1 || rating > 5) {
      throw RangeError.range(rating, 1, 5, 'rating');
    }
    return _post(_buildUri('/api/widget/csat'), {
      'bot_id': botId,
      'session_id': sessionId,
      'rating': rating,
      if (comment != null && comment.trim().isNotEmpty) 'comment': comment.trim(),
    });
  }

  Future<ChattyPollResponse> poll(String sessionId, String after) async {
    final uri = _buildUri('/api/widget/poll', {
      'bot_id': botId,
      'session_id': sessionId,
      'after': after,
    });
    final json = await _get(uri);
    return ChattyPollResponse.fromJson(json);
  }

  /// Streams the assistant's reply token-by-token via SSE (`data: {...}` lines).
  ///
  /// Parses the backend wire format (`{"type": "token", "text": "..."}`,
  /// `{"type": "done", "reply": "..."}`, `{"type": "paused"}`,
  /// `{"type": "error", "detail": "..."}`) with backward-compatible fallback
  /// for legacy `{"token": "..."}` / `{"done": true}` frames.
  Future<ChattyStreamResult> sendMessageStream(
    String sessionId,
    String text, {
    String visitorTimezone = 'UTC',
    required void Function(String token) onToken,
    void Function(String reply)? onDone,
    void Function()? onPaused,
  }) async {
    final uri = _buildUri('/api/widget/chat/stream');
    final request = http.Request('POST', uri)
      ..headers.addAll(_headers(json: true))
      ..body = jsonEncode({
        'bot_id': botId,
        'session_id': sessionId,
        'text': text,
        'visitor_timezone': visitorTimezone,
        if (host != null) 'host': host,
      });
    final streamed = await _client.send(request).timeout(_timeout);
    if (streamed.statusCode == 429) throw ChattyRateLimitException();
    if (streamed.statusCode == 403) throw ChattyDomainNotAllowedException();
    if (streamed.statusCode >= 400) throw ChattyRequestException(streamed.statusCode);

    final accumulated = StringBuffer();
    String? finalReply;
    var emittedAny = false;
    var sawDone = false;
    var aiPaused = false;

    final lines = streamed.stream.transform(utf8.decoder).transform(const LineSplitter());
    await for (final line in lines) {
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data.isEmpty || data == '[DONE]') continue;

      Map<String, dynamic> json;
      try {
        final decoded = jsonDecode(data);
        if (decoded is! Map<String, dynamic>) continue;
        json = decoded;
      } catch (_) {
        // Ignore malformed SSE lines rather than crashing the stream.
        continue;
      }

      final type = json['type'] as String?;
      if (type != null) {
        switch (type) {
          case 'token':
          case 'delta':
            if (sawDone) continue;
            final delta = (json['text'] as String?) ?? (json['token'] as String?) ?? '';
            if (delta.isNotEmpty) {
              emittedAny = true;
              accumulated.write(delta);
              onToken(delta);
            }
          case 'done':
            sawDone = true;
            final reply = json['reply'] as String?;
            if (reply != null) {
              finalReply = reply;
              if (!emittedAny && reply.isNotEmpty) {
                emittedAny = true;
                accumulated.write(reply);
                onToken(reply);
              }
            }
            onDone?.call(finalReply ?? accumulated.toString());
          case 'paused':
            aiPaused = true;
            onPaused?.call();
          case 'error':
            final detail = (json['detail'] as String?) ??
                (json['error'] as String?) ??
                'Stream interrupted';
            throw ChattyStreamException(detail);
        }
      } else {
        // Legacy wire format fallback: {"token": "..."} / {"done": true}
        if (json['done'] == true) {
          sawDone = true;
          final reply = json['reply'] as String?;
          if (reply != null) finalReply = reply;
          onDone?.call(finalReply ?? accumulated.toString());
          continue;
        }
        if (!sawDone) {
          final token = (json['token'] as String?) ?? (json['text'] as String?) ?? '';
          if (token.isNotEmpty) {
            emittedAny = true;
            accumulated.write(token);
            onToken(token);
          }
        }
      }
    }

    return ChattyStreamResult(
      reply: finalReply ?? accumulated.toString(),
      aiPaused: aiPaused,
    );
  }

  Future<Map<String, dynamic>> _get(Uri uri) async {
    final response = await _client.get(uri, headers: _headers()).timeout(_timeout);
    return _decode(response);
  }

  Future<Map<String, dynamic>> _post(Uri uri, Map<String, dynamic> body) async {
    final response = await _client
        .post(uri, headers: _headers(json: true), body: jsonEncode(body))
        .timeout(_timeout);
    return _decode(response);
  }

  Map<String, dynamic> _decode(http.Response response) {
    if (response.statusCode == 429) throw ChattyRateLimitException();
    if (response.statusCode == 403) throw ChattyDomainNotAllowedException();
    if (response.statusCode >= 400) {
      String? detail;
      if (response.bodyBytes.isNotEmpty) {
        try {
          final parsed = jsonDecode(utf8.decode(response.bodyBytes));
          if (parsed is Map<String, dynamic> && parsed['detail'] is String) {
            detail = parsed['detail'] as String;
          }
        } catch (_) {}
      }
      throw ChattyRequestException(response.statusCode, detail);
    }
    if (response.bodyBytes.isEmpty) return const {};
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    return decoded is Map<String, dynamic> ? decoded : const {};
  }
}

MediaType? _parseMediaType(String mimeType) {
  final parts = mimeType.split('/');
  if (parts.length != 2) return null;
  return MediaType(parts[0], parts[1]);
}
