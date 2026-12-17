import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:affiliateo/affiliateo.dart';
import 'package:affiliateo/src/chat.dart';
import 'package:affiliateo/src/chat_rules.dart';
import 'package:affiliateo/src/chat_token_store.dart';
import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

// 4.20.0 on screen: the words on the bubble and the pill's place, the chat page
// that is loaded ahead, drawn by a tap as the same web view and kept, every
// reason it is thrown away, opening with no wait for the network, and the call
// that counts who saw the bubble. The rules are tested without a screen in
// chat_open_test.dart.

// ── A stand-in web view that keeps what it was asked ─────────────────────

/// Every web view made, in order.
final List<Web> webs = <Web>[];

class _FakeWebViewPlatform extends WebViewPlatform {
  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) =>
      Web(params);

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(PlatformNavigationDelegateCreationParams params) =>
      _FakeNavigationDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(PlatformWebViewWidgetCreationParams params) =>
      _FakeWebViewWidget(params);
}

class Web extends PlatformWebViewController {
  Web(super.params) : super.implementation() {
    webs.add(this);
  }

  /// The addresses it loaded, and the scripts run in it, newest last.
  final List<String> loads = <String>[];
  final List<String> scripts = <String>[];
  final Map<String, void Function(JavaScriptMessage message)> _channels = {};
  late final _FakeNavigationDelegate delegate;

  /// Thrown away: nothing of the chat is left in it.
  bool get gone => loads.last == 'about:blank';

  /// What its address tells the page.
  Map<String, String> get told => Uri.splitQueryString(loads.last.split('#').last);

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}

  @override
  Future<void> setBackgroundColor(Color color) async {}

  @override
  Future<void> addJavaScriptChannel(JavaScriptChannelParams javaScriptChannelParams) async {
    _channels[javaScriptChannelParams.name] = javaScriptChannelParams.onMessageReceived;
  }

  @override
  Future<void> setPlatformNavigationDelegate(PlatformNavigationDelegate handler) async =>
      delegate = handler as _FakeNavigationDelegate;

  @override
  Future<void> loadRequest(LoadRequestParams params) async => loads.add(params.uri.toString());

  @override
  Future<void> runJavaScript(String javaScript) async => scripts.add(javaScript);

  @override
  Future<String?> currentUrl() async => loads.last;

  /// A message from the page: with the key in front once it was given one.
  void says(Map<String, Object?> message) {
    final given = scripts.map((s) => RegExp("var k='([0-9a-f]+)'").firstMatch(s)?.group(1)).whereType<String>();
    final json = jsonEncode(message);
    if (given.isEmpty) {
      _channels[chatBridgeName]!(JavaScriptMessage(message: json));
    } else {
      _channels[chatKeyedBridgeName]!(JavaScriptMessage(message: '${given.last}$json'));
    }
  }

  /// A message with no key, as a frame inside the page could send.
  void frameSays(Map<String, Object?> message) {
    for (final channel in _channels.values) {
      channel(JavaScriptMessage(message: jsonEncode(message)));
    }
  }

  void fails({bool? mainFrame = true, WebResourceErrorType type = WebResourceErrorType.hostLookup}) =>
      delegate.onError(WebResourceError(
        errorCode: -2,
        description: 'no network',
        errorType: type,
        isForMainFrame: mainFrame,
      ));

  void finishes() => delegate.onFinished(loads.last);

  List<String> get hostScripts => scripts.where((s) => s.contains('__affiliateoChatOpen')).toList();
}

class _FakeNavigationDelegate extends PlatformNavigationDelegate {
  _FakeNavigationDelegate(super.params) : super.implementation();

  late final PageEventCallback onFinished;
  late final WebResourceErrorCallback onError;

  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback onNavigationRequest) async {}

  @override
  Future<void> setOnPageFinished(PageEventCallback onPageFinished) async => onFinished = onPageFinished;

  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback onWebResourceError) async => onError = onWebResourceError;
}

class _FakeWebViewWidget extends PlatformWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand(key: ValueKey<String>('chat-page'));
}

