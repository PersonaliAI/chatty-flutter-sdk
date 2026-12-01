import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart' as ph;
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import 'chatty_api.dart';
import 'chatty_design_tokens.dart';

/// Defaults to the production widget site's own host (not the `api.` API host).
const String chattyDefaultEmbedBaseUrl = 'https://chatty.personaliai.com';

bool _isLoopbackHost(String host) {
  final h = host.toLowerCase();
  return h == 'localhost' || h == '127.0.0.1' || h == '10.0.2.2' || h == '::1';
}

/// Returns true only when [rawUrl] parses as a valid URI matching [embedHost]
/// over HTTPS (or HTTP solely for local loopback development hosts).
bool chattyIsTrustedEmbedOrigin(String? rawUrl, String embedHost) {
  if (rawUrl == null || rawUrl.trim().isEmpty || embedHost.trim().isEmpty) {
    return false;
  }
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  final expectedHost = embedHost.trim().toLowerCase();
  if (host != expectedHost) return false;
  if (scheme == 'https') return true;
  if (scheme == 'http' && _isLoopbackHost(host)) return true;
  return false;
}

/// Evaluates whether a WebView navigation to [rawUrl] should proceed inside the
/// embed WebView, open externally, or be blocked.
///
/// Fails closed on malformed URLs and unknown/dangerous schemes (`file:`,
/// `javascript:`, `data:`, `content:`, `intent:`, non-localhost `http:`).
NavigationDecision chattyEvaluateEmbedNavigation(
  String rawUrl,
  String embedHost, {
  void Function(Uri uri)? onExternalUrl,
}) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return NavigationDecision.prevent;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) return NavigationDecision.prevent;

  if (chattyIsTrustedEmbedOrigin(trimmed, embedHost)) {
    return NavigationDecision.navigate;
  }

  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'mailto' || scheme == 'tel' || scheme == 'sms') {
    if (onExternalUrl != null) {
      onExternalUrl(uri);
    } else {
      launchUrl(uri);
    }
    return NavigationDecision.prevent;
  }
  if (scheme == 'https' || scheme == 'http') {
    if (onExternalUrl != null) {
      onExternalUrl(uri);
    } else {
      launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    return NavigationDecision.prevent;
  }
  return NavigationDecision.prevent;
}

/// The exact bridge protocol EmbedClient.tsx speaks to `window.parent` (read
/// from that file, not guessed). Outbound (page -> us): chatty:ready,
/// chatty:message, chatty:close, chatty-request-notification,
/// chatty-trigger-notification. Inbound (us -> page): chatty-notification-status,
/// chatty-fullscreen.
const String _bridgeShimJs = '''
(function() {
  if (window.__chattyBridgeInstalled) { return; }
  window.__chattyBridgeInstalled = true;
  // MessageEvent's constructor only accepts a Window or MessagePort for
  // `source` (not a generic EventTarget, and definitely not a plain object
  // literal) — a MessagePort from a throwaway MessageChannel is the only
  // one of those we can actually construct standalone. Its native
  // postMessage is shadowed with our own override (own-property lookup
  // beats the prototype's), so the port itself is never really used to
  // send anything, only to satisfy the type check and as a stable
  // identity for the page's own `e.source !== window.parent` filter.
  var fakeParent = new MessageChannel().port1;
  fakeParent.postMessage = function(data) {
    try { ChattyFlutterBridge.postMessage(JSON.stringify(data)); } catch (e) {}
  };
  try {
    Object.defineProperty(window, 'parent', { get: function() { return fakeParent; }, configurable: true });
  } catch (e) {}
  window.__chattyDeliver = function(json) {
    try {
      var data = JSON.parse(json);
      window.dispatchEvent(new MessageEvent('message', { data: data, origin: window.location.origin, source: fakeParent }));
    } catch (e) {}
  };
  // Suppress raw browser window.alert() calls (e.g. "Browser push notifications
  // are not supported on this browser" from EmbedClient.tsx)
  try {
    window.alert = function(msg) {
      try { console.log('[ChattyBridge] alert suppressed: ' + msg); } catch (e) {}
    };
  } catch (e) {}
  // Intercept getUserMedia so native host knows mic access was requested
  try {
    if (navigator.mediaDevices && navigator.mediaDevices.getUserMedia) {
      var _origGUM = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
      navigator.mediaDevices.getUserMedia = function(constraints) {
        try { fakeParent.postMessage({ type: 'chatty:mic-requested' }); } catch (e) {}
        return _origGUM(constraints);
      };
    }
  } catch (e) {}
  // Intercept geolocation so native host knows location access was requested
  try {
    if (navigator.geolocation && navigator.geolocation.getCurrentPosition) {
      var _origGCP = navigator.geolocation.getCurrentPosition.bind(navigator.geolocation);
      navigator.geolocation.getCurrentPosition = function(success, error, options) {
        try { fakeParent.postMessage({ type: 'chatty:location-requested' }); } catch (e) {}
        return _origGCP(success, error, options);
      };
    }
  } catch (e) {}
})();
''';

