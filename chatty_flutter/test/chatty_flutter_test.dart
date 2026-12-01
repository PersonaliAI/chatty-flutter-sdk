import 'dart:async';
import 'dart:convert';

import 'package:chatty_flutter/chatty_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

http.StreamedResponse _sseResponse(List<String> lines, {int statusCode = 200}) {
  final payload = '${lines.join('\n')}\n';
  return http.StreamedResponse(
    Stream<List<int>>.fromIterable([utf8.encode(payload)]),
    statusCode,
    headers: const {'content-type': 'text/event-stream'},
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Chatty Theming & Design Tokens', () {
    test('chattyNormalizeWidgetStyle resolves legacy style ids to a current design key', () {
      expect(chattyNormalizeWidgetStyle('minimal:#fff:bubble'), 'minimal');
      expect(chattyNormalizeWidgetStyle('liquid'), 'glassmorphism'); // LEGACY_STYLE_MAP
      expect(chattyNormalizeWidgetStyle(null), 'minimal');
      expect(chattyNormalizeWidgetStyle('unknown-style-id'), 'minimal');
    });

    test('every design key has a matching ChattyDesignTokens entry', () {
      for (final key in chattyDesignTokens.keys) {
        expect(chattyDesignTokens[key], isNotNull);
        final t = chattyDesignTokens[key]!;
        expect(t.userBubbleBg, isNotNull);
        expect(t.botBubbleBg, isNotNull);
      }
    });

    test('ChattyColorScheme parses sendBtn, sendButton alias, and inputBar icon', () {
      final primary = ChattyColorScheme.fromJson({
        'sendBtn': {'bg': '#112233', 'text': '#ffffff'},
        'inputBar': {'bg': '#fafafa', 'text': '#111111', 'icon': '#6b7280'},
      });
      expect(primary.sendBtn?.bg, '#112233');
      expect(primary.sendBtn?.text, '#ffffff');
      expect(primary.inputBar?.icon, '#6b7280');

      final legacy = ChattyColorScheme.fromJson({
        'sendButton': {'bg': '#445566', 'text': '#eeeeee'},
      });
      expect(legacy.sendBtn?.bg, '#445566');
      expect(legacy.sendBtn?.text, '#eeeeee');
    });
  });

  group('ChattyClient - Backend SSE Wire Format & Enterprise API', () {
    test('sendMessageStream parses backend type:"token" and type:"done" SSE frames', () async {
      http.BaseRequest? captured;
      final mockClient = MockClient.streaming((request, bodyStream) async {
        captured = request;
        return _sseResponse([
          'data: {"type":"token","text":"Hello"}',
          'data: {"type":"token","text":" world"}',
          'data: {"type":"done","reply":"Hello world!"}',
          'data: {"type":"token","text":"ignored after done"}',
        ]);
      });

      final client = ChattyClient(
        'bot-123',
        baseUrl: 'https://proxy.example.com/chatty',
        client: mockClient,
      );
      final tokens = <String>[];
      String? doneReply;

      final result = await client.sendMessageStream(
        'sess-1',
        'Hi',
        onToken: tokens.add,
        onDone: (r) => doneReply = r,
      );

      expect(captured?.url.toString(), 'https://proxy.example.com/chatty/api/widget/chat/stream');
      expect(tokens, ['Hello', ' world']);
      expect(doneReply, 'Hello world!');
      expect(result.reply, 'Hello world!');
      expect(result.aiPaused, isFalse);
    });

    test('sendMessageStream handles type:"delta" frames and trailing type:"paused" after done', () async {
      final mockClient = MockClient.streaming((_, __) async {
        return _sseResponse([
          'data: {"type":"token","text":"Routing "}',
          'data: {"type":"delta","text":"to agent"}',
          'data: {"type":"done","reply":"Routing to agent"}',
          'data: {"type":"paused"}',
        ]);
      });

      final client = ChattyClient('bot-delta', client: mockClient);
      final chunks = <String>[];
      var paused = false;

      final res = await client.sendMessageStream(
        'ci-1',
        'human please',
        onToken: chunks.add,
        onPaused: () => paused = true,
      );

      expect(chunks, ['Routing ', 'to agent']);
      expect(res.reply, 'Routing to agent');
      expect(res.aiPaused, isTrue);
      expect(paused, isTrue);
    });

    test('sendMessageStream handles type:"paused" and type:"error" and legacy frames', () async {
      // 1. Paused stream
      final pausedClient = ChattyClient(
        'bot-1',
        client: MockClient.streaming((_, __) async {
          return _sseResponse([
            'data: {"type":"paused"}',
          ]);
        }),
      );
      var pausedCalled = false;
      final pausedRes = await pausedClient.sendMessageStream(
        's1',
        'help',
        onToken: (_) {},
        onPaused: () => pausedCalled = true,
      );
      expect(pausedCalled, isTrue);
      expect(pausedRes.aiPaused, isTrue);

      // 2. Error event
      final errorClient = ChattyClient(
        'bot-1',
        client: MockClient.streaming((_, __) async {
          return _sseResponse([
            'data: {"type":"error","detail":"Model timeout"}',
          ]);
        }),
      );
      await expectLater(
        errorClient.sendMessageStream('s1', 'hi', onToken: (_) {}),
        throwsA(isA<ChattyStreamException>().having((e) => e.detail, 'detail', 'Model timeout')),
      );

      // 3. Legacy fallback format
      final legacyClient = ChattyClient(
        'bot-1',
        client: MockClient.streaming((_, __) async {
          return _sseResponse([
            'data: not-json',
            'data: {"token":"Leg"}',
            'data: {"token":"acy"}',
            'data: {"done":true}',
          ]);
        }),
      );
      final legacyTokens = <String>[];
      final legacyRes = await legacyClient.sendMessageStream('s1', 'hi', onToken: legacyTokens.add);
      expect(legacyTokens, ['Leg', 'acy']);
      expect(legacyRes.reply, 'Legacy');
    });

    test('identify exchanges identity token, attaches X-Chatty-Visitor, and logout clears it', () async {
      final seenRequests = <http.Request>[];
      final mockClient = MockClient((request) async {
        seenRequests.add(request);
        if (request.url.path.endsWith('/api/widget/identity')) {
          return http.Response(
            jsonEncode({
              'visitor_token': 'vtok-secret-123',
              'session_id': 'ci-session-42',
              'expires_at': '2026-12-31T00:00:00Z',
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/api/widget/identity/logout')) {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        if (request.url.path.endsWith('/api/widget/chat')) {
          return http.Response(jsonEncode({'reply': 'Authed hi', 'session_id': 'ci-session-42'}), 200);
        }
        return http.Response('{}', 200);
      });

      final client = ChattyClient('bot-uuid', client: mockClient);
      final identity = await client.identify('signed-jwt-abc');

      expect(identity.visitorToken, 'vtok-secret-123');
      expect(identity.sessionId, 'ci-session-42');
      expect(client.visitorToken, 'vtok-secret-123');

      final idBody = jsonDecode(seenRequests[0].body) as Map<String, dynamic>;
      expect(idBody['bot_id'], 'bot-uuid');
      expect(idBody['identity_token'], 'signed-jwt-abc');

      await client.sendMessage(identity.sessionId, 'Hello');
      expect(seenRequests[1].headers['X-Chatty-Visitor'], 'vtok-secret-123');

      await client.logout();
      expect(seenRequests[2].url.path, '/api/widget/identity/logout');
      expect(seenRequests[2].headers['X-Chatty-Visitor'], 'vtok-secret-123');
      expect(client.visitorToken, isNull);
    });

    test('voice, push, feedback, csat, and URL-encoded query params work end-to-end', () async {
      final seen = <http.Request>[];
      final mockClient = MockClient((request) async {
        seen.add(request);
        if (request.url.path.endsWith('/api/widget/voice/token')) {
          return http.Response(
            jsonEncode({
              'serverUrl': 'wss://lk.example.com',
              'participantToken': 'jwt-lk',
              'roomName': 'chatty-bot-s1-nonce1',
              'participantName': 'Alice',
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/api/widget/voice/config')) {
          return http.Response(
            jsonEncode({
              'enabled': true,
              'mode': 'realtime',
              'welcome_message': 'Speak now',
              'expression_enabled': true,
              'visualizer': 'orb',
              'agent_name': 'voice-agent',
              'stt_language': 'es-ES',
              'max_duration_minutes': 20,
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'ok': true, 'registered': true, 'reset': true}), 200);
      });

      final client = ChattyClient('bot+id/1', visitorToken: 'tok-9', client: mockClient);

      final voiceToken = await client.createVoiceToken(
        'ci-1',
        participantName: 'Alice',
        visitorTimezone: 'America/New_York',
        roomNonce: 'nonce1',
        voiceLanguage: 'es-ES',
      );
      expect(voiceToken.roomName, 'chatty-bot-s1-nonce1');
      final vtBody = jsonDecode(seen[0].body) as Map<String, dynamic>;
      expect(vtBody['room_nonce'], 'nonce1');
      expect(vtBody['voice_language'], 'es-ES');
      expect(seen[0].headers['X-Chatty-Visitor'], 'tok-9');

      final cfg = await client.getVoiceConfig();
      expect(cfg.enabled, isTrue);
      expect(cfg.mode, 'realtime');
      expect(seen[1].url.queryParameters['bot_id'], 'bot+id/1');

      await client.resetVoiceSession('ci-1');
      expect(seen[2].url.path, '/api/widget/voice/reset');

      await client.registerPushToken(sessionId: 'ci-1', subscriptionId: 'sub-1');
      final pushBody = jsonDecode(seen[3].body) as Map<String, dynamic>;
      expect(pushBody['platform'], 'flutter');
      expect(pushBody['subscription_id'], 'sub-1');

      await client.submitFeedback('ci-1', 'up');
      expect(seen[4].url.path, '/api/widget/feedback');

      await client.submitCsat('ci-1', 5, comment: 'Great support');
      final csatBody = jsonDecode(seen[5].body) as Map<String, dynamic>;
      expect(csatBody['rating'], 5);
      expect(csatBody['comment'], 'Great support');

      await client.poll('ci-1', '2026-01-01T00:00:00+05:30');
      expect(seen[6].url.queryParameters['after'], '2026-01-01T00:00:00+05:30');
    });
  });

  group('ChattyController - Disposal Safety & Human Agent Polling', () {
    test('disposing controller while async theme/stream requests are in flight never throws', () async {
      final themeCompleter = Completer<http.Response>();
      final mockClient = MockClient((request) => themeCompleter.future);

      final controller = ChattyController(
        botId: 'bot-dispose',
        httpClient: mockClient,
        pollInterval: const Duration(hours: 1),
      );
      var notifyCount = 0;
      controller.addListener(() => notifyCount++);

      // Dispose immediately before _init() finishes awaiting getTheme().
      controller.dispose();
      themeCompleter.complete(http.Response(jsonEncode({'name': 'Late Bot'}), 200));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(notifyCount, 0);
      expect(controller.ready, isFalse);
    });

    test('poll maps sender=="human" and sender=="agent" to ChattyRole.agent', () async {
      final mockClient = MockClient((request) async {
        if (request.url.path.endsWith('/api/widget/theme')) {
          return http.Response(jsonEncode({'name': 'Support Bot', 'welcome_message': 'Hi!'}), 200);
        }
        if (request.url.path.endsWith('/api/widget/poll')) {
          return http.Response(
            jsonEncode({
              'messages': [
                {'content': 'Human reply', 'created_at': '2026-06-01T10:00:01Z', 'sender': 'human'},
                {'content': 'Agent reply', 'created_at': '2026-06-01T10:00:02Z', 'sender': 'agent'},
                {'content': 'Bot reply', 'created_at': '2026-06-01T10:00:03Z', 'sender': 'assistant'},
              ],
              'ai_paused': true,
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final received = <ChattyMessage>[];
      final controller = ChattyController(
        botId: 'bot-poll',
        httpClient: mockClient,
        pollInterval: const Duration(hours: 1),
        onMessage: received.add,
      );

      // Wait for _init() to complete.
      for (var i = 0; i < 20 && !controller.ready; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.ready, isTrue);

      await controller.pollNow();

      expect(controller.aiPaused, isTrue);
      expect(received.length, 3);
      expect(received[0].role, ChattyRole.agent);
      expect(received[0].text, 'Human reply');
      expect(received[1].role, ChattyRole.agent);
      expect(received[1].text, 'Agent reply');
      expect(received[2].role, ChattyRole.assistant);

      controller.dispose();
    });

    test('bootstraps anonymous ci- identity on init, logout, and clearChat using pluggable ChattyStorage', () async {
      final secureStore = _InMemoryChattyStorage();
      var identityCounter = 0;
      final seenRequests = <http.Request>[];

      final mockClient = MockClient((request) async {
        seenRequests.add(request);
        if (request.url.path.endsWith('/api/widget/theme')) {
          return http.Response(jsonEncode({'name': 'Support Bot', 'welcome_message': 'Hi!'}), 200);
        }
        if (request.url.path.endsWith('/api/widget/identity')) {
          identityCounter++;
          return http.Response(
            jsonEncode({
              'visitor_token': 'vtok-anon-$identityCounter',
              'session_id': 'ci-anon-$identityCounter',
              'expires_at': '2099-01-01T00:00:00Z',
            }),
            200,
          );
        }
        if (request.url.path.endsWith('/api/widget/identity/logout')) {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        if (request.url.path.endsWith('/api/widget/poll')) {
          final vtok = request.headers['X-Chatty-Visitor'];
          if (vtok == null || vtok.isEmpty) {
            return http.Response(jsonEncode({'detail': 'Visitor credential required'}), 401);
          }
          return http.Response(jsonEncode({'messages': [], 'ai_paused': false}), 200);
        }
        return http.Response('{}', 200);
      });

      final controller = ChattyController(
        botId: 'bot-anon-boot',
        httpClient: mockClient,
        storage: secureStore,
        pollInterval: const Duration(hours: 1),
      );

      for (var i = 0; i < 30 && !controller.ready; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.ready, isTrue);
      expect(controller.sessionId, 'ci-anon-1');
      expect(controller.visitorToken, 'vtok-anon-1');
      expect(secureStore.data['chatty_vtok_bot-anon-boot_app'], 'vtok-anon-1');

      // Polling attaches X-Chatty-Visitor header and succeeds (no 401!)
      await controller.pollNow();
      final pollReq = seenRequests.lastWhere((r) => r.url.path.endsWith('/api/widget/poll'));
      expect(pollReq.headers['X-Chatty-Visitor'], 'vtok-anon-1');

      // clearChat rotates to a new credentialed ci- session
      await controller.clearChat();
      expect(controller.sessionId, 'ci-anon-2');
      expect(controller.visitorToken, 'vtok-anon-2');
      final clearIdReq = seenRequests.lastWhere((r) => r.url.path.endsWith('/api/widget/identity'));
      expect((jsonDecode(clearIdReq.body) as Map<String, dynamic>)['new_conversation'], isTrue);

      // logout revokes old token and immediately bootstraps a fresh anonymous ci- session
      await controller.logout();
      expect(controller.sessionId, 'ci-anon-3');
      expect(controller.visitorToken, 'vtok-anon-3');
      expect(secureStore.data['chatty_vtok_bot-anon-boot_app'], 'vtok-anon-3');

      controller.dispose();
    });
  });

  group('ChattyMarkdown - LaTeX Math Extraction', () {
    test('extracts inline math equations into placeholders', () {
      const raw = 'The speed of light is related by \$E = mc^2\$ in physics.';
      final (text, spans) = chattyExtractMath(raw);

      expect(spans.length, 1);
      expect(spans[0].latex, 'E = mc^2');
      expect(spans[0].isBlock, false);
      expect(text, contains('ChattyMathSpanZ0Z'));
    });

    test('extracts block math equations into placeholders', () {
      const raw = 'The formula is:\n\$\$\nx = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}\n\$\$';
      final (text, spans) = chattyExtractMath(raw);

      expect(spans.length, 1);
      expect(spans[0].latex, 'x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}');
      expect(spans[0].isBlock, true);
      expect(text, contains('ChattyMathSpanZ0Z'));
    });

    test('extracts multiple mixed inline and block equations preserving order', () {
      const raw = 'Inline \$a^2 + b^2 = c^2\$ and block:\n\$\$\\sum_{i=1}^n i = \\frac{n(n+1)}{2}\$\$\nand \$x_i \\ge 0\$.';
      final (text, spans) = chattyExtractMath(raw);

      expect(spans.length, 3);
      expect(spans[0].isBlock, true);
      expect(spans[0].latex, contains('\\sum_{i=1}^n'));
      expect(spans[1].isBlock, false);
      expect(spans[1].latex, 'a^2 + b^2 = c^2');
      expect(spans[2].isBlock, false);
      expect(spans[2].latex, 'x_i \\ge 0');

      expect(text, contains('ChattyMathSpanZ0Z'));
      expect(text, contains('ChattyMathSpanZ1Z'));
      expect(text, contains('ChattyMathSpanZ2Z'));
    });

    test('preserves LaTeX formatting characters without markdown syntax collisions', () {
      const raw = 'Subscripts \$a_1, a_2\$ and asterisks \$A * B\$ and carets \$x^2\$.';
      final (text, spans) = chattyExtractMath(raw);

      expect(spans.length, 3);
      expect(text, isNot(contains('a_1')));
      expect(text, isNot(contains('A * B')));
      expect(text, isNot(contains('x^2')));
    });
  });

  group('ChattyMarkdown - Widget Rendering & Security', () {
    test('chattyIsAllowedUrl allows only https, http, and mailto schemes', () {
      expect(chattyIsAllowedUrl('https://chatty.personaliai.com'), isTrue);
      expect(chattyIsAllowedUrl('http://example.com'), isTrue);
      expect(chattyIsAllowedUrl('mailto:support@personaliai.com'), isTrue);
      expect(chattyIsAllowedUrl('javascript:alert(1)'), isFalse);
      expect(chattyIsAllowedUrl('JAVASCRIPT:alert(1)'), isFalse);
      expect(chattyIsAllowedUrl('data:text/html,<script>alert(1)</script>'), isFalse);
      expect(chattyIsAllowedUrl('file:///etc/passwd'), isFalse);
      expect(chattyIsAllowedUrl('intent://scan'), isFalse);
      expect(chattyIsAllowedUrl(''), isFalse);
    });

    testWidgets('renders markdown text formatting correctly', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ChattyMarkdown(
              '# Heading 1\n\nThis is **bold**, *italic*, and `inline code`.\n\n- Item 1\n- Item 2\n\n> A quote',
              color: Colors.black,
            ),
          ),
        ),
      );

      final richTextFinder = find.byType(RichText);
      expect(richTextFinder, findsWidgets);

      bool hasRichTextContaining(String pattern) {
        return find.byWidgetPredicate((widget) {
          if (widget is RichText) {
            return widget.text.toPlainText().contains(pattern);
          }
          return false;
        }).evaluate().isNotEmpty;
      }

      expect(hasRichTextContaining('Heading 1'), isTrue);
      expect(hasRichTextContaining('bold'), isTrue);
      expect(hasRichTextContaining('Item 1'), isTrue);
      expect(hasRichTextContaining('Item 2'), isTrue);
    });

    testWidgets('renders ragged GFM tables without throwing Table column assertion errors', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ChattyMarkdown(
              '| Col 1 | Col 2 | Col 3 |\n| --- | --- | --- |\n| Only one |\n| A | B | C | D |\n\n\$\$E = mc^2\$\$',
              color: Colors.black,
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final table = tester.widget<Table>(find.byType(Table));
      final colCounts = table.children.map((row) => row.children.length).toSet();
      expect(colCounts.length, 1);
      expect(colCounts.first, greaterThanOrEqualTo(3));
    });

    testWidgets('blocks javascript: links while allowing https: links via onLinkTap', (tester) async {
      final tapped = <Uri>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChattyMarkdown(
              'Safe [Docs](https://docs.personaliai.com) and unsafe [Bad](javascript:alert(1)).',
              color: Colors.black,
              onLinkTap: tapped.add,
            ),
          ),
        ),
      );

      // Only the safe link should be wrapped in a GestureDetector.
      final linkDetectors = find.byType(GestureDetector);
      expect(linkDetectors, findsOneWidget);

      await tester.tap(linkDetectors);
      await tester.pump();

      expect(tapped.length, 1);
      expect(tapped.first.toString(), 'https://docs.personaliai.com');
    });
  });

  group('ChattyChatScreen - Composer Send Button State', () {
    testWidgets('Send button stays disabled when empty and enables live as user types', (tester) async {
      final mockClient = MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('/api/widget/theme')) {
          final bytes = utf8.encode(jsonEncode({'name': 'Test Bot', 'welcome_message': 'Welcome!'}));
          return http.StreamedResponse(Stream.value(bytes), 200);
        }
        if (request.url.path.endsWith('/api/widget/chat/stream')) {
          return _sseResponse([
            'data: {"type":"token","text":"Reply"}',
            'data: {"type":"done","reply":"Reply"}',
          ]);
        }
        return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
      });

      final controller = ChattyController(
        botId: 'bot-ui',
        httpClient: mockClient,
        pollInterval: const Duration(hours: 1),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChattyChatScreen(
              botId: 'bot-ui',
              controller: controller,
            ),
          ),
        ),
      );

      // Let _init() finish and render the chat UI.
      for (var i = 0; i < 20 && !controller.ready; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pump(const Duration(milliseconds: 50));
      expect(controller.ready, isTrue);

      final sendFinder = find.byKey(const Key('chatty_send_button'));
      expect(sendFinder, findsOneWidget);

      // Initially disabled because input is empty.
      expect(tester.widget<InkWell>(sendFinder).onTap, isNull);

      // Typing enables the send button immediately without needing external state changes.
      await tester.enterText(find.byType(TextField), 'Hello assistant');
      await tester.pump();
      expect(tester.widget<InkWell>(sendFinder).onTap, isNotNull);

      // Clearing whitespace disables it again.
      await tester.enterText(find.byType(TextField), '   ');
      await tester.pump();
      expect(tester.widget<InkWell>(sendFinder).onTap, isNull);

      // Typing and tapping sends the streamed message and clears input.
      await tester.enterText(find.byType(TextField), 'Ping');
      await tester.pump();
      await tester.tap(sendFinder);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));

      expect(controller.messages.any((m) => m.role == ChattyRole.assistant && m.text == 'Reply'), isTrue);

      // Cleanly unmount animations & dispose controller timers.
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  });

  group('ChattyEmbedScreen - Bridge Protocol & Fail-Closed Security', () {
    test('chattyIsTrustedEmbedOrigin enforces https + exact host (and http only on loopback)', () {
      expect(chattyIsTrustedEmbedOrigin('https://chatty.personaliai.com/embed/1', 'chatty.personaliai.com'), isTrue);
      expect(chattyIsTrustedEmbedOrigin('http://chatty.personaliai.com/embed/1', 'chatty.personaliai.com'), isFalse);
      expect(chattyIsTrustedEmbedOrigin('https://chatty.personaliai.com.evil.com/embed/1', 'chatty.personaliai.com'), isFalse);
      expect(chattyIsTrustedEmbedOrigin('http://localhost:3000/embed/1', 'localhost'), isTrue);
      expect(chattyIsTrustedEmbedOrigin('file:///etc/passwd', 'chatty.personaliai.com'), isFalse);
      expect(chattyIsTrustedEmbedOrigin('javascript:alert(1)', 'chatty.personaliai.com'), isFalse);
    });

    test('chattyEvaluateEmbedNavigation fails closed on dangerous schemes and routes external links out', () {
      final externalOpened = <Uri>[];
      const host = 'chatty.personaliai.com';

      expect(
        chattyEvaluateEmbedNavigation('https://chatty.personaliai.com/embed/abc', host, onExternalUrl: externalOpened.add),
        NavigationDecision.navigate,
      );
      expect(
        chattyEvaluateEmbedNavigation('file:///data/local/tmp/secret', host, onExternalUrl: externalOpened.add),
        NavigationDecision.prevent,
      );
      expect(
        chattyEvaluateEmbedNavigation('javascript:alert(1)', host, onExternalUrl: externalOpened.add),
        NavigationDecision.prevent,
      );
      expect(
        chattyEvaluateEmbedNavigation('content://com.android.contacts/data', host, onExternalUrl: externalOpened.add),
        NavigationDecision.prevent,
      );
      expect(
        chattyEvaluateEmbedNavigation('intent://evil/#Intent;end', host, onExternalUrl: externalOpened.add),
        NavigationDecision.prevent,
      );
      expect(externalOpened, isEmpty);

      expect(
        chattyEvaluateEmbedNavigation('https://docs.personaliai.com', host, onExternalUrl: externalOpened.add),
        NavigationDecision.prevent,
      );
      expect(externalOpened.map((u) => u.toString()), ['https://docs.personaliai.com']);
    });

    test('bridge shim JS contains fakeParent window.parent override and origin', () {
      expect(chattyBridgeShimJs, contains('window.__chattyBridgeInstalled'));
      expect(chattyBridgeShimJs, contains('var fakeParent = new MessageChannel().port1;'));
      expect(chattyBridgeShimJs, contains('ChattyFlutterBridge.postMessage(JSON.stringify(data))'));
      expect(chattyBridgeShimJs, contains("Object.defineProperty(window, 'parent'"));
      expect(chattyBridgeShimJs, contains('window.__chattyDeliver'));
      expect(chattyBridgeShimJs, contains('origin: window.location.origin'));
    });

    test('bridge shim JS suppresses raw browser alert dialogs', () {
      expect(chattyBridgeShimJs, contains('window.alert = function(msg)'));
      expect(chattyBridgeShimJs, contains('[ChattyBridge] alert suppressed'));
    });

    test('bridge shim JS intercepts getUserMedia for microphone permission reflection', () {
      expect(chattyBridgeShimJs, contains('navigator.mediaDevices.getUserMedia'));
      expect(chattyBridgeShimJs, contains("type: 'chatty:mic-requested'"));
    });

    test('bridge shim JS intercepts geolocation for location permission reflection', () {
      expect(chattyBridgeShimJs, contains('navigator.geolocation.getCurrentPosition'));
      expect(chattyBridgeShimJs, contains("type: 'chatty:location-requested'"));
    });

    test('notification status delivery JSON payload is correctly serialized for evaluateJavascript', () {
      final payload = {'type': 'chatty-notification-status', 'granted': true};
      final json = jsonEncode(jsonEncode(payload));
      final script = 'window.__chattyDeliver && window.__chattyDeliver($json);';

      expect(script, contains('chatty-notification-status'));
      expect(script, contains('granted'));
      expect(script, contains('true'));
    });

    test('handles valid outbound bridge messages correctly', () {
      final validMessages = [
        {'type': 'chatty:ready'},
        {'type': 'chatty:message', 'role': 'assistant'},
        {'type': 'chatty:close'},
        {'type': 'chatty-request-notification', 'botName': 'ChattyBot'},
        {'type': 'chatty:mic-requested'},
        {'type': 'chatty:location-requested'},
      ];

      for (final msg in validMessages) {
        final encoded = jsonEncode(msg);
        final decoded = jsonDecode(encoded) as Map<String, dynamic>;
        expect(decoded['type'], msg['type']);
      }
    });
  });
}

class _InMemoryChattyStorage implements ChattyStorage {
  final Map<String, String> data = {};

  @override
  Future<String?> getItem(String key) async => data[key];

  @override
  Future<void> setItem(String key, String value) async {
    data[key] = value;
  }

  @override
  Future<void> removeItem(String key) async {
    data.remove(key);
  }
}