// ── The app, the phone and the server under test ─────────────────────────

const appId = 'app_1';
const posKey = 'affiliateo_chat_pos_$appId';
final openedKey = chatOpenedKey(appId);
final seenKey = chatSeenKey(appId);
final token = 'lct_${'A' * 43}';
final otherToken = 'lct_${'B' * 43}';

const words = ChatBubbleConfig(
  label: 'Chat with us',
  labels: {'es': 'Habla con nosotros', 'ar': 'تحدث معنا'},
);

/// Who the SDK knows.
String? userId;
String? visitorId;
String? deviceId;
bool optedOut = false;

/// The time the chat goes by.
DateTime now = DateTime(2026, 12, 16, 12);

/// What the phone's secure store holds.
final Map<String, String> secrets = <String, String>{};

/// What the server was asked, and what it answers.
final List<http.Request> requests = <http.Request>[];
Map<String, Object?> configAnswer = <String, Object?>{};
int configStatus = 200;
Completer<void>? configGate;
int seenStatus = 200;

Iterable<http.Request> asked(String path) => requests.where((r) => r.url.path.endsWith(path));

Future<http.Response> _answer(http.Request request) async {
  requests.add(request);
  if (request.url.path.endsWith('/config')) {
    await configGate?.future;
    return http.Response(jsonEncode(configAnswer), configStatus);
  }
  if (request.url.path.endsWith('/reach')) return http.Response('{"ok":true}', seenStatus);
  return http.Response('{}', 200);
}

ChatEnv env() => ChatEnv(
      apiBase: 'https://affiliateo.com',
      appId: appId,
      deviceId: () => deviceId,
      visitorId: () => visitorId,
      userId: () => userId,
      optedOut: () => optedOut,
      log: (_) {},
    );

PageRoute<T> _page<T>(RouteSettings settings, WidgetBuilder builder) => PageRouteBuilder<T>(
      settings: settings,
      pageBuilder: (context, _, __) => builder(context),
    );

Widget app({Color? sendColor, String? placeholder}) => WidgetsApp(
      color: const Color(0xFF000000),
      pageRouteBuilder: _page,
      home: const SizedBox.expand(),
      builder: (context, child) => AffiliateoChat(sendColor: sendColor, placeholder: placeholder, child: child!),
    );

/// A config as the server sends it, on the app channel.
void configFrame({bool enabled = true, bool online = false, Map<String, Object?> bubble = const {}}) =>
    LiveChat.instance.debugAppFrame(jsonEncode({
      'kind': 'live_chat',
      'conversation_id': '*',
      'event': 'config',
      'config': {'enabled': enabled, 'show_bubble': enabled, 'online': online, 'bubble': bubble},
    }));

Finder named(String label) => find.bySemanticsLabel(label);
Finder get bubble => named('Chat');
Finder get chatPage => find.byKey(const ValueKey<String>('chat-page'));
Finder get spinner => find.byType(CupertinoActivityIndicator);
Finder get jiggle => find.byWidgetPredicate((widget) => widget.runtimeType.toString() == '_ChatJiggle');
Finder get wiggle => find.byWidgetPredicate((widget) => widget.runtimeType.toString() == '_ChatWiggle');

double turnOf(WidgetTester tester, Finder of) {
  final m = tester.widgetList<Transform>(find.descendant(of: of, matching: find.byType(Transform))).first.transform;
  return atan2(m.entry(1, 0), m.entry(0, 0)) * 180 / pi;
}

/// The pill's width for these words at 56 points: 70 around them.
double pillWidth(String words) {
  final line = TextPainter(
    text: TextSpan(text: words, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
    textDirection: TextDirection.ltr,
  )..layout();
  return 70 + line.width.ceilToDouble();
}

/// Lets the phone's storage, the server and the chat's own steps answer.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump();
  }
}

/// The bubble was on screen for the 1.5 seconds.
Future<void> seen(WidgetTester tester) async {
  await tester.pump(chatWarmAfter);
  await settle(tester);
}

