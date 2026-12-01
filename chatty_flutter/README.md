<div align="center">

# Chatty Flutter SDK

**Official Flutter SDK for [Chatty](https://github.com/PersonaliAI/chatty) AI chatbots — Web Widget Parity via Script Method & 100% Native Flutter UI.**

Drop a fully functional, on-brand support chat into any Flutter app in minutes. Supports both the **Script Method** (`ChattyEmbedScreen` & `ChattyVoiceScreen` for guaranteed 1:1 web widget parity) and **Native Components** (`ChattyChatScreen`, `ChattyLauncher`, and `ChattyController` with CommonMark, GFM tables, and LaTeX equations).

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-%2302569B.svg?logo=flutter&logoColor=white)](#install)

[Install](#install) · [Quick start](#quick-start) · [LiveKit voice](#livekit-voice) · [Permissions](#permissions-architecture) · [API reference](#api-reference)

</div>

---

## Install

Add `chatty_flutter` to your `pubspec.yaml`:

```yaml
dependencies:
  chatty_flutter: ^0.0.3
```

---

## Quick start

Find your bot ID in the Chatty dashboard under **Embed & Integrate → Flutter SDK**.

### Option A: Script Method (`ChattyEmbedScreen` — Recommended for 100% Web Parity)

```dart
import 'package:chatty_flutter/chatty_flutter.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

class SupportScreen extends StatelessWidget {
  const SupportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ChattyEmbedScreen(
          botId: 'YOUR_BOT_ID',
          onReady: () => debugPrint('Chat loaded and ready'),
          onMessage: () => debugPrint('New message received'),
          onClose: () => Navigator.of(context).pop(),
          onRequestNotificationPermission: (botName) async {
            await Permission.notification.request();
          },
          onMicPermissionNeeded: () async {
            await Permission.microphone.request();
          },
          onLocationPermissionNeeded: () async {
            await Permission.locationWhenInUse.request();
          },
        ),
      ),
    );
  }
}
```

### Option B: Floating Launcher (`ChattyLauncher`)

```dart
import 'package:chatty_flutter/chatty_flutter.dart';
import 'package:flutter/material.dart';

class AppRoot extends StatelessWidget {
  const AppRoot({super.key});

  @override
  Widget build(BuildContext context) {
    return const Stack(
      children: [
        // Your main app screen
        ChattyLauncher(
          botId: 'YOUR_BOT_ID',
          position: ChattyPosition.bottomEnd,
        ),
      ],
    );
  }
}
```

### Option C: Native Full-Screen Chat (`ChattyChatScreen`)

```dart
import 'package:chatty_flutter/chatty_flutter.dart';
import 'package:flutter/material.dart';

class NativeChatScreen extends StatelessWidget {
  const NativeChatScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: SafeArea(
        child: ChattyChatScreen(botId: 'YOUR_BOT_ID'),
      ),
    );
  }
}
```

---

## LiveKit voice

Use `ChattyVoiceScreen(botId: 'YOUR_BOT_ID', onMicPermissionNeeded: ...)` for the drop-in LiveKit voice surface, or call `ChattyClient(botId).createVoiceToken(sessionId, roomNonce: ..., voiceLanguage: ...)` with `livekit_client`.

---

## Permissions Architecture

This SDK strictly adheres to the **"Reflect, Never Request"** contract. It never displays native OS permission dialogs unsolicited — it reflects already-granted OS permissions and fires contextual callbacks (`onMicPermissionNeeded`, `onLocationPermissionNeeded`, `onRequestNotificationPermission`).

---

## API Reference

- **`ChattyEmbedScreen`**: `botId`, `baseUrl`, `apiBaseUrl`, `voiceOnly`, `topInset`, `bottomInset`, `onReady`, `onMessage`, `onClose`, `onRequestNotificationPermission`, `onMicPermissionNeeded`, `onLocationPermissionNeeded`.
- **`ChattyVoiceScreen`**: `botId`, `baseUrl`, `apiBaseUrl`, `topInset`, `bottomInset`, `onReady`, `onMessage`, `onClose`, `onMicPermissionNeeded`.
- **`ChattyLauncher`**: `botId`, `baseUrl`, `embedBaseUrl`, `host`, `position` (`ChattyPosition.bottomEnd` | `ChattyPosition.bottomStart`), `color`, permission callbacks.
- **`ChattyChatScreen`**: `botId`, `baseUrl`, `host`, `hostKey`, `visitorTimezone`, `controller`, `httpClient`, `onMessage`, `onNotificationBellPress`, `onClose`, `enableVoiceNotes`, `enableNotificationBell`, `enableLocationSharing`.
- **`ChattyClient`**: `ensureIdentity`, `identify`, `logout`, `getTheme`, `sendMessageStream`, `sendMessage`, `sendMedia`, `sendMediaBytes`, `transcribe`, `transcribeBytes`, `createVoiceToken`, `resetVoiceSession`, `getVoiceConfig`, `registerPushToken`, `submitFeedback`, `submitCsat`, `poll`.

---

## License

MIT License. Copyright (c) PersonaliAI.
