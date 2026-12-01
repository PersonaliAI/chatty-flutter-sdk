<div align="center">

# Chatty Flutter SDK

**Official Flutter SDK for [Chatty](https://github.com/PersonaliAI/chatty) AI chatbots — Web Widget Parity via Script Method & 100% Native Flutter UI.**

Drop a fully functional, on-brand support chat into any Flutter app in minutes. Supports both the **Script Method** (`ChattyEmbedScreen` & `ChattyVoiceScreen` for guaranteed 1:1 web widget parity) and **Native Components** (`ChattyChatScreen`, `ChattyLauncher`, and `ChattyController` with CommonMark, GFM tables, and LaTeX equations).

[![CI](https://github.com/PersonaliAI/chatty-flutter-sdk/actions/workflows/ci.yml/badge.svg)](.github/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter](https://img.shields.io/badge/Flutter-%2302569B.svg?logo=flutter&logoColor=white)](#install)

[Install](#install) · [Quick start](#quick-start) · [LiveKit voice](#livekit-voice) · [Permissions](#permissions-architecture) · [API reference](#api-reference)

</div>

---

## Why this SDK

| | |
|---|---|
| **Script Method (100% Web Widget Parity)** | `ChattyEmbedScreen` and `ChattyVoiceScreen` host the exact production web widget (`/embed/{botId}`) in a hardened WebView with voice recording, file upload, AI search, CSAT, OEM font isolation (`textZoom: 100`), fail-closed navigation, and raw alert suppression. |
| **Native Components Alternative** | `ChattyChatScreen`, `ChattyLauncher`, and `ChattyController` render every bubble, avatar, and composer with native Flutter widgets and live SSE streaming. |
| **Credentialed Visitor Identity & Push** | First-class support for `POST /api/widget/identity` (`X-Chatty-Visitor`), `identify()`, `logout()`, `registerPushToken()`, `submitFeedback()`, and `submitCsat()`. |
| **Real CommonMark & LaTeX Math** | Supports GitHub-flavored Markdown (tables with ragged-row protection, strikethrough, blockquotes, code blocks with copy, safe URL allowlist) and LaTeX equations (`$inline$` and `$$block$$`). |
| **"Reflect, Never Request" Permissions** | The SDK never prompts unsolicited OS dialogs. It reflects existing permissions and fires contextual callbacks (`onMicPermissionNeeded`, `onLocationPermissionNeeded`, `onRequestNotificationPermission`). |
| **Automatic Dashboard Theming** | Resolves the bot's theme tokens, per-section `color_scheme` overrides, corner radii, and conversation starters automatically from the Chatty API. |

---

## Install

Add `chatty_flutter` to your `pubspec.yaml`:

```yaml
dependencies:
  chatty_flutter:
    path: ../chatty_flutter # or pub.dev dependency
```

---

## Quick start

Find your bot ID in the Chatty dashboard under **Embed & Integrate → Flutter SDK**.

### Option A: Script Method (`ChattyEmbedScreen` — Recommended for 100% Web Parity)

Loads the bot's own web widget page inside a hardened WebView. Guaranteed pixel-for-pixel parity with the web widget:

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
            // Request notification permission contextually
            await Permission.notification.request();
          },
          onMicPermissionNeeded: () async {
            // Request microphone permission contextually when user taps mic
            await Permission.microphone.request();
          },
          onLocationPermissionNeeded: () async {
            // Request location permission contextually when user taps "Location"
            await Permission.locationWhenInUse.request();
          },
        ),
      ),
    );
  }
}
```

### Option B: Floating Launcher (`ChattyLauncher`)

A floating action button (`ChattyPosition.bottomEnd` or `ChattyPosition.bottomStart`) that opens a full-screen chat dialog:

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

### Drop-in Voice Agent UI (`ChattyVoiceScreen`)

```dart
import 'package:chatty_flutter/chatty_flutter.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

class VoiceSupportScreen extends StatelessWidget {
  const VoiceSupportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ChattyVoiceScreen(
          botId: 'YOUR_BOT_ID',
          onMicPermissionNeeded: () async {
            await Permission.microphone.request();
          },
          onClose: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }
}
```

### Custom LiveKit Client (`ChattyClient`)

```dart
final client = ChattyClient('YOUR_BOT_ID');
final identity = await client.ensureIdentity();
final voiceToken = await client.createVoiceToken(
  identity.sessionId,
  participantName: 'Visitor',
  visitorTimezone: 'America/New_York',
  roomNonce: 'nonce-1',
  voiceLanguage: 'en-US',
);
// Connect voiceToken.serverUrl and voiceToken.participantToken with livekit_client
```

---

## Permissions Architecture

This SDK strictly adheres to the **"Reflect, Never Request"** contract. It never displays native OS permission dialogs unsolicited.

### Permission Mapping

| Feature | Android Permission | iOS Info.plist Key | SDK Callback |
|---|---|---|---|
| **Voice Notes (`getUserMedia`)** | `android.permission.RECORD_AUDIO`<br>`android.permission.MODIFY_AUDIO_SETTINGS` | `NSMicrophoneUsageDescription` | `onMicPermissionNeeded` |
| **Location Share (`geolocation`)** | `android.permission.ACCESS_COARSE_LOCATION`<br>`android.permission.ACCESS_FINE_LOCATION` | `NSLocationWhenInUseUsageDescription` | `onLocationPermissionNeeded` |
| **Notifications** | `android.permission.POST_NOTIFICATIONS` | N/A (UserNotifications API) | `onRequestNotificationPermission` |

### Android Setup (`android/app/src/main/AndroidManifest.xml`)

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.RECORD_AUDIO" />
    <uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS" />
    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
</manifest>
```