Future<void> openBubble(WidgetTester tester, [String label = 'Chat']) async {
  await tester.tap(named(label));
  await settle(tester);
  await tester.pump(const Duration(milliseconds: 300));
  expect(Affiliateo.chatState.value.isOpen, isTrue);
}

Future<void> closeChat(WidgetTester tester) async {
  Affiliateo.closeChat();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await settle(tester);
  expect(chatPage, findsNothing);
  expect(Affiliateo.chatState.value.isOpen, isFalse);
}

Future<Object?> remembered(String key) async => (await SharedPreferences.getInstance()).get(key);

/// A phone with a configured SDK, nobody's chat yet unless [thread] is its
/// key, and [stored] in its preferences.
void openTest(
  String description,
  Future<void> Function(WidgetTester tester) body, {
  Map<String, Object> stored = const <String, Object>{},
  String? thread,
}) {
  testWidgets(
    description,
    (tester) => http.runWithClient(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        ...stored,
        if (thread != null) chatTokenSavedKey(appId): '1',
      });
      if (thread != null) secrets[chatSecretName(appId)] = thread;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
          final key = (call.arguments as Map)['key'] as String?;
          switch (call.method) {
            case 'read':
              return secrets[key];
            case 'write':
              secrets[key!] = (call.arguments as Map)['value'] as String;
            case 'delete':
              secrets.remove(key);
          }
          return null;
        },
      );
      final semantics = tester.ensureSemantics();
      final chat = LiveChat.instance;
      chat.debugReset();
      chat.debugNow = () => now;
      chat.debugConfigured(env());
      await tester.pumpWidget(app());
      await body(tester);
      // No timer or socket of this test is left for the next.
      chat.debugReset();
      await settle(tester);
      semantics.dispose();
    }, () => MockClient(_answer)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final chat = LiveChat.instance;

  setUp(() {
    WebViewPlatform.instance = _FakeWebViewPlatform();
    webs.clear();
    secrets.clear();
    requests.clear();
    userId = null;
    visitorId = 'vis-1';
    deviceId = 'device-1';
    optedOut = false;
    now = DateTime(2026, 12, 16, 12);
    configAnswer = <String, Object?>{'enabled': true, 'show_bubble': true};
    configStatus = 200;
    configGate = null;
    seenStatus = 200;
  });

  group('the words on the bubble', () {
    openTest('a pill as tall as the circle, growing to the left of its place', (tester) async {
      chat.debugAnswer(bubble: words);
      await settle(tester);
      final pill = named('Chat with us');
      expect(pill, findsOneWidget);
      final width = pillWidth('Chat with us');
      expect(tester.getSize(pill).height, 56);
      expect(tester.getSize(pill).width, closeTo(width, 0.01));
      expect(tester.getTopRight(pill).dx, closeTo(780, 0.01));
      expect(tester.getBottomRight(pill).dy, closeTo(580, 0.01));
      // Unread messages are said as before.
      chat.debugAnswer(bubble: words, unread: 3);
      await tester.pump();
      expect(named('Chat, 3 unread'), findsOneWidget);
      expect(tester.getSize(named('Chat, 3 unread')).width, closeTo(width, 0.01));
    });

    openTest('in the phone\'s language; the app\'s own win, at any time', (tester) async {
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.platformDispatcher.localesTestValue = const [Locale('es', 'MX')];
      chat.debugAnswer(bubble: words);
      await settle(tester);
      expect(named('Habla con nosotros'), findsOneWidget);
      Affiliateo.setChatBubbleLabel('Need help?');
      await tester.pump();
      expect(named('Need help?'), findsOneWidget);
      Affiliateo.setChatBubbleLabel('');
      await tester.pump();
      expect(tester.getSize(named('Chat')), const Size(56, 56));
      Affiliateo.setChatBubbleLabel(null);
      await tester.pump();
      expect(named('Habla con nosotros'), findsOneWidget);
    });

    openTest('longer than the window: an ellipsis, 20 points clear on each side', (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      final long = 'W' * 24;
      chat.debugAnswer(bubble: ChatBubbleConfig(label: long));
      await settle(tester);
      expect(tester.getSize(named(long)).width, closeTo(280, 0.01));
      expect(tester.getTopLeft(named(long)).dx, closeTo(20, 0.01));
      expect(tester.takeException(), isNull);
    });

    openTest('Arabic, glass, with both badges: it draws', (tester) async {
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      tester.platformDispatcher.localesTestValue = const [Locale('ar')];
      chat.debugAnswer(
        bubble: ChatBubbleConfig(
          label: words.label,
          labels: words.labels,
          style: AffiliateoChatBubbleStyle.glass,
        ),
        online: true,
        unread: 12,
      );
      await settle(tester);
      final dynamic painter =
          tester.widget<CustomPaint>(find.descendant(of: wiggle, matching: find.byType(CustomPaint))).painter;
      expect(painter.words, 'تحدث معنا');
      expect(painter.rtl, isTrue);
      // The green dot shows beside the red number.
      expect(painter.badge, '9+');
      expect(painter.online, isTrue);
      expect(tester.takeException(), isNull);
    });

    openTest('leave for good when the chat is first opened, also after a sign-out', (tester) async {
      chat.debugAnswer(bubble: words);
      await settle(tester);
      expect(await remembered(openedKey), isNull);
      await openBubble(tester, 'Chat with us');
      expect(await remembered(openedKey), isTrue);
      await closeChat(tester);
      expect(tester.getSize(bubble), const Size(56, 56));
      Affiliateo.setChatBubbleLabel('Need help?');
      await tester.pump();
      expect(named('Need help?'), findsNothing);
      await chat.forget();
      await settle(tester);
      expect(bubble, findsOneWidget);
      expect(await remembered(openedKey), isTrue);
    });

    openTest('never on a phone that opened the chat before', (tester) async {
      chat.debugAnswer(bubble: words);
      await settle(tester);
      expect(bubble, findsOneWidget);
      expect(named('Chat with us'), findsNothing);
    }, stored: {chatOpenedKey(appId): true});

    openTest('nor on one that holds a thread\'s key', (tester) async {
      chat.debugAnswer(bubble: words);
      await settle(tester);
      expect(named('Chat with us'), findsNothing);
      expect(await remembered(openedKey), isTrue);
    }, thread: token);
  });

  group('the pill\'s place', () {
    openTest('in the left half it hangs on the circle\'s left edge', (tester) async {
      chat.debugAnswer(bubble: words);
      await settle(tester);
      // The circle's left edge: 800 - 700 - 56.
      expect(tester.getTopLeft(named('Chat with us')).dx, closeTo(44, 0.01));
      expect(tester.getBottomLeft(named('Chat with us')).dy, closeTo(500, 0.01));
    }, stored: {posKey: jsonEncode({'x': 700, 'y': 100})});

    openTest('a drag over the middle changes its side when it is let go, and keeps the circle\'s place', (tester) async {
      chat.debugAnswer(bubble: words);
      await settle(tester);
      final pill = named('Chat with us');
      final gesture = await tester.startGesture(tester.getCenter(pill));
      await gesture.moveBy(const Offset(-60, -40));
      await tester.pump();
      await gesture.moveBy(const Offset(-2000, 0));
      await tester.pump();
      // Inside the window as a whole, 8 points clear.
      expect(tester.getTopLeft(pill).dx, closeTo(8, 0.01));
      final bottom = tester.getBottomLeft(pill).dy;
      await gesture.up();
      await settle(tester);
      expect(tester.getTopLeft(pill).dx, closeTo(8, 0.01));
      final saved = jsonDecode(await remembered(posKey) as String) as Map<String, dynamic>;
      expect(saved['x'], closeTo(800 - 8 - 56, 0.01));
      expect(saved['y'], closeTo(600 - bottom, 0.01));
      // Once it is the circle, it is that same circle.
      await openBubble(tester, 'Chat with us');
      await closeChat(tester);
      expect(tester.getTopLeft(bubble).dx, closeTo(8, 0.01));
      expect(tester.getSize(bubble), const Size(56, 56));
    });

    openTest('it turns less than the circle, in the wiggle and in hide mode, and the X sits on its end', (tester) async {
      chat.debugAnswer(bubble: ChatBubbleConfig(label: words.label, wiggleSeconds: 3));
      await settle(tester);
      final share = 56 / pillWidth('Chat with us');
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      expect(turnOf(tester, wiggle), closeTo(wiggleAngle(75 / 900) * share, 1e-3));
      await tester.pump(const Duration(seconds: 1));

      final corner = tester.getTopLeft(named('Chat with us'));
      final gesture = await tester.startGesture(tester.getCenter(named('Chat with us')));
      await tester.pump(holdToHideDuration);
      await tester.pump();
      // The first frame of the rock is level.
      expect(tester.getTopLeft(named('Hide chat bubble')), offsetMoreOrLessEquals(corner + const Offset(-12, -12), epsilon: 0.5));
      var widest = 0.0;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 13));
        widest = max(widest, turnOf(tester, jiggle).abs());
      }
      expect(widest, closeTo(jiggleDegrees * share, 0.05));
      await gesture.up();
      await tester.pump();
    });
  });

  group('the chat page', () {
    openTest('is loaded ahead, out of sight, once the bubble was on screen for 1.5 seconds', (tester) async {
      configFrame();
      await settle(tester);
      await tester.pump(chatWarmAfter - const Duration(milliseconds: 1));
      await settle(tester);
      expect(webs, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await settle(tester);
      expect(webs, hasLength(1));
      expect(webs.single.told, containsPair('warm', '1'));
      expect(webs.single.told, containsPair('d', 'device-1'));
      // No widget draws it, and it was not told it is on screen.
      expect(chatPage, findsNothing);
      expect(webs.single.hostScripts, isEmpty);
    });

    openTest('not while the app is at the back, or the bubble is hidden', (tester) async {
      configFrame();
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      chat.debugActive(false);
      await tester.pump(const Duration(seconds: 30));
      expect(webs, isEmpty);
      chat.debugActive(true);
      configFrame(enabled: false);
      await tester.pump(const Duration(seconds: 30));
      expect(webs, isEmpty);
    });

    openTest('is the same web view when the chat is opened, closed and opened again', (tester) async {
      configFrame();
      await settle(tester);
      await seen(tester);
      final web = webs.single;
      web.says({'type': 'affiliateo:chat-ready'});
      await settle(tester);
      expect(web.hostScripts, [chatHostScript(false)]);
      await openBubble(tester);
      expect(chatPage, findsOneWidget);
      expect(spinner, findsNothing);
      expect(web.hostScripts.last, chatHostScript(true));
      await closeChat(tester);
      expect(web.hostScripts.last, chatHostScript(false));
      // Nothing of the chat stays in the web view's own storage.
      expect(web.scripts.last, contains('localStorage.clear()'));
      await seen(tester);
      await openBubble(tester);
      expect(web.hostScripts.last, chatHostScript(true));
      expect(webs, [web]);
      expect(web.loads, hasLength(1));
    });

    openTest('opened before it was loaded ahead: a spinner until it is ready, and it is told again then', (tester) async {
      configFrame();
      await settle(tester);
      await openBubble(tester);
      final web = webs.single;
      expect(web.told.containsKey('warm'), isFalse);
      expect(spinner, findsOneWidget);
      web.scripts.clear();
      // Ready before the load is reported done: said without the key.
      web.says({'type': 'affiliateo:chat-ready'});
      await settle(tester);
      expect(spinner, findsNothing);
      expect(web.hostScripts, [chatHostScript(true)]);
      // And the key was given first, so what it says next is heard.
      expect(web.scripts.first, contains('var k='));
    });

    openTest('opened again while it slides away: one place at a time, and the same web view', (tester) async {
      configFrame();
      await settle(tester);
      await openBubble(tester);
      webs.single.says({'type': 'affiliateo:chat-ready'});
      await settle(tester);
      Affiliateo.closeChat();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      unawaited(chat.open(tester.state<NavigatorState>(find.byType(Navigator))));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(chatPage.evaluate().length, lessThanOrEqualTo(1));
      }
      expect(chatPage, findsOneWidget);
      expect(spinner, findsNothing);
      expect(webs, hasLength(1));
    });

    openTest('a key it hands over keeps it: it is that person\'s page still', (tester) async {
      configFrame();
      await settle(tester);
      await openBubble(tester);
      final web = webs.single;
      web.says({'type': 'affiliateo:chat-ready'});
      await settle(tester);
      web.says({'type': 'affiliateo:chat-token', 'token': token});
      await settle(tester);
      expect(secrets.values, [token]);
      await closeChat(tester);
      await openBubble(tester);
      expect(webs, [web]);
      expect(web.gone, isFalse);
      // Closed with a key, the chat went to open its socket: the 15 seconds
      // that gets run out here, not after the test.
      await tester.pump(const Duration(seconds: 15));
      await settle(tester);
    });

    openTest('out of sight it reads nothing and closes nothing; a frame is never heard', (tester) async {
      configFrame();
      chat.debugAnswer(unread: 2);
      await settle(tester);
      await seen(tester);
      final web = webs.single;
      web.says({'type': 'affiliateo:chat-ready'});
      await settle(tester);
      web.says({'type': 'affiliateo:chat-read'});
      web.says({'type': 'affiliateo:chat-message'});
      await settle(tester);
      expect(Affiliateo.chatState.value.unread, 2);
      await openBubble(tester, 'Chat, 2 unread');
      web.frameSays({'type': 'affiliateo:chat-close'});
      web.frameSays({'type': 'affiliateo:chat-token', 'token': token});
      await settle(tester);
      expect(Affiliateo.chatState.value.isOpen, isTrue);
      expect(secrets, isEmpty);
      web.says({'type': 'affiliateo:chat-close'});
      await settle(tester);
      expect(Affiliateo.chatState.value.isOpen, isFalse);
      await tester.pump(const Duration(milliseconds: 300));
    });

    final thrownAway = <String, Future<void> Function(WidgetTester tester)>{
      'a sign-out': (tester) => chat.forget(),
      'a sign-in': (tester) async {
        userId = 'user-1';
        chat.personChanged();
      },
      'a new visitor id': (tester) async {
        visitorId = 'vis-2';
        chat.personChanged();
      },
      'dark mode': (tester) async {
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      },
      'another language': (tester) async {
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        tester.platformDispatcher.localesTestValue = const [Locale('en', 'GB')];
      },
      'a send color': (tester) => tester.pumpWidget(app(sendColor: const Color(0xFFFF0000))),
      'a placeholder': (tester) => tester.pumpWidget(app(placeholder: 'Ask away')),
      'the owner\'s new colors': (tester) async => configFrame(bubble: {'color': '#ff0000'}),
      'a memory warning': (tester) async => chat.didHaveMemoryPressure(),
      'its process dying': (tester) async => webs.first.fails(type: WebResourceErrorType.webContentProcessTerminated),
      'a load that failed': (tester) async => webs.first.fails(),
      'no word from it long after it loaded': (tester) async {
        webs.first.finishes();
        await settle(tester);
        await tester.pump(chatReadyWait);
      },
      '30 minutes': (tester) async {
        // The config is as old: it is read again behind the chat, with no answer here.
        configStatus = 503;
        now = now.add(chatPageMaxAge + const Duration(seconds: 1));
      },
      'another key': (tester) async {
        secrets[chatSecretName(appId)] = otherToken;
        await (await SharedPreferences.getInstance()).setString(chatTokenSavedKey(appId), '1');
      },
    };
    thrownAway.forEach((name, change) {
      openTest('is thrown away after $name', (tester) async {
        configFrame();
        await settle(tester);
        await seen(tester);
        final first = webs.single;
        if (name == 'its process dying') {
          first.says({'type': 'affiliateo:chat-ready'});
          await settle(tester);
        }
        await change(tester);
        await settle(tester);
        await openBubble(tester);
        expect(first.gone, isTrue);
        expect(webs, hasLength(2));
        expect(webs.last.gone, isFalse);
      });
    });

    openTest('a sign-out takes it away at once, and the next person\'s is loaded ahead', (tester) async {
      configFrame();
      await settle(tester);
      await seen(tester);
      expect(webs.single.told, containsPair('t', token));
      await chat.forget();
      await settle(tester);
      expect(webs.single.gone, isTrue);
      expect(webs.single.scripts, contains(contains('localStorage.clear()')));
      await seen(tester);
      expect(webs, hasLength(2));
      expect(webs.last.told, containsPair('fresh', '1'));
    }, thread: token);

    openTest('switched off, it goes and the chat closes', (tester) async {
      configFrame();
      await settle(tester);
      await openBubble(tester);
      configFrame(enabled: false);
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(Affiliateo.chatState.value.isOpen, isFalse);
      expect(chatPage, findsNothing);
      expect(webs.single.gone, isTrue);
    });

    openTest('somebody coming online keeps it', (tester) async {
      configFrame();
      await settle(tester);
      await seen(tester);
      configFrame(online: true);
      await settle(tester);
      await seen(tester);
      await openBubble(tester);
      expect(webs, hasLength(1));
      expect(webs.single.gone, isFalse);
    });

    openTest('is never replaced or thrown away while it is on screen', (tester) async {
      configFrame();
      await settle(tester);
      await openBubble(tester);
      userId = 'user-1';
      chat.personChanged();
      chat.didHaveMemoryPressure();
      now = now.add(const Duration(hours: 1));
      await settle(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(webs, hasLength(1));
      expect(webs.single.gone, isFalse);
    });

    openTest('that did not load out of sight is not asked for again and again', (tester) async {
      configFrame();
      await settle(tester);
      await seen(tester);
      webs.single.fails();
      await settle(tester);
      expect(webs.single.gone, isTrue);
      await tester.pump(const Duration(minutes: 1));
      await settle(tester);
      expect(webs, hasLength(1));
      // The app comes back to the front: one more try.
      chat.debugActive(false);
      await tester.pump();
      chat.debugActive(true);
      await tester.pump();
      await seen(tester);
      expect(webs, hasLength(2));
    });

    openTest('that does not load on screen is tried every 3 seconds behind the spinner, until the chat closes', (tester) async {
      configFrame();
      await settle(tester);
      await openBubble(tester);
      final web = webs.single;
      for (var tries = 1; tries <= 3; tries++) {
        expect(web.loads, hasLength(tries));
        web.fails();
        await settle(tester);
        expect(spinner, findsOneWidget);
        await tester.pump(chatRetryEvery - const Duration(milliseconds: 1));
        expect(web.loads, hasLength(tries));
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(web.loads.last, isNot(contains('warm')));
      web.fails();
      await closeChat(tester);
      expect(web.gone, isTrue);
      final loads = web.loads.length;
      await tester.pump(chatRetryEvery);
      expect(web.loads, hasLength(loads));
    });

    openTest('once it is there, an error of its own changes nothing; its process dying loads it again', (tester) async {
      configFrame();
      await settle(tester);
      await openBubble(tester);
      final web = webs.single;
      // A picture or a frame in it failed: not the page.
      web.fails(mainFrame: false);
      web.says({'type': 'affiliateo:chat-ready'});
      await settle(tester);
      web.fails();
      await settle(tester);
      expect(spinner, findsNothing);
      await tester.pump(const Duration(seconds: 5));
      expect(web.loads, hasLength(1));
      web.says({'type': 'affiliateo:chat-token', 'token': token});
      await settle(tester);
      web.fails(type: WebResourceErrorType.webContentProcessTerminated);
      await settle(tester);
      expect(spinner, findsOneWidget);
      await tester.pump(chatRetryEvery);
      // With the key it handed over: the same conversation.
      expect(web.loads, hasLength(2));
      expect(web.told, containsPair('t', token));
    });

    openTest('is not loaded ahead while the person has opted out, and goes when they do', (tester) async {
      configFrame();
      await settle(tester);
      await seen(tester);
      optedOut = true;
      chat.personChanged();
      await settle(tester);
      expect(webs.single.gone, isTrue);
      await tester.pump(const Duration(minutes: 1));
      await settle(tester);
      expect(webs, hasLength(1));
      // Asked for, the chat still opens, and is told no ids.
      await openBubble(tester);
      expect(webs, hasLength(2));
      expect(webs.last.told.containsKey('d'), isFalse);
    });
  });

  group('opening', () {
    openTest('waits for nothing once a config says "on"; "off" behind it closes the chat', (tester) async {
      configFrame();
      await settle(tester);
      now = now.add(const Duration(seconds: 10));
      configGate = Completer<void>();
      configAnswer = {'enabled': false};
      await openBubble(tester);
      expect(chatPage, findsOneWidget);
      expect(asked('/config'), hasLength(1));
      configGate!.complete();
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(Affiliateo.chatState.value.isOpen, isFalse);
      expect(webs.single.gone, isTrue);
      expect(bubble, findsNothing);
    });

    openTest('stays open when the server is in trouble, which is not "off"', (tester) async {
      configFrame();
      await settle(tester);
      now = now.add(const Duration(seconds: 10));
      configStatus = 503;
      await openBubble(tester);
      await settle(tester);
      expect(asked('/config'), hasLength(1));
      expect(Affiliateo.chatState.value.isOpen, isTrue);
    });

    openTest('with no config at all it still waits for the answer', (tester) async {
      configGate = Completer<void>();
      configAnswer = {'enabled': false};
      unawaited(chat.open(tester.state<NavigatorState>(find.byType(Navigator))));
      await settle(tester);
      expect(asked('/config'), hasLength(1));
      expect(webs, isEmpty);
      configGate!.complete();
      await settle(tester);
      expect(Affiliateo.chatState.value.isOpen, isFalse);
      expect(webs, isEmpty);
    });
  });

  group('who saw the bubble', () {
    openTest('is said once per phone, after 1.5 seconds, and remembered', (tester) async {
      configFrame();
      await settle(tester);
      await tester.pump(chatWarmAfter - const Duration(milliseconds: 1));
      await settle(tester);
      expect(asked('/reach'), isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await settle(tester);
      final request = asked('/reach').single;
      expect(request.method, 'POST');
      expect(request.url.toString(), 'https://affiliateo.com/api/live-chat/reach');
      expect(jsonDecode(request.body), {
        'app': appId,
        'step': 'seen',
        'person': 'device-1',
        'visitor_id': 'vis-1',
        'platform': 'ios',
      });
      expect(await remembered(seenKey), isTrue);
      await openBubble(tester);
      await closeChat(tester);
      await seen(tester);
      expect(asked('/reach'), hasLength(1));
    });

    openTest('not again by the next launch', (tester) async {
      configFrame();
      await settle(tester);
      await seen(tester);
      expect(asked('/reach'), isEmpty);
    }, stored: {chatSeenKey(appId): true});

    openTest('a server that did not take it: the next launch tries again, this one does not', (tester) async {
      seenStatus = 500;
      configFrame();
      await settle(tester);
      await seen(tester);
      chat.debugActive(false);
      chat.debugActive(true);
      await settle(tester);
      await seen(tester);
      expect(asked('/reach'), hasLength(1));
      expect(await remembered(seenKey), isNull);
    });

    openTest('never while opted out', (tester) async {
      optedOut = true;
      configFrame();
      await settle(tester);
      await seen(tester);
      expect(asked('/reach'), isEmpty);
      optedOut = false;
      chat.personChanged();
      await settle(tester);
      await seen(tester);
      expect(asked('/reach'), hasLength(1));
    });
  });
}