/// Exposed for test assertions and verification.
const String chattyBridgeShimJs = _bridgeShimJs;

/// Loads the bot's own web widget page (the exact code chatty.personaliai.com
/// serves at /embed/[botId]) in a WebView — guaranteed pixel-for-pixel and
/// feature-for-feature parity with the web widget, since it IS the web
/// widget, not a native reimplementation of it. See ChattyChatScreen for the
/// native-components alternative (more native feel, manually kept in parity).
class ChattyEmbedScreen extends StatefulWidget {
  final String botId;
  final String baseUrl;

  /// Optional override for the widget API host used to fetch pre-paint loading
  /// theme tokens. Defaults to [chattyDefaultBaseUrl] when [baseUrl] is the
  /// default hosted embed URL, or [baseUrl] for self-hosted deployments.
  final String? apiBaseUrl;
  final bool voiceOnly;
  final VoidCallback? onReady;
  final VoidCallback? onMessage;
  final VoidCallback? onClose;

  /// Called when the visitor taps the in-chat "enable notifications" control.
  /// This SDK never requests POST_NOTIFICATIONS itself — see
  /// ChattyChatScreen's own notification-bell doc comment for the same
  /// "reflect, never request" contract. Request the permission yourself
  /// here; the granted state is then reflected back into the page
  /// automatically.
  final void Function(String? botName)? onRequestNotificationPermission;

  /// Called when the page attempts to use the composer's mic (getUserMedia)
  /// and this app hasn't granted RECORD_AUDIO yet. The WebView itself is only
  /// ever told to deny that specific attempt — same "reflect, never request"
  /// contract as notifications above. Request the permission yourself here
  /// (e.g. `Permission.microphone.request()`); once granted, the visitor's
  /// next mic tap succeeds without any extra plumbing.
  final VoidCallback? onMicPermissionNeeded;

  /// Same contract as [onMicPermissionNeeded], for the attach menu's
  /// "Location" option (ACCESS_COARSE_LOCATION / ACCESS_FINE_LOCATION).
  final VoidCallback? onLocationPermissionNeeded;
  final double? topInset;
  final double? bottomInset;

  const ChattyEmbedScreen({
    super.key,
    required this.botId,
    this.baseUrl = chattyDefaultEmbedBaseUrl,
    this.apiBaseUrl,
    this.voiceOnly = false,
    this.topInset,
    this.bottomInset,
    this.onReady,
    this.onMessage,
    this.onClose,
    this.onRequestNotificationPermission,
    this.onMicPermissionNeeded,
    this.onLocationPermissionNeeded,
  });

  @override
  State<ChattyEmbedScreen> createState() => _ChattyEmbedScreenState();
}

class _ChattyEmbedScreenState extends State<ChattyEmbedScreen> with WidgetsBindingObserver {
  late final WebViewController _controller;

  String get _embedUrl {
    final base = widget.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$base/embed/${Uri.encodeComponent(widget.botId)}');
    final query = Map<String, String>.from(uri.queryParameters);
    query['platform'] = 'flutter';
    query['safeArea'] = 'true';
    if (widget.voiceOnly) query['voice'] = 'only';
    query['topInset'] = (widget.topInset ?? 0).toInt().toString();
    if (widget.bottomInset != null) {
      query['bottomInset'] = widget.bottomInset!.toInt().toString();
    }
    return uri.replace(queryParameters: query).toString();
  }

  String get _embedHost => Uri.tryParse(_embedUrl)?.host ?? '';

  String get _resolvedApiBaseUrl => widget.apiBaseUrl ??
      (widget.baseUrl != chattyDefaultEmbedBaseUrl ? widget.baseUrl : chattyDefaultBaseUrl);

