import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/ai_reading/ai_client.dart';
import 'package:fqapp/services/reader_ai_features.dart';
import 'package:fqapp/widgets/reader/reader_translation_sheet.dart';

class _SystemText implements ProcessTextService {
  List<ProcessTextAction> actions = const [
    ProcessTextAction('dictionary', '示例词典'),
  ];
  int queries = 0;
  final calls = <(String, String, bool)>[];
  Object? failure;

  @override
  Future<List<ProcessTextAction>> queryTextActions() async {
    queries++;
    if (failure != null) throw failure!;
    return actions;
  }

  @override
  Future<String?> processTextAction(
    String id,
    String text,
    bool readOnly,
  ) async {
    calls.add((id, text, readOnly));
    return '系统工具返回的文本不会替换正文';
  }
}

Finder _key(String suffix) =>
    find.byKey(ValueKey('reader-translation-$suffix'));

Future<void> _tap(WidgetTester tester, String suffix) async {
  await tester.ensureVisible(_key(suffix));
  await tester.pumpAndSettle();
  await tester.tap(_key(suffix));
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester, {
  required ReaderTranslationCallback translate,
  String selectedText = '民为贵，社稷次之，君为轻。',
  String? aiProvider = '测试模型服务',
  ProcessTextService? system,
  ValueChanged<String?>? onResult,
  Brightness brightness = Brightness.light,
  double scale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showReaderTranslationSheet(
                context,
                selectedText: selectedText,
                translate: translate,
                aiProvider: aiProvider,
                processTextService: system,
              );
              onResult?.call(result);
            },
            child: const Text('打开翻译'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开翻译'));
  await tester.pumpAndSettle();
}

void main() {
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets('打开翻译不会请求 AI 或查询系统工具', (tester) async {
    int requests = 0;
    final system = _SystemText();
    await _open(
      tester,
      system: system,
      translate: (_, _, _) async {
        requests++;
        return '译文';
      },
    );
    expect(requests, 0);
    expect(system.queries, 0);
    expect(system.calls, isEmpty);
    expect(find.text('民为贵，社稷次之，君为轻。'), findsOneWidget);
    expect(find.textContaining('仅将选中的文字发送给测试模型服务'), findsOneWidget);
  }, variant: android);

  testWidgets('选择白话翻译并明确保存后才返回译文', (tester) async {
    ReaderTranslationMode? requested;
    String? saved;
    bool closed = false;
    await _open(
      tester,
      translate: (mode, _, _) async {
        requested = mode;
        return '百姓最为重要。';
      },
      onResult: (result) {
        saved = result;
        closed = true;
      },
    );
    await _tap(tester, 'mode-plainChinese');
    expect(requested, isNull);
    await _tap(tester, 'ai');
    expect(requested, ReaderTranslationMode.plainChinese);
    expect(find.text('百姓最为重要。'), findsOneWidget);
    expect(closed, isFalse);
    await _tap(tester, 'save');
    expect(saved, '百姓最为重要。');
    expect(closed, isTrue);
  }, variant: android);

  testWidgets('复制只写入译文，不关闭面板', (tester) async {
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _open(tester, translate: (_, _, _) async => '复制测试译文');
    await _tap(tester, 'ai');
    await _tap(tester, 'copy');
    expect(copied, '复制测试译文');
    expect(_key('close'), findsOneWidget);
    expect(find.text('译文已复制'), findsOneWidget);
  }, variant: android);

  testWidgets('切换模式取消在途请求并忽略晚到结果', (tester) async {
    final first = Completer<String>();
    ReaderAiRequestCancellation? cancelled;
    int requests = 0;
    await _open(
      tester,
      translate: (mode, cancellation, _) {
        requests++;
        if (requests == 1) {
          cancelled = cancellation;
          return first.future;
        }
        expect(mode, ReaderTranslationMode.english);
        return Future.value('People matter most.');
      },
    );
    await _tap(tester, 'ai');
    await _tap(tester, 'mode-english');
    expect(cancelled!.isCancelled, isTrue);
    await _tap(tester, 'ai');
    first.complete('旧模式的晚到译文');
    await tester.pumpAndSettle();
    expect(find.text('People matter most.'), findsOneWidget);
    expect(find.text('旧模式的晚到译文'), findsNothing);
  }, variant: android);

  testWidgets('取消与关闭都会取消请求且不会保存', (tester) async {
    final completions = <Completer<String>>[];
    final cancellations = <ReaderAiRequestCancellation>[];
    bool closed = false;
    String? returned = '尚未返回';
    await _open(
      tester,
      translate: (_, cancellation, _) {
        cancellations.add(cancellation);
        final completion = Completer<String>();
        completions.add(completion);
        return completion.future;
      },
      onResult: (value) {
        closed = true;
        returned = value;
      },
    );
    await _tap(tester, 'ai');
    await _tap(tester, 'cancel');
    expect(cancellations.first.isCancelled, isTrue);
    completions.first.complete('取消后结果');
    await tester.pumpAndSettle();
    expect(find.text('取消后结果'), findsNothing);
    await _tap(tester, 'ai');
    await _tap(tester, 'close');
    expect(cancellations.last.isCancelled, isTrue);
    completions.last.complete('关闭后结果');
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(returned, isNull);
    expect(tester.takeException(), isNull);
  }, variant: android);

  testWidgets('超预算取消不发请求，确认仅放行一次', (tester) async {
    final confirmations = <bool>[];
    await _open(
      tester,
      translate: (_, _, confirmed) async {
        confirmations.add(confirmed);
        if (!confirmed) {
          throw const AiNetworkException('BUDGET_CONFIRM', '今日请求次数已达上限');
        }
        return '已确认的译文';
      },
    );
    await _tap(tester, 'ai');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(confirmations, [false]);
    expect(_key('result'), findsNothing);
    await _tap(tester, 'ai');
    await tester.tap(find.text('仍然请求'));
    await tester.pumpAndSettle();
    expect(confirmations, [false, false, true]);
    expect(_key('result'), findsOneWidget);
    await _tap(tester, 'ai');
    expect(find.text('本次请求将超出预算'), findsOneWidget);
    expect(confirmations.last, isFalse);
  }, variant: android);

  testWidgets('关闭翻译后不弹出迟到的预算确认', (tester) async {
    final response = Completer<String>();
    await _open(tester, translate: (_, _, _) => response.future);
    await _tap(tester, 'ai');
    await tester.tap(_key('close'));
    response.completeError(const AiNetworkException('BUDGET_CONFIRM', '已超限'));
    await tester.pumpAndSettle();
    expect(find.text('本次请求将超出预算'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: android);

  testWidgets('AI 已知错误仅显示提示，允许重试', (tester) async {
    int requests = 0;
    await _open(
      tester,
      translate: (_, _, _) async {
        requests++;
        if (requests == 1) {
          throw const AiNetworkException(
            'NO_CONSENT',
            '请先在 AI 设置中完成授权',
            rawContent: '不应展示的提供商原始响应',
          );
        }
        return '重试成功';
      },
    );
    await _tap(tester, 'ai');
    expect(find.text('请先在 AI 设置中完成授权'), findsOneWidget);
    expect(find.textContaining('不应展示'), findsNothing);
    await _tap(tester, 'ai');
    expect(find.text('重试成功'), findsOneWidget);
  }, variant: android);

  testWidgets('未知异常不输出原始内容，空响应也允许重试', (tester) async {
    int requests = 0;
    await _open(
      tester,
      translate: (_, _, _) async {
        requests++;
        if (requests == 1) throw StateError('SECRET TEXT');
        if (requests == 2) return '  ';
        return '最后成功';
      },
    );
    await _tap(tester, 'ai');
    expect(find.textContaining('SECRET TEXT'), findsNothing);
    expect(find.text('翻译失败，请检查 AI 设置或稍后重试'), findsOneWidget);
    await _tap(tester, 'ai');
    expect(find.text('没有收到翻译结果，请重试'), findsOneWidget);
    await _tap(tester, 'ai');
    expect(find.text('最后成功'), findsOneWidget);
  }, variant: android);

  testWidgets('系统工具经用户选择才发送选中文字，强制只读', (tester) async {
    final system = _SystemText();
    await _open(tester, translate: (_, _, _) async => '', system: system);
    await _tap(tester, 'system');
    expect(system.queries, 1);
    expect(system.calls, isEmpty);
    expect(find.text('选择系统文本工具'), findsOneWidget);
    await _tap(tester, 'system-dictionary');
    expect(system.calls, [('dictionary', '民为贵，社稷次之，君为轻。', true)]);
    expect(find.text('系统工具返回的文本不会替换正文'), findsNothing);
    expect(_key('result'), findsNothing);
  }, variant: android);

  testWidgets('取消系统工具选择不会发送文字', (tester) async {
    final system = _SystemText();
    await _open(tester, translate: (_, _, _) async => '', system: system);
    await _tap(tester, 'system');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(system.calls, isEmpty);
  }, variant: android);

  testWidgets('无 AI 配置时显示指引，系统工具仍可独立使用', (tester) async {
    final system = _SystemText()..actions = [];
    await _open(
      tester,
      aiProvider: null,
      translate: (_, _, _) async => fail('不应请求 AI'),
      system: system,
    );
    expect(find.textContaining('请在 AI 设置中配置提供商与模型'), findsOneWidget);
    expect(tester.widget<FilledButton>(_key('ai')).onPressed, isNull);
    await _tap(tester, 'system');
    expect(find.textContaining('未找到可用的系统文本工具'), findsOneWidget);
    expect(system.calls, isEmpty);
  }, variant: android);

  testWidgets('系统工具异常不显示异常详情', (tester) async {
    final system = _SystemText()..failure = StateError('PRIVATE DETAIL');
    await _open(tester, translate: (_, _, _) async => '', system: system);
    await _tap(tester, 'system');
    expect(find.textContaining('PRIVATE DETAIL'), findsNothing);
    expect(find.textContaining('无法打开系统文本工具'), findsOneWidget);
  }, variant: android);

  testWidgets('Windows 不显示 Android 系统翻译入口', (tester) async {
    final system = _SystemText();
    await _open(tester, translate: (_, _, _) async => '', system: system);
    expect(_key('system'), findsNothing);
    expect(system.queries, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  for (final brightness in Brightness.values) {
    testWidgets('窄屏大字号可滚动并保存译文 $brightness', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      String? result;
      await _open(
        tester,
        brightness: brightness,
        scale: 1.8,
        selectedText: List.filled(15, '这是用于测试长段落的原文。').join(),
        translate: (_, _, _) async => List.filled(12, '译文段落。').join(),
        onResult: (value) => result = value,
      );
      await _tap(tester, 'mode-japanese');
      await _tap(tester, 'ai');
      await _tap(tester, 'save');
      expect(result, List.filled(12, '译文段落。').join());
      expect(tester.takeException(), isNull);
    }, variant: android);
  }
}
