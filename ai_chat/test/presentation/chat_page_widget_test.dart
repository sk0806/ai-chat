import 'dart:async';

import 'package:ai_chat/app.dart';
import 'package:ai_chat/core/config/ai_provider_config.dart';
import 'package:ai_chat/core/error/chat_error_type.dart';
import 'package:ai_chat/core/error/chat_exception.dart';
import 'package:ai_chat/core/storage/secure_config_storage.dart';
import 'package:ai_chat/domain/models/ai_stream_delta.dart';
import 'package:ai_chat/domain/models/chat_message.dart';
import 'package:ai_chat/domain/repositories/chat_repository.dart';
import 'package:ai_chat/presentation/viewmodels/chat_providers.dart';
import 'package:ai_chat/presentation/viewmodels/chat_state.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _InMemorySecureConfigStorage extends SecureConfigStorage {
  AiProviderSettings _settings = AiProviderSettings.fromEnvironment();

  @override
  Future<AiProviderSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(AiProviderSettings settings) async {
    _settings = settings;
  }

  @override
  Future<AiProviderConfig> loadConfig() async => _settings.activeConfig;

  @override
  Future<void> clearConfig() async {
    _settings = AiProviderSettings.fromEnvironment();
  }
}

class _ControllableChatRepository implements ChatRepository {
  _ControllableChatRepository({List<ChatMessage>? initial}) {
    if (initial != null) {
      for (final msg in initial) {
        _store[msg.id] = msg;
      }
    }
  }

  final Map<String, ChatMessage> _store = <String, ChatMessage>{};
  final List<StreamController<AiStreamDelta>> activeControllers =
      <StreamController<AiStreamDelta>>[];

  @override
  Future<List<ChatMessage>> loadMessagesWithRecovery() async {
    final list = _store.values.toList()
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    return list;
  }

  @override
  Future<void> saveMessages(List<ChatMessage> messages) async {
    for (final msg in messages) {
      _store[msg.id] = msg;
    }
  }

  @override
  Future<void> updateMessage(ChatMessage message) async {
    _store[message.id] = message;
  }

  @override
  Future<void> deleteMessage(String id) async {
    _store.remove(id);
  }

  @override
  Future<int> nextSequence() async => _store.length + 1;

  @override
  Future<void> clearAllMessages() async => _store.clear();

  @override
  Stream<AiStreamDelta> streamChat({
    required List<ChatMessage> contextMessages,
    required AiProviderConfig config,
    required CancelToken cancelToken,
  }) {
    final controller = StreamController<AiStreamDelta>();
    activeControllers.add(controller);
    return controller.stream;
  }
}

Widget _buildTestApp(
  _ControllableChatRepository repo, {
  _InMemorySecureConfigStorage? storage,
}) {
  var idCounter = 0;
  return ProviderScope(
    overrides: [
      chatRepositoryProvider.overrideWithValue(repo),
      secureConfigStorageProvider.overrideWithValue(
        storage ?? _InMemorySecureConfigStorage(),
      ),
      chatTimingConfigProvider.overrideWithValue(
        const ChatTimingConfig(
          uiFlushInterval: Duration.zero,
          persistThrottleInterval: Duration(milliseconds: 500),
        ),
      ),
      messageIdGeneratorProvider.overrideWithValue(() => 'w-msg-${++idCounter}'),
    ],
    child: const AiChatApp(),
  );
}