### iOS Setup (`ios/Runner/Info.plist`)

```xml
<key>NSMicrophoneUsageDescription</key>
<string>We need access to your microphone to record voice messages for support.</string>
<key>NSLocationWhenInUseUsageDescription</key>
<string>We need your location to share with support.</string>
<key>NSCameraUsageDescription</key>
<string>We need access to your camera to attach photos.</string>
<key>NSPhotoLibraryUsageDescription</key>
<string>We need access to your photo library to attach photos.</string>
```

---

## Markdown & LaTeX Math

`ChattyMarkdown` renders CommonMark + GFM (tables, strikethrough, blockquotes, code blocks with copy) and LaTeX equations (`$inline$` and `$$block$$`), while allowing only safe link schemes (`https:`, `http:`, `mailto:`):

```dart
import 'package:chatty_flutter/chatty_flutter.dart';
import 'package:flutter/material.dart';

const markdown = '''
# Quadratic Equation
Solve \$\$x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}\$\$ for \$x\$.

| Step | Operation |
| --- | --- |
| 1 | Compute discriminant |
| 2 | Evaluate roots |
''';

Widget buildEquation() {
  return const ChattyMarkdown(
    markdown,
    color: Color(0xFF111827),
    fontSize: 13,
  );
}
```

---

## API Reference

### `ChattyEmbedScreen` (Script Method)

| Parameter | Type | Description |
|---|---|---|
| `botId` | `String` | **Required.** Your Chatty bot ID. |
| `baseUrl` | `String` | Base widget URL (defaults to `https://chatty.personaliai.com`). |
| `apiBaseUrl` | `String?` | Optional override for the widget API host used to fetch pre-paint loading theme tokens. |
| `voiceOnly` | `bool` | Opens the standalone LiveKit voice-agent UI (`false` by default). |
| `topInset` / `bottomInset` | `double?` | Optional safe-area inset overrides forwarded to the embed page. |
| `onReady` | `VoidCallback?` | Called when the web widget finishes loading and React hydrates. |
| `onMessage` | `VoidCallback?` | Called whenever the assistant or agent sends a reply. |
| `onClose` | `VoidCallback?` | Called when the visitor taps close or completes CSAT. |
| `onRequestNotificationPermission` | `void Function(String?)?` | Called when visitor taps the in-chat notification bell. |
| `onMicPermissionNeeded` | `VoidCallback?` | Called when visitor taps the mic and `RECORD_AUDIO` is not yet granted. |
| `onLocationPermissionNeeded` | `VoidCallback?` | Called when visitor selects Location and location permission is not yet granted. |

### `ChattyLauncher`

| Parameter | Type | Description |
|---|---|---|
| `botId` | `String` | **Required.** Your Chatty bot ID. |
| `baseUrl` | `String` | Widget API base URL (defaults to `https://api.chatty.personaliai.com`). |
| `embedBaseUrl` | `String?` | Optional override for the embed web page host. |
| `position` | `ChattyPosition` | `ChattyPosition.bottomEnd` (default) or `ChattyPosition.bottomStart`. |
| `color` | `Color?` | Optional solid launcher color override. |
| `onRequestNotificationPermission` / `onMicPermissionNeeded` / `onLocationPermissionNeeded` | Callbacks | Forwarded to `ChattyEmbedScreen`. |

### `ChattyClient` & `ChattyController`

- `ensureIdentity({identityToken, newConversation})` / `identify(identityToken)` / `logout()` — credentialed visitor sessions (`X-Chatty-Visitor`).
- `sendMessageStream(sessionId, text, {onToken, onDone, onPaused, visitorTimezone})` & `sendMessage(...)` — SSE streaming + non-streaming fallback.
- `sendMedia(...)`, `sendMediaBytes(...)`, `transcribe(...)`, `transcribeBytes(...)` — cross-platform (Mobile/Desktop/Web) media upload and STT.
- `createVoiceToken(sessionId, {participantName, visitorTimezone, roomNonce, voiceLanguage})`, `resetVoiceSession(sessionId)`, `getVoiceConfig()` — LiveKit voice helpers.
- `registerPushToken({sessionId, externalId, subscriptionId, platform, channel, metadata})`, `submitFeedback(sessionId, rating)`, `submitCsat(sessionId, rating, {comment})`.

---

## License

MIT License. Copyright (c) PersonaliAI.
