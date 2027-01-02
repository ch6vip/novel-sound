import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/music_security_verification.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fqapp/music_security_verification');
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  const official = 'https://ssl.captcha.qq.com/verify?session=opaque-ticket';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> nativeCalls, browserCalls;
  late int closed;
  bool browserAvailable = true;

  setUp(() {
    nativeCalls = [];
    browserCalls = [];
    closed = 0;
    browserAvailable = true;
    messenger.setMockMethodCallHandler(launcher, (call) async {
      browserCalls.add(call);
      return browserAvailable;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(launcher, null);
  });

  Future<BuildContext> mount(
    WidgetTester tester, {
    String url = official,
    double width = 390,
    double scale = 1,
    TargetPlatform platform = TargetPlatform.android,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const ValueKey('open'),
              onPressed: () async {
                await showMusicSecurityVerification(context, url);
                closed++;
              },
              child: const Text('安全验证'),
            ),
          ),
        ),
      ),
    );
    return tester.element(find.byKey(const ValueKey('open')));
  }

  testWidgets(
    'native page gets only the official URL and appearance, closure has no success payload',
    (tester) async {
      final closing = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        nativeCalls.add(call);
        return closing.future;
      });
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      expect(nativeCalls, hasLength(1));
      expect(nativeCalls.single.method, 'show');
      expect(nativeCalls.single.arguments, {
        'url': official,
        'dark': true,
        'eink': false,
      });
      expect(browserCalls, isEmpty);
      expect(closed, 0);
      closing.complete();
      await tester.pumpAndSettle();
      expect(closed, 1);
      expect(browserCalls, isEmpty);
      expect(nativeCalls, hasLength(1));
    },
  );

  testWidgets(
    'untrusted URLs are rejected before any platform or browser action',
    (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        nativeCalls.add(call);
        return null;
      });
      final context = await mount(tester);
      for (final url in [
        'http://ssl.captcha.qq.com/verify',
        'https://qq.com.evil.test/verify',
        'https://qq.com@evil.test/verify',
        'https://user@qq.com/verify',
        'https://qq.com:444/verify',
        'file:///data/user/secret',
        'javascript:alert(1)',
        'intent://verify/#Intent;scheme=qq;end',
        'https://qq.com\\@evil.test/verify',
        'https://qq.com/ verify',
      ]) {
        await expectLater(
          showMusicSecurityVerification(context, url),
          throwsFormatException,
        );
      }
      expect(nativeCalls, isEmpty);
      expect(browserCalls, isEmpty);
    },
  );

  testWidgets('native cancel finishes without fallback or browser launch', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'CANCELLED');
    });
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(
      find.byKey(const ValueKey('music-security-system-browser')),
      findsNothing,
    );
    expect(browserCalls, isEmpty);
  });

  testWidgets(
    'missing native support requires an explicit browser action and keeps the retry instructions',
    (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        nativeCalls.add(call);
        throw MissingPluginException();
      });
      await mount(tester, width: 280, scale: 2);
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      expect(nativeCalls.single.method, 'show');
      expect(browserCalls, isEmpty);
      expect(find.textContaining('主动重新获取验证码'), findsOneWidget);
      expect(find.textContaining('opaque-ticket'), findsNothing);
      expect(tester.takeException(), isNull);
      final open = find.byKey(const ValueKey('music-security-system-browser'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(browserCalls, hasLength(1));
      final args = browserCalls.single.arguments as Map;
      expect(args['url'], official);
      expect(args['useWebView'], isFalse);
      expect(closed, 0);
      final close = find.byKey(const ValueKey('music-security-close'));
      await tester.ensureVisible(close);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(closed, 1);
      expect(browserCalls, hasLength(1));
    },
  );

  testWidgets(
    'unavailable browser reports a recoverable error with cancel still reachable',
    (tester) async {
      browserAvailable = false;
      await mount(tester, platform: TargetPlatform.linux);
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('music-security-system-browser')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('系统浏览器无法打开'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('music-security-close')));
      await tester.pumpAndSettle();
      expect(closed, 1);
      expect(browserCalls, hasLength(1));
      expect(nativeCalls, isEmpty);
    },
  );
}