  bool _pageReady = false;
  bool _loadError = false;
  bool _isOnline = true;
  bool _notifGranted = false;
  ChattyTheme? _theme;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadTheme();
    _checkNotifPermission();
    _initConnectivity();
    _initWebView();
  }

  @override
  void didUpdateWidget(covariant ChattyEmbedScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final urlChanged = oldWidget.botId != widget.botId ||
        oldWidget.baseUrl != widget.baseUrl ||
        oldWidget.voiceOnly != widget.voiceOnly;
    final apiChanged = oldWidget.apiBaseUrl != widget.apiBaseUrl;
    if (urlChanged || apiChanged) {
      _loadTheme();
    }
    if (urlChanged) {
      setState(() {
        _pageReady = false;
        _loadError = false;
      });
      _controller.loadRequest(Uri.parse(_embedUrl));
    } else if (oldWidget.topInset != widget.topInset ||
        oldWidget.bottomInset != widget.bottomInset) {
      _deliverSafeArea();
    }
  }

  Future<void> _loadTheme() async {
    final client = ChattyClient(widget.botId, baseUrl: _resolvedApiBaseUrl);
    try {
      final t = await client.getTheme();
      if (mounted) setState(() => _theme = t);
    } catch (_) {
      // Loading/offline screens fall back to the "minimal" design — the
      // embedded page itself owns all real theming regardless.
    } finally {
      client.close();
    }
  }

  Future<void> _initConnectivity() async {
    try {
      final result = await Connectivity().checkConnectivity();
      if (mounted) setState(() => _isOnline = _isConnected(result));
      _connectivitySub = Connectivity().onConnectivityChanged.listen((result) {
        if (mounted) setState(() => _isOnline = _isConnected(result));
      });
    } catch (_) {
      // Connectivity plugin unavailable (e.g. tests) — assume online.
    }
  }

  bool _isConnected(List<ConnectivityResult> result) =>
      result.isNotEmpty && !result.contains(ConnectivityResult.none);

  Future<void> _checkNotifPermission() async {
    try {
      final status = await ph.Permission.notification.status;
      if (!mounted) return;
      setState(() => _notifGranted = status.isGranted);
      if (_pageReady) {
        _deliverToPage({'type': 'chatty-notification-status', 'granted': _notifGranted});
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkNotifPermission();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _deliverSafeArea();
  }

  void _deliverSafeArea() {
    if (!_pageReady || !mounted) return;
    final padding = MediaQuery.maybePaddingOf(context);
    final top = widget.topInset ?? padding?.top ?? 0.0;
    final bottom = widget.bottomInset ?? padding?.bottom ?? 0.0;
    _deliverToPage({
      'type': 'chatty-safe-area',
      'top': top,
      'bottom': bottom,
    });
  }

  Future<void> _handlePlatformPermissionRequest(
    PlatformWebViewPermissionRequest request,
  ) async {
    final currentUrl = await _controller.currentUrl();
    if (!chattyIsTrustedEmbedOrigin(currentUrl, _embedHost)) {
      await request.deny();
      return;
    }

    final wantsMic = request.types.contains(WebViewPermissionResourceType.microphone);
    final onlyApprovedTypes = request.types.every(
      (t) => t == WebViewPermissionResourceType.microphone,
    );
    if (!wantsMic || !onlyApprovedTypes) {
      await request.deny();
      return;
    }

    final micGranted = await ph.Permission.microphone.status.isGranted;
    if (!micGranted) {
      widget.onMicPermissionNeeded?.call();
      await request.deny();
      return;
    }
    await request.grant();
  }

  void _initWebView() {
    late final PlatformWebViewControllerCreationParams params;
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    } else {
      params = const PlatformWebViewControllerCreationParams();
    }

    _controller = WebViewController.fromPlatformCreationParams(params)
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..addJavaScriptChannel(
        'ChattyFlutterBridge',
        onMessageReceived: (JavaScriptMessage message) {
          Map<String, dynamic> msg;
          try {
            msg = jsonDecode(message.message) as Map<String, dynamic>;
          } catch (_) {
            return;
          }
          switch (msg['type']) {
            case 'chatty:ready':
              if (mounted) setState(() => _pageReady = true);
              _deliverToPage({'type': 'chatty-notification-status', 'granted': _notifGranted});
              _deliverSafeArea();
              widget.onReady?.call();
            case 'chatty:message':
              widget.onMessage?.call();
            case 'chatty:close':
              widget.onClose?.call();
            case 'chatty-request-notification':
              widget.onRequestNotificationPermission?.call(msg['botName'] as String?);
            case 'chatty:mic-requested':
              ph.Permission.microphone.status.then((status) {
                if (!status.isGranted) widget.onMicPermissionNeeded?.call();
              });
            case 'chatty:location-requested':
              ph.Permission.locationWhenInUse.status.then((status) {
                if (!status.isGranted) widget.onLocationPermissionNeeded?.call();
              });
          }
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) => _controller.runJavaScript(_bridgeShimJs),
          onWebResourceError: (error) {
            if (error.isForMainFrame ?? true) {
              if (mounted) setState(() => _loadError = true);
            }
          },
          onNavigationRequest: (request) =>
              chattyEvaluateEmbedNavigation(request.url, _embedHost),
        ),
      )
      ..loadRequest(Uri.parse(_embedUrl));

    // Configure platform-specific WebView security & media permissions on BOTH
    // Android and iOS (WebKit), enforcing origin verification and our
    // "reflect, never request" permission contract.
    final platform = _controller.platform;
    if (platform is AndroidWebViewController) {
      platform.setTextZoom(100);
      platform.setMediaPlaybackRequiresUserGesture(false);
      platform.setOnPlatformPermissionRequest(_handlePlatformPermissionRequest);
      platform.setGeolocationPermissionsPromptCallbacks(
        onShowPrompt: (params) async {
          if (!chattyIsTrustedEmbedOrigin(params.origin, _embedHost)) {
            return const GeolocationPermissionsResponse(allow: false, retain: false);
          }
          final granted = await ph.Permission.locationWhenInUse.status.isGranted;
          if (!granted) widget.onLocationPermissionNeeded?.call();
          return GeolocationPermissionsResponse(allow: granted, retain: false);
        },
      );
    } else if (platform is WebKitWebViewController) {
      platform.setOnPlatformPermissionRequest(_handlePlatformPermissionRequest);
    }
  }

  void _deliverToPage(Map<String, dynamic> payload) {
    final json = jsonEncode(jsonEncode(payload));
    _controller.runJavaScript('window.__chattyDeliver && window.__chattyDeliver($json);');
  }

  void _retry() {
    setState(() {
      _loadError = false;
      _pageReady = false;
    });
    _controller.reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final designId = chattyNormalizeWidgetStyle(_theme?.widgetStyle);
    final t = chattyDesignTokens[designId] ?? chattyDesignTokens['minimal']!;

    if (!_isOnline) {
      return _OfflineOrErrorView(
        title: "You're offline",
        body: 'Check your connection and try again.',
        bg: t.containerBg,
        fg: t.headerText,
        onRetry: _retry,
      );
    }
    if (_loadError) {
      return _OfflineOrErrorView(
        title: "Couldn't load chat",
        body: null,
        bg: t.containerBg,
        fg: t.headerText,
        onRetry: _retry,
      );
    }

    return Container(
      color: t.containerBg,
      child: SafeArea(
        top: widget.topInset == null,
        bottom: false,
        child: Stack(
          children: [
            WebViewWidget(controller: _controller),
            if (!_pageReady)
              Positioned.fill(
                child: Container(
                  color: t.containerBg,
                  child: Center(child: CircularProgressIndicator(color: t.userBubbleBg)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _OfflineOrErrorView extends StatelessWidget {
  final String title;
  final String? body;
  final Color bg;
  final Color fg;
  final VoidCallback onRetry;

  const _OfflineOrErrorView({
    required this.title,
    required this.body,
    required this.bg,
    required this.fg,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: bg,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: TextStyle(color: fg, fontSize: 17, fontWeight: FontWeight.w700)),
          if (body != null) ...[
            const SizedBox(height: 6),
            Text(
              body!,
              style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 14),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: 16),
          ElevatedButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}

/// Standalone LiveKit voice-agent surface using the official Chatty web UI.
class ChattyVoiceScreen extends StatelessWidget {
  final String botId;
  final String baseUrl;
  final String? apiBaseUrl;
  final VoidCallback? onReady;
  final VoidCallback? onMessage;
  final VoidCallback? onClose;
  final VoidCallback? onMicPermissionNeeded;
  final double? topInset;
  final double? bottomInset;

  const ChattyVoiceScreen({
    super.key,
    required this.botId,
    this.baseUrl = chattyDefaultEmbedBaseUrl,
    this.apiBaseUrl,
    this.onReady,
    this.onMessage,
    this.onClose,
    this.onMicPermissionNeeded,
    this.topInset,
    this.bottomInset,
  });

  @override
  Widget build(BuildContext context) => ChattyEmbedScreen(
        botId: botId,
        baseUrl: baseUrl,
        apiBaseUrl: apiBaseUrl,
        voiceOnly: true,
        onReady: onReady,
        onMessage: onMessage,
        onClose: onClose,
        onMicPermissionNeeded: onMicPermissionNeeded,
        topInset: topInset,
        bottomInset: bottomInset,
      );
}
