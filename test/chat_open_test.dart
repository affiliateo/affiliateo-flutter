import 'dart:convert';

import 'package:affiliateo/src/chat.dart' show BubbleBadges;
import 'package:affiliateo/src/chat_rules.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

// The rules of 4.20.0, the same numbers and words as the Swift, Kotlin, React
// Native and web SDKs: the words on the bubble and the pill's place, the gaps
// around the red number and the green dot, the page loaded ahead and when a
// kept one may be shown, and the call that counts who saw the bubble. What
// they do on screen is in chat_open_widget_test.dart.

void main() {
  group('the words on the bubble', () {
    final bubble = readBubbleConfig({
      'label': ' Chat  with us ',
      'labels': {'es': 'Habla con nosotros', 'DE': 'Schreib uns', 'fr': '  ', 'it': 7},
    });
    String said(ChatBubbleConfig bubble, String language, {bool opened = false}) =>
        bubbleLabel(bubble, language, opened: opened);

    test('the owner\'s words are read, and none from an older server', () {
      expect(bubble.label, 'Chat with us');
      expect(bubble.labels, {'es': 'Habla con nosotros', 'de': 'Schreib uns'});
      for (final raw in <Object?>[
        null,
        <String, Object?>{},
        {'label': null},
        {'label': '  ', 'labels': null},
        {'label': 5, 'labels': 'es'},
      ]) {
        final read = readBubbleConfig(raw);
        expect(read.label, isNull, reason: '$raw');
        expect(read.labels, isEmpty, reason: '$raw');
        expect(said(read, 'en'), '', reason: '$raw');
      }
    });

    test('in the phone\'s language by its first two letters, else the main words', () {
      expect(said(bubble, 'es-MX'), 'Habla con nosotros');
      expect(said(bubble, 'DE'), 'Schreib uns');
      expect(said(bubble, 'fr-FR'), 'Chat with us');
      expect(said(bubble, 'sv'), 'Chat with us');
    });

    test('the app\'s own win: some, none, or the dashboard\'s', () {
      expect(said(applyChatLook(bubble, const ChatLook(label: 'Need help?')), 'es'), 'Need help?');
      expect(said(applyChatLook(bubble, const ChatLook(label: '')), 'es'), '');
      expect(said(applyChatLook(bubble, const ChatLook(label: '   ')), 'es'), '');
      expect(said(applyChatLook(bubble, const ChatLook()), 'es'), 'Habla con nosotros');
      // Also with nothing in the dashboard.
      expect(said(applyChatLook(const ChatBubbleConfig(), const ChatLook(label: 'Hi')), 'en'), 'Hi');
      expect(const ChatLook(label: 'Hi') == const ChatLook(label: 'Hi'), isTrue);
      expect(const ChatLook(label: 'Hi') == const ChatLook(), isFalse);
    });

    test('cut at 24 characters, never through an emoji', () {
      expect(bubbleLabelMax, 24);
      expect(bubbleLabelText('a' * 24), 'a' * 24);
      expect(bubbleLabelText('a' * 30), 'a' * 24);
      expect(bubbleLabelText('\u{1F600}' * 30), '\u{1F600}' * 24);
      expect(bubbleLabelText('${'a' * 23} bc'), 'a' * 23);
    });

    test('none once the chat was opened on this phone', () {
      expect(said(bubble, 'es', opened: true), '');
      expect(said(applyChatLook(bubble, const ChatLook(label: 'Need help?')), 'es', opened: true), '');
      expect(chatOpenedKey('app_1'), 'affiliateo_chat_opened_app_1');
    });

    test('only Arabic has the icon on the right', () {
      expect(labelReadsRight('ar-EG'), isTrue);
      expect(labelReadsRight('en'), isFalse);
      expect(labelReadsRight('fr'), isFalse);
    });
  });

  group('the pill', () {
    double right(double x, {double width = 160}) => bubbleRight(x, size: 56, width: width, screenWidth: 390);
    double circle(double at, {double width = 160}) => circleRight(at, size: 56, width: width, screenWidth: 390);

    test('is measured from the circle', () {
      const m = PillMetrics(56);
      expect(m.icon, closeTo(25.76, 1e-9));
      expect(m.before, closeTo(16.24, 1e-9));
      expect(m.gap, closeTo(7.84, 1e-9));
      expect(m.after, closeTo(20.16, 1e-9));
      expect(m.font, 16);
      expect(m.around, closeTo(70, 1e-9));
      expect(pillMaxWidth(390), 350);
      expect(pillMaxWidth(30), 0);
    });

    test('hangs on the circle: from its right edge in the right half, from its left edge in the left half', () {
      expect(pillGrowsLeft(20, 56, 390), isTrue);
      expect(right(20), 20);
      expect(pillGrowsLeft(314, 56, 390), isFalse);
      // The circle's left edge is 20 from the left, and so is the pill's.
      expect(390 - right(314) - 160, 20);
      // The middle of the window is the right half still.
      expect(pillGrowsLeft(167, 56, 390), isTrue);
      expect(pillGrowsLeft(168, 56, 390), isFalse);
      // A circle is where it is, on either side.
      for (final x in [20.0, 167.0, 168.0, 314.0]) {
        expect(right(x, width: 56), x);
        expect(circle(x, width: 56), x);
      }
    });

    test('let go, its side is picked again by its middle, and it stays where the finger left it', () {
      expect(circle(20), 20);
      expect(circle(115), 115);
      expect(circle(116), 220);
      for (final at in [8.0, 60.0, 115.0, 116.0, 180.0, 222.0]) {
        expect(right(circle(at)), at);
      }
    });

    test('stays inside the window as a whole', () {
      expect(clampBubble(-50, length: 160, screen: 390), 8);
      expect(clampBubble(999, length: 160, screen: 390), 390 - 160 - 8);
      expect(clampBubble(100, length: 160, screen: 390), 100);
      expect(clampBubble(-50, length: 56, screen: 844, near: 34, far: 47), 42);
      expect(clampBubble(9999, length: 56, screen: 844, near: 34, far: 47), 844 - 56 - 47 - 8);
      // A window with no room for it: the near edge.
      expect(clampBubble(50, length: 160, screen: 100), 8);
    });

    test('turns less the wider it is', () {
      expect(turnShare(56, 56), 1);
      expect(turnShare(56, 112), 0.5);
      expect(turnShare(56, 168), closeTo(1 / 3, 1e-12));
    });
  });

  group('the gaps around the red number and the green dot', () {
    Path circle(double size) => Path()..addOval(Rect.fromLTWH(0, 0, size, size));

    test('the badges are smaller by the old ring on each side, in the middle of the same places', () {
      for (final size in [40.0, 48.0, 56.0, 64.0, 80.0]) {
        final m = BadgeMetrics(size);
        final b = BubbleBadges(Size.square(size), number: 6, online: true);
        expect(b.dotGap, Rect.fromLTWH(-m.dotOffset, -m.dotOffset, m.dot, m.dot));
        expect(b.dot, b.dotGap!.deflate(m.border));
        expect(b.numberGap!.height, m.pillHeight);
        expect(b.numberGap!.top, -m.pillOffset);
        expect(b.numberGap!.right, closeTo(size + m.pillOffset, 1e-6));
        expect(b.numberPill!.height, closeTo(m.pillHeight - 2 * m.border, 1e-6));
        expect(b.numberPill!.center.dx, closeTo(b.numberGap!.center.dx, 1e-6));
      }
    });

    test('the bubble is cut out there, so the app behind shows through', () {
      final b = BubbleBadges(const Size.square(56), number: 8, online: true);
      final cut = b.cut(circle(56));
      expect(cut.contains(const Offset(28, 28)), isTrue);
      // Between the gap's edge and the red pill, and the green dot: no bubble and no badge.
      const besideNumber = Offset(38.7, 6);
      const besideDot = Offset(13, 6);
      for (final at in [besideNumber, besideDot]) {
        expect(circle(56).contains(at), isTrue, reason: '$at');
        expect(cut.contains(at), isFalse, reason: '$at');
      }
      expect(b.numberGap!.contains(besideNumber), isTrue);
      expect(b.numberPill!.contains(besideNumber), isFalse);
      expect((besideDot - b.dot!.center).distance, greaterThan(b.dot!.width / 2));
    });

    test('no badge, no gap', () {
      final b = BubbleBadges(const Size.square(56), number: null, online: false);
      expect([b.numberGap, b.numberPill, b.dotGap, b.dot], everyElement(isNull));
      expect(b.cut(circle(56)).contains(const Offset(38.7, 6)), isTrue);
      final dotOnly = BubbleBadges(const Size.square(56), number: null, online: true).cut(circle(56));
      expect(dotOnly.contains(const Offset(13, 6)), isFalse);
      expect(dotOnly.contains(const Offset(38.7, 6)), isTrue);
    });

    test('on a pill they sit at its own corners', () {
      final b = BubbleBadges(const Size(262, 56), number: 8, online: true);
      expect(b.dotGap!.topLeft, const Offset(-2, -2));
      expect(b.numberGap!.right, 266);
      expect(b.numberGap!.top, -4);
    });
  });

  group('the page loaded ahead', () {
    String key({
      String apiBase = 'https://affiliateo.com',
      String appId = 'app_1',
      bool optedOut = false,
      String? userId,
      String? visitorId = 'vis-1',
      String? deviceId = 'dev-1',
      int signOuts = 0,
      bool dark = false,
      String language = 'en-US',
      String? sendColor,
      String? placeholder,
      String config = 'c',
    }) =>
        chatPageKey(
          apiBase: apiBase,
          appId: appId,
          optedOut: optedOut,
          userId: userId,
          visitorId: visitorId,
          deviceId: deviceId,
          signOuts: signOuts,
          dark: dark,
          language: language,
          sendColor: sendColor,
          placeholder: placeholder,
          config: config,
        );

    final madeAt = DateTime(2026, 12, 16, 12);
    bool fits({String? facts, String? token = 'lct_a', bool failed = false, Duration age = Duration.zero}) => chatPageFits(
          madeWith: key(),
          madeToken: 'lct_a',
          madeAt: madeAt,
          failed: failed,
          facts: facts ?? key(),
          token: token,
          now: madeAt.add(age),
        );

    test('waits 1.5 seconds, is tried again every 3, and lasts 30 minutes', () {
      expect(chatWarmAfter, const Duration(milliseconds: 1500));
      expect(chatRetryEvery, const Duration(seconds: 3));
      expect(chatPageMaxAge, const Duration(minutes: 30));
    });

    test('is told in exactly the shared words', () {
      expect(chatHostScript(true),
          "window.__affiliateoChatOpen=true;window.dispatchEvent(new Event('affiliateo-chat-host'))");
      expect(chatHostScript(false),
          "window.__affiliateoChatOpen=false;window.dispatchEvent(new Event('affiliateo-chat-host'))");
    });

    test('carries warm=1 in the fragment only when it is loaded ahead', () {
      String url({required bool warm}) => chatPageUrl(
            apiBase: 'https://affiliateo.com',
            appId: 'app_1',
            android: false,
            language: 'en',
            optedOut: false,
            deviceId: 'dev-1',
            warm: warm,
          );
      expect(url(warm: true).split('#').first, isNot(contains('warm')));
      expect(url(warm: true), '${url(warm: false)}&warm=1');
      expect(url(warm: false), isNot(contains('warm')));
    });

    test('says when it is ready', () {
      expect(parseHostMessage('{"type":"affiliateo:chat-ready"}'), isA<ChatReadyMessage>());
    });

    test('is shown while nothing it was made with changed, and it is young enough', () {
      expect(fits(), isTrue);
      expect(fits(failed: true), isFalse);
      expect(fits(token: 'lct_b'), isFalse);
      expect(fits(token: null), isFalse);
      expect(fits(age: chatPageMaxAge), isTrue);
      expect(fits(age: chatPageMaxAge + const Duration(seconds: 1)), isFalse);
    });

    test('is not shown for any fact that changed', () {
      final changed = {
        'api url': key(apiBase: 'https://staging.affiliateo.com'),
        'app': key(appId: 'app_2'),
        'opted out': key(optedOut: true),
        'user': key(userId: 'user-1'),
        'visitor': key(visitorId: 'vis-2'),
        'device': key(deviceId: 'dev-2'),
        'sign-out': key(signOuts: 1),
        'theme': key(dark: true),
        'language': key(language: 'es-MX'),
        'send color': key(sendColor: '#ff0000'),
        'placeholder': key(placeholder: 'Ask away'),
        'config': key(config: 'd'),
      };
      changed.forEach((name, facts) => expect(fits(facts: facts), isFalse, reason: name));
      expect(changed.values.toSet(), hasLength(changed.length));
      // Opted out, the page is told no ids, so they do not count either.
      expect(key(optedOut: true, userId: 'user-1'), key(optedOut: true, deviceId: 'dev-2'));
    });

    test('does not care who is online, whether the bubble shows, or the order of the config\'s fields', () {
      final a = chatConfigPrint({
        'enabled': true,
        'online': true,
        'show_bubble': true,
        'greeting': 'Hi',
        'bubble': {'color': '#1754d8', 'label': 'Chat', 'page_rules': ['a', 'b']},
      });
      final b = chatConfigPrint({
        'bubble': {'page_rules': ['a', 'b'], 'label': 'Chat', 'color': '#1754d8'},
        'greeting': 'Hi',
        'show_bubble': false,
        'enabled': true,
        'online': false,
      });
      expect(a, b);
      final other = chatConfigPrint({
        'enabled': true,
        'greeting': 'Hi',
        'bubble': {'color': '#1754d8', 'label': 'Talk', 'page_rules': ['a', 'b']},
      });
      expect(other, isNot(a));
      expect(chatConfigPrint(null), '');
      expect(readChatConfig({'enabled': true, 'greeting': 'Hi'}).print, chatConfigPrint({'enabled': true, 'greeting': 'Hi'}));
    });

    test('a server in trouble has not said the chat is off', () {
      for (final status in [500, 503, 429, 408]) {
        expect(configAnswerUnknown(status), isTrue, reason: '$status');
      }
      for (final status in [200, 400, 403, 404]) {
        expect(configAnswerUnknown(status), isFalse, reason: '$status');
      }
    });
  });

  test('who saw the bubble is said with the device id', () {
    expect(chatSeenKey('app_1'), 'affiliateo_chat_seen_app_1');
    final body = chatSeenBody(appId: 'app_1', person: 'dev-1', visitorId: null, android: true);
    expect(jsonDecode(jsonEncode(body)), {
      'app': 'app_1',
      'step': 'seen',
      'person': 'dev-1',
      'visitor_id': null,
      'platform': 'android',
    });
    expect(chatSeenBody(appId: 'app_1', person: 'dev-1', visitorId: 'vis-1', android: false),
        containsPair('platform', 'ios'));
  });
}