void main() {
  group('ChatPage UI 与交互验收', () {
    testWidgets('空输入禁用发送；点击发送后立即收起键盘、展示 pending 与停止按钮，停止后保留已生成内容', (
      tester,
    ) async {
      final repo = _ControllableChatRepository();
      await tester.pumpWidget(_buildTestApp(repo));
      await tester.pumpAndSettle();

      // 空输入态：发送按钮存在但禁用
      final sendFinder = find.byKey(const ValueKey<String>('chat_send_button'));
      final inputFinder = find.byKey(const ValueKey<String>('chat_input_field'));
      expect(sendFinder, findsOneWidget);
      expect(tester.widget<FilledButton>(sendFinder).onPressed, isNull);

      // 聚焦并输入文本
      await tester.tap(inputFinder);
      await tester.pump();
      await tester.enterText(inputFinder, '介绍一下 Flutter');
      await tester.pump();
      expect(tester.widget<FilledButton>(sendFinder).onPressed, isNotNull);
      expect(FocusManager.instance.primaryFocus?.hasFocus, isTrue);

      // 点击发送：键盘立即失焦收起，进入 pending 状态，按钮切换为「停止」
      await tester.tap(sendFinder);
      await tester.pump();
      await tester.pump();

      expect(
        FocusManager.instance.primaryFocus?.context?.widget,
        isNot(isA<EditableText>()),
      );
      expect(find.text('介绍一下 Flutter'), findsOneWidget);
      expect(find.text('正在思考...'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('chat_stop_button')),
        findsOneWidget,
      );

      // 推送流式内容并点击停止
      final controller = repo.activeControllers.single;
      controller.add(const AiStreamDelta(textDelta: 'Flutter 是跨平台 UI 框架'));
      await tester.pump();

      expect(find.text('Flutter 是跨平台 UI 框架'), findsOneWidget);
      expect(find.text('生成中...'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('chat_stop_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Flutter 是跨平台 UI 框架'), findsOneWidget);
      expect(find.text('已停止生成'), findsOneWidget);
      expect(sendFinder, findsOneWidget);

      unawaited(controller.close());
    });

    testWidgets('失败气泡展示明确错误原因与重试按钮，点击重试原地恢复', (tester) async {
      final repo = _ControllableChatRepository();
      await tester.pumpWidget(_buildTestApp(repo));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey<String>('chat_input_field')),
        'error_500',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('chat_send_button')));
      await tester.pump();
      await tester.pump();

      final c1 = repo.activeControllers[0];
      c1.addError(
        const ChatException(
          type: ChatErrorType.httpStatus,
          httpStatusCode: 500,
          message: '模拟服务端内部错误',
        ),
      );
      await c1.close();
      await tester.pumpAndSettle();

      expect(find.text('服务异常（HTTP 500）'), findsOneWidget);
      expect(find.text('模拟服务端内部错误'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      // 点击重试按钮，原地进入 pending 并完成新响应
      await tester.tap(find.text('重试'));
      await tester.pump();
      await tester.pump();

      expect(find.text('正在思考...'), findsOneWidget);

      final c2 = repo.activeControllers[1];
      c2.add(const AiStreamDelta(textDelta: '重试成功！'));
      c2.add(const AiStreamDelta.done(finishReason: 'stop'));
      await c2.close();
      await tester.pumpAndSettle();

      expect(find.text('重试成功！'), findsOneWidget);
      expect(find.text('服务异常（HTTP 500）'), findsNothing);
    });

    testWidgets('重启加载多条变高 Markdown 历史后默认滑到最底部，上滑出现回底按钮并可恢复吸附', (
      tester,
    ) async {
      final initialMessages = <ChatMessage>[];
      for (var i = 1; i <= 24; i += 1) {
        initialMessages.add(
          ChatMessage.user(
            id: 'u-$i',
            content: '历史问题 #$i：用于验证冷启动长列表精准滚到最底部。',
            sequence: i * 2 - 1,
          ),
        );
        initialMessages.add(
          ChatMessage.assistantPending(id: 'a-$i', sequence: i * 2)
              .appendDelta(
                '### 回复 #$i\n\n'
                '- 第一条验证说明，测试变高 Markdown 气泡懒加载布局。\n'
                '- 第二条验证说明，确保多帧校准到达最底端。\n\n'
                '```dart\nfinal item = $i;\n```',
              )
              .markCompleted(),
        );
      }

      final repo = _ControllableChatRepository(initial: initialMessages);
      await tester.pumpWidget(_buildTestApp(repo));
      await tester.pumpAndSettle();

      final listFinder = find.byKey(const ValueKey<String>('chat_message_list'));
      final scrollToBottomFinder = find.byKey(
        const ValueKey<String>('scroll_to_bottom_button'),
      );

      // 冷启动恢复后，最后一条消息必须在底部可见且不显示回到底部按钮
      expect(find.text('回复 #24'), findsOneWidget);
      expect(scrollToBottomFinder, findsNothing);

      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: listFinder, matching: find.byType(Scrollable)).first,
      );
      expect(
        scrollable.position.maxScrollExtent - scrollable.position.pixels,
        lessThanOrEqualTo(1.0),
      );

      // 向上拖动浏览历史消息
      await tester.drag(listFinder, const Offset(0, 450));
      await tester.pumpAndSettle();
      expect(scrollToBottomFinder, findsOneWidget);

      // 点击「回到底部」恢复吸附并隐藏按钮
      await tester.tap(scrollToBottomFinder);
      await tester.pumpAndSettle();
      expect(scrollToBottomFinder, findsNothing);
      expect(find.text('回复 #24'), findsOneWidget);
    });

    testWidgets('设置弹窗：Mock 隐藏 API Key 且默认 ai-chat-mock-sse；OpenAI 无默认值；模式切换完整保留回显', (
      tester,
    ) async {
      final repo = _ControllableChatRepository();
      final storage = _InMemorySecureConfigStorage();
      await tester.pumpWidget(_buildTestApp(repo, storage: storage));
      await tester.pumpAndSettle();

      final settingsButton = find.byTooltip('接口配置');
      final baseUrlField = find.byKey(
        const ValueKey<String>('settings_base_url_field'),
      );
      final modelField = find.byKey(
        const ValueKey<String>('settings_model_field'),
      );
      final apiKeyField = find.byKey(
        const ValueKey<String>('settings_api_key_field'),
      );
      final saveButton = find.byKey(
        const ValueKey<String>('settings_save_button'),
      );

      // 1. 打开设置默认在「本地 Mock SSE」
      await tester.tap(settingsButton);
      await tester.pumpAndSettle();

      expect(apiKeyField, findsNothing);
      expect(
        tester.widget<TextField>(modelField).controller?.text,
        'ai-chat-mock-sse',
      );
      // 自定义 Mock Base URL 为 Android 模拟器地址
      await tester.enterText(baseUrlField, 'http://10.0.2.2:8787/v1');
      await tester.pump();

      // 2. 切换至「OpenAI 兼容接口」：显示 API Key 且默认全为空
      await tester.tap(find.text('OpenAI 兼容接口'));
      await tester.pumpAndSettle();

      expect(apiKeyField, findsOneWidget);
      expect(tester.widget<TextField>(baseUrlField).controller?.text, isEmpty);
      expect(tester.widget<TextField>(modelField).controller?.text, isEmpty);
      expect(tester.widget<TextField>(apiKeyField).controller?.text, isEmpty);

      // 填写 OpenAI 配置并保存
      await tester.enterText(baseUrlField, 'https://api.example.com/v1');
      await tester.enterText(modelField, 'ep-custom-model');
      await tester.enterText(apiKeyField, 'sk-test-123456');
      await tester.pump();
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      // 3. 重新打开设置，验证 OpenAI 回显完整；切换回 Mock 再切回 OpenAI 均保留已保存值
      await tester.tap(settingsButton);
      await tester.pumpAndSettle();

      expect(apiKeyField, findsOneWidget);
      expect(
        tester.widget<TextField>(baseUrlField).controller?.text,
        'https://api.example.com/v1',
      );
      expect(
        tester.widget<TextField>(modelField).controller?.text,
        'ep-custom-model',
      );
      expect(
        tester.widget<TextField>(apiKeyField).controller?.text,
        'sk-test-123456',
      );

      // 切回 Mock SSE：隐藏 API Key，回显之前修改过的 Mock Base URL 与默认模型
      await tester.tap(find.text('本地 Mock SSE'));
      await tester.pumpAndSettle();

      expect(apiKeyField, findsNothing);
      expect(
        tester.widget<TextField>(baseUrlField).controller?.text,
        'http://10.0.2.2:8787/v1',
      );
      expect(
        tester.widget<TextField>(modelField).controller?.text,
        'ai-chat-mock-sse',
      );

      // 再切回 OpenAI 兼容接口：已保存配置不被清空
      await tester.tap(find.text('OpenAI 兼容接口'));
      await tester.pumpAndSettle();

      expect(apiKeyField, findsOneWidget);
      expect(
        tester.widget<TextField>(baseUrlField).controller?.text,
        'https://api.example.com/v1',
      );
      expect(
        tester.widget<TextField>(modelField).controller?.text,
        'ep-custom-model',
      );
      expect(
        tester.widget<TextField>(apiKeyField).controller?.text,
        'sk-test-123456',
      );
    });

    testWidgets('完整流式发送流程：展示用户消息、清空输入框、渲染 Markdown 并恢复发送按钮', (
      tester,
    ) async {
      final repo = _ControllableChatRepository();
      await tester.pumpWidget(_buildTestApp(repo));
      await tester.pumpAndSettle();

      final inputFinder = find.byKey(const ValueKey<String>('chat_input_field'));
      final sendFinder = find.byKey(const ValueKey<String>('chat_send_button'));
      final stopFinder = find.byKey(const ValueKey<String>('chat_stop_button'));

      await tester.enterText(inputFinder, '演示 Markdown 流式回复');
      await tester.pump();
      await tester.tap(sendFinder);
      await tester.pump();
      await tester.pump();

      // 发送后输入框已清空，用户消息立刻上屏，按钮切换为停止
      expect(tester.widget<TextField>(inputFinder).controller?.text, isEmpty);
      expect(find.text('演示 Markdown 流式回复'), findsOneWidget);
      expect(stopFinder, findsOneWidget);
      expect(sendFinder, findsNothing);

      final controller = repo.activeControllers.single;
      controller.add(const AiStreamDelta(textDelta: '### 核心结论\n\n'));
      controller.add(const AiStreamDelta(textDelta: '- 支持 **Markdown** 渲染\n'));
      await tester.pump();

      expect(find.text('核心结论'), findsOneWidget);
      expect(find.text('生成中...'), findsOneWidget);

      controller.add(const AiStreamDelta(textDelta: '```dart\nprint(1);\n```'));
      controller.add(const AiStreamDelta.done(finishReason: 'stop'));
      await controller.close();
      await tester.pumpAndSettle();

      // 完成后隐藏生成中指示器，停止按钮切回发送按钮（因输入框为空处于禁用）
      expect(find.text('生成中...'), findsNothing);
      expect(find.text('print(1);'), findsOneWidget);
      expect(stopFinder, findsNothing);
      expect(sendFinder, findsOneWidget);
      expect(tester.widget<FilledButton>(sendFinder).onPressed, isNull);
    });

    testWidgets('流式输出半段后断流失败：保留已有部分文本并展示重试按钮，点击原地重试不产生重复用户消息', (
      tester,
    ) async {
      final repo = _ControllableChatRepository();
      await tester.pumpWidget(_buildTestApp(repo));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey<String>('chat_input_field')),
        'broken_stream',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('chat_send_button')));
      await tester.pump();
      await tester.pump();

      final c1 = repo.activeControllers[0];
      c1.add(const AiStreamDelta(textDelta: '断流前已输出的前半段内容'));
      await tester.pump();

      c1.addError(
        const ChatException(
          type: ChatErrorType.network,
          message: '服务端连接异常中断，未收到完整结束标记',
        ),
      );
      await c1.close();
      await tester.pumpAndSettle();

      // 保留部分输出 + 展示错误标题、详细原因与可点击的重试按钮
      expect(find.text('断流前已输出的前半段内容'), findsOneWidget);
      expect(find.text('网络异常'), findsOneWidget);
      expect(find.text('服务端连接异常中断，未收到完整结束标记'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      // 点击重试按钮后原地重置为 pending 且用户消息只有 1 条
      await tester.tap(find.text('重试'));
      await tester.pump();
      await tester.pump();

      expect(find.text('broken_stream'), findsOneWidget);
      expect(find.text('正在思考...'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('chat_stop_button')),
        findsOneWidget,
      );

      final c2 = repo.activeControllers[1];
      c2.add(const AiStreamDelta(textDelta: '断流重试后的完整输出'));
      c2.add(const AiStreamDelta.done(finishReason: 'stop'));
      await c2.close();
      await tester.pumpAndSettle();

      expect(find.text('broken_stream'), findsOneWidget);
      expect(find.text('断流重试后的完整输出'), findsOneWidget);
      expect(find.text('网络异常'), findsNothing);
    });

    testWidgets('清空记录弹窗：取消保留历史，确认后清空并回到空态引导页', (tester) async {
      final repo = _ControllableChatRepository(
        initial: [
          ChatMessage.user(id: 'u-1', content: '待清空的历史消息', sequence: 1),
          ChatMessage.assistantPending(id: 'a-1', sequence: 2)
              .appendDelta('历史 AI 回复')
              .markCompleted(),
        ],
      );
      await tester.pumpWidget(_buildTestApp(repo));
      await tester.pumpAndSettle();

      expect(find.text('待清空的历史消息'), findsOneWidget);
      final clearButton = find.widgetWithIcon(
        IconButton,
        Icons.delete_outline_rounded,
      );
      expect(tester.widget<IconButton>(clearButton).onPressed, isNotNull);

      // 首次点击后选择「取消」
      await tester.tap(clearButton);
      await tester.pumpAndSettle();
      expect(find.text('清空聊天记录'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('待清空的历史消息'), findsOneWidget);

      // 再次点击后选择「清空」
      await tester.tap(clearButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();

      expect(find.text('待清空的历史消息'), findsNothing);
      expect(find.text('开始一段新对话'), findsOneWidget);
      expect(tester.widget<IconButton>(clearButton).onPressed, isNull);
    });

    testWidgets('强杀恢复历史展示：带内容残留显示已停止提示，无内容残留显示意外中断并支持原地重试', (
      tester,
    ) async {
      final recoveredWithContent = ChatMessage.assistantPending(
        id: 'a-crash-content',
        sequence: 2,
      ).appendDelta('强杀前已落盘的半段内容').recoverFromCrash();
      final recoveredEmpty = ChatMessage.assistantPending(
        id: 'a-crash-empty',
        sequence: 4,
      ).recoverFromCrash();

      final repo = _ControllableChatRepository(
        initial: [
          ChatMessage.user(id: 'u-1', content: '第一问', sequence: 1),
          recoveredWithContent,
          ChatMessage.user(id: 'u-2', content: '第二问', sequence: 3),
          recoveredEmpty,
        ],
      );
      await tester.pumpWidget(_buildTestApp(repo));
      await tester.pumpAndSettle();

      expect(find.text('强杀前已落盘的半段内容'), findsOneWidget);
      expect(find.text('已停止生成（应用上次意外关闭）'), findsOneWidget);
      expect(find.text('生成意外中断'), findsOneWidget);
      expect(find.text('上次生成意外中断，请点击重试'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      // 点击无内容中断气泡的重试按钮并验证恢复成功
      await tester.tap(find.text('重试'));
      await tester.pump();
      await tester.pump();

      expect(find.text('正在思考...'), findsOneWidget);
      final retryController = repo.activeControllers.single;
      retryController.add(const AiStreamDelta(textDelta: '强杀后原地重试恢复成功'));
      retryController.add(const AiStreamDelta.done(finishReason: 'stop'));
      await retryController.close();
      await tester.pumpAndSettle();

      expect(find.text('强杀后原地重试恢复成功'), findsOneWidget);
      expect(find.text('生成意外中断'), findsNothing);
    });
  });
}
