import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// Pluggable async key-value storage backend for session IDs and credentialed
/// visitor tokens (`X-Chatty-Visitor`).
///
/// Defaults to [SharedPreferencesChattyStorage] (`shared_preferences`).
/// Enterprise apps can supply a custom implementation backed by
/// `flutter_secure_storage` (iOS Keychain / Android Keystore) via
/// [ChattySession.setStorage] or the `storage` parameter on [ChattyController].
abstract class ChattyStorage {
  Future<String?> getItem(String key);
  Future<void> setItem(String key, String value);
  Future<void> removeItem(String key);
}

/// Default [ChattyStorage] implementation backed by `shared_preferences`.
class SharedPreferencesChattyStorage implements ChattyStorage {
  const SharedPreferencesChattyStorage();

  @override
  Future<String?> getItem(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  @override
  Future<void> setItem(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }

  @override
  Future<void> removeItem(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }
}

/// Mirrors the web widget's session id scheme (`chatty_sid_{botId}_{hostKey}`
/// in localStorage) so the same visitor is recognized whether they arrive via
/// web or the native app, when `hostKey` is shared deliberately. Same shape
/// as chatty-android-sdk's ChattySession (SharedPreferences there,
/// shared_preferences here — same underlying platform storage on Android), with
/// pluggable [ChattyStorage] support for secure-enclave token storage.
class ChattySession {
  ChattySession._();

  static const ChattyStorage _defaultStorage = SharedPreferencesChattyStorage();
  static ChattyStorage _activeStorage = _defaultStorage;

  /// Overrides the default storage backend used by [ChattySession] and [ChattyController]
  /// (e.g. a wrapper around `flutter_secure_storage`).
  static void setStorage(ChattyStorage storage) {
    _activeStorage = storage;
  }

  /// Returns the currently configured default storage backend.
  static ChattyStorage getStorage() => _activeStorage;

  /// Restores the default [SharedPreferencesChattyStorage] backend.
  static void resetStorage() {
    _activeStorage = _defaultStorage;
  }

  static String _sessionKey(String botId, String hostKey) =>
      'chatty_sid_${botId}_$hostKey';

  static String _visitorTokenKey(String botId, String hostKey) =>
      'chatty_vtok_${botId}_$hostKey';

  /// Retrieves the currently stored session id without creating a new one.
  static Future<String?> getSessionId(
    String botId, {
    String hostKey = 'app',
    ChattyStorage? storage,
  }) async {
    final store = storage ?? _activeStorage;
    final existing = await store.getItem(_sessionKey(botId, hostKey));
    return (existing != null && existing.isNotEmpty) ? existing : null;
  }

  static Future<String> getOrCreateSessionId(
    String botId, {
    String hostKey = 'app',
    ChattyStorage? storage,
  }) async {
    final existing = await getSessionId(botId, hostKey: hostKey, storage: storage);
    if (existing != null) return existing;
    return newSession(botId, hostKey: hostKey, storage: storage);
  }

  /// Persists an explicit session id (e.g., returned by `POST /api/widget/identity`).
  static Future<void> setSessionId(
    String botId,
    String sessionId, {
    String hostKey = 'app',
    ChattyStorage? storage,
  }) async {
    final store = storage ?? _activeStorage;
    await store.setItem(_sessionKey(botId, hostKey), sessionId);
  }

  /// Overwrites the stored session id with a fresh one — used as fallback
  /// when `/api/widget/identity` is unavailable.
  static Future<String> newSession(
    String botId, {
    String hostKey = 'app',
    ChattyStorage? storage,
  }) async {
    final store = storage ?? _activeStorage;
    final key = _sessionKey(botId, hostKey);
    final sid = 'v-${_randomHex(32)}';
    await store.setItem(key, sid);
    return sid;
  }

  /// Retrieves the persisted credentialed visitor token (`X-Chatty-Visitor`), if any.
  static Future<String?> getVisitorToken(
    String botId, {
    String hostKey = 'app',
    ChattyStorage? storage,
  }) async {
    final store = storage ?? _activeStorage;
    final token = await store.getItem(_visitorTokenKey(botId, hostKey));
    return (token != null && token.isNotEmpty) ? token : null;
  }

  /// Persists a credentialed visitor token returned by `POST /api/widget/identity`.
  static Future<void> setVisitorToken(
    String botId,
    String token, {
    String hostKey = 'app',
    ChattyStorage? storage,
  }) async {
    final store = storage ?? _activeStorage;
    await store.setItem(_visitorTokenKey(botId, hostKey), token);
  }

  /// Clears any persisted visitor token (e.g. during logout).
  static Future<void> clearVisitorToken(
    String botId, {
    String hostKey = 'app',
    ChattyStorage? storage,
  }) async {
    final store = storage ?? _activeStorage;
    await store.removeItem(_visitorTokenKey(botId, hostKey));
  }

  /// Clears both persisted session id and visitor token.
  static Future<void> clearSession(
    String botId, {
    String hostKey = 'app',
    ChattyStorage? storage,
  }) async {
    final store = storage ?? _activeStorage;
    await store.removeItem(_sessionKey(botId, hostKey));
    await store.removeItem(_visitorTokenKey(botId, hostKey));
  }

  static String _randomHex(int length) {
    final random = Random.secure();
    const chars = '0123456789abcdef';
    return List.generate(length, (_) => chars[random.nextInt(chars.length)]).join();
  }
}
