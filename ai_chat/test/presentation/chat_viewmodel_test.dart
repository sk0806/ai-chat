import 'dart:async';

import 'package:ai_chat/core/config/ai_provider_config.dart';
import 'package:ai_chat/core/error/chat_error_type.dart';
import 'package:ai_chat/core/error/chat_exception.dart';
import 'package:ai_chat/domain/models/ai_stream_delta.dart';
import 'package:ai_chat/domain/models/chat_message.dart';
import 'package:ai_chat/domain/models/message_status.dart';
import 'package:ai_chat/domain/repositories/chat_repository.dart';
import 'package:ai_chat/presentation/viewmodels/chat_providers.dart';
import 'package:ai_chat/presentation/viewmodels/chat_state.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _CapturedStreamRequest {
  _CapturedStreamRequest({
    required this.contextMessages,
    required this.config,
    required this.cancelToken,
    required this.controller,
  });

  final List<ChatMessage> contextMessages;
  final AiProviderConfig config;
  final CancelToken cancelToken;
  final StreamController<AiStreamDelta> controller;
}

class _FakeChatRepository implements ChatRepository {
  _FakeChatRepository({List<ChatMessage>? initialMessages}) {
    if (initialMessages != null) {
      for (final msg in initialMessages) {
        _store[msg.id] = msg;
      }
    }
  }

  final Map<String, ChatMessage> _store = <String, ChatMessage>{};
  final List<ChatMessage> updateHistory = <ChatMessage>[];
  final List<_CapturedStreamRequest> streamRequests = <_CapturedStreamRequest>[];

  int saveCalls = 0;
  int updateCalls = 0;
  Completer<void>? saveDelayGate;

  List<ChatMessage> get persistedOrdered {
    final list = _store.values.toList();
    list.sort((a, b) => a.sequence.compareTo(b.sequence));
    return list;
  }

  @override
  Future<List<ChatMessage>> loadMessagesWithRecovery() async {
    return persistedOrdered;
  }

  @override
  Future<void> saveMessages(List<ChatMessage> messages) async {
    saveCalls += 1;
    final gate = saveDelayGate;
    if (gate != null) {
      await gate.future;
    }
    for (final msg in messages) {
      _store[msg.id] = msg;
    }
  }

  @override
  Future<void> updateMessage(ChatMessage message) async {
    updateCalls += 1;
    updateHistory.add(message);
    _store[message.id] = message;
  }

  @override
  Future<void> deleteMessage(String id) async {
    _store.remove(id);
  }

  @override
  Future<int> nextSequence() async {
    if (_store.isEmpty) {
      return 1;
    }
    var maxSeq = 0;
    for (final msg in _store.values) {
      if (msg.sequence > maxSeq) maxSeq = msg.sequence;
    }
    return maxSeq + 1;
  }

  @override
  Future<void> clearAllMessages() async {
    _store.clear();
  }

  @override
  Stream<AiStreamDelta> streamChat({
    required List<ChatMessage> contextMessages,
    required AiProviderConfig config,
    required CancelToken cancelToken,
  }) {
    final controller = StreamController<AiStreamDelta>();
    streamRequests.add(
      _CapturedStreamRequest(
        contextMessages: List<ChatMessage>.unmodifiable(contextMessages),
        config: config,
        cancelToken: cancelToken,
        controller: controller,
      ),
    );
    return controller.stream;
  }
}

ProviderContainer _createContainer({
  required _FakeChatRepository repository,
  ChatTimingConfig timingConfig = const ChatTimingConfig(
    uiFlushInterval: Duration(milliseconds: 20),
    persistThrottleInterval: Duration(milliseconds: 250),
  ),
}) {
  var idCounter = 0;
  return ProviderContainer(
    overrides: [
      chatRepositoryProvider.overrideWithValue(repository),
      chatTimingConfigProvider.overrideWithValue(timingConfig),
      messageIdGeneratorProvider.overrideWithValue(() => 'msg-${++idCounter}'),
    ],
  );
}

void main() {
  group('ChatViewModel 发送、流式节流与落盘', () {
    test('过滤纯空白输入，不触发落盘与网络请求', () async {
      final repo = _FakeChatRepository();
      final container = _createContainer(repository: repo);
      addTearDown(container.dispose);

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      expect(await vm.sendMessage(''), isFalse);
      expect(await vm.sendMessage('   \n\t  '), isFalse);
      expect(container.read(chatViewModelProvider).messages, isEmpty);
      expect(repo.saveCalls, 0);
      expect(repo.streamRequests, isEmpty);
    });

    test('发送立即落盘 user+pending，高频 token 落盘节流，终态强制全量刷盘', () async {
      final repo = _FakeChatRepository();
      final container = _createContainer(
        repository: repo,
        timingConfig: const ChatTimingConfig(
          uiFlushInterval: Duration(milliseconds: 15),
          persistThrottleInterval: Duration(milliseconds: 300),
        ),
      );
      addTearDown(container.dispose);

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      final accepted = await vm.sendMessage('  你好 Flutter  ');
      expect(accepted, isTrue);

      final afterSend = container.read(chatViewModelProvider);
      expect(afterSend.isGenerating, isTrue);
      expect(afterSend.messages, hasLength(2));
      expect(afterSend.messages[0].content, '你好 Flutter');
      expect(afterSend.messages[0].status, MessageStatus.completed);
      expect(afterSend.messages[1].status, MessageStatus.pending);
      expect(repo.saveCalls, 1);
      expect(repo.persistedOrdered, hasLength(2));

      final req = repo.streamRequests.single;
      // 模拟高频推送 25 个字符（全部发生在 300ms 持久化节流窗口内）
      const fullText = '这是一个用于验证流式落盘节流机制的二十五字长句。';
      for (final ch in fullText.split('')) {
        req.controller.add(AiStreamDelta(textDelta: ch));
      }

      // 稍等微任务处理，但远小于 300ms 节流窗口
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final midState = container.read(chatViewModelProvider);
      expect(midState.messages[1].status, MessageStatus.streaming);
      expect(midState.messages[1].content, fullText);
      // 关键断言：25 个字符仅在首字 pending->streaming 写库 1 次，而非写 25 次
      expect(repo.updateCalls, 1);

      // 等待超过 300ms 节流窗口，确认批量节流写盘触发 1 次
      await Future<void>.delayed(const Duration(milliseconds: 320));
      await vm.waitForPendingPersistence();
      expect(repo.updateCalls, 2);
      expect(repo.persistedOrdered[1].content, fullText);

      // 推送最后一个字并立即结束，验证终态强制落盘
      req.controller.add(const AiStreamDelta(textDelta: '完毕'));
      req.controller.add(const AiStreamDelta.done(finishReason: 'stop'));
      await req.controller.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await vm.waitForPendingPersistence();

      final endState = container.read(chatViewModelProvider);
      expect(endState.isGenerating, isFalse);
      expect(endState.activeMessageId, isNull);
      expect(endState.messages[1].status, MessageStatus.completed);
      expect(endState.messages[1].content, '$fullText完毕');
      expect(repo.persistedOrdered[1].status, MessageStatus.completed);
      expect(repo.persistedOrdered[1].content, '$fullText完毕');
      // 总计：首字(1) + 节流批写(1) + 终态强制落盘(1) = 3 次（远小于 26 次）
      expect(repo.updateCalls, 3);
    });
  });

  group('ChatViewModel 并发拦截与防重', () {
    test('连续快速双击发送（落盘异步间隙内）与生成中再次发送均被互斥拦截', () async {
      final repo = _FakeChatRepository();
      final saveGate = Completer<void>();
      repo.saveDelayGate = saveGate;

      final container = _createContainer(repository: repo);
      addTearDown(container.dispose);

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      // 连续同步发起两次发送，第一次卡在 saveMessages await 上
      final firstFuture = vm.sendMessage('第一条问题');
      final secondFuture = vm.sendMessage('第二条连点问题');

      expect(await secondFuture, isFalse);

      saveGate.complete();
      expect(await firstFuture, isTrue);

      // 生成中再发第三条依然被阻止
      expect(await vm.sendMessage('生成中的第三条'), isFalse);

      expect(container.read(chatViewModelProvider).messages, hasLength(2));
      expect(repo.streamRequests, hasLength(1));

      await vm.stopGeneration();
    });
  });

  group('ChatViewModel 停止生成与过期令牌隔离', () {
    test('streaming 中点击停止：保留已生成文本并落盘，彻底隔离旧流后续残余 token', () async {
      final repo = _FakeChatRepository();
      final container = _createContainer(repository: repo);
      addTearDown(container.dispose);

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      await vm.sendMessage('讲个故事');
      final req = repo.streamRequests.single;

      req.controller.add(const AiStreamDelta(textDelta: '从前有座山，'));
      req.controller.add(const AiStreamDelta(textDelta: '山里有座庙。'));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      await vm.stopGeneration();

      expect(req.cancelToken.isCancelled, isTrue);
      final stoppedState = container.read(chatViewModelProvider);
      expect(stoppedState.isGenerating, isFalse);
      expect(stoppedState.messages[1].status, MessageStatus.stopped);
      expect(stoppedState.messages[1].content, '从前有座山，山里有座庙。');
      expect(stoppedState.messages[1].error?.message, '已停止生成');
      expect(repo.persistedOrdered[1].status, MessageStatus.stopped);
      expect(repo.persistedOrdered[1].content, '从前有座山，山里有座庙。');

      final updateCountAtStop = repo.updateCalls;

      // 模拟旧流在取消后仍有残余数据或异常事件抵达，不应污染已停止状态
      if (!req.controller.isClosed) {
        req.controller.add(const AiStreamDelta(textDelta: '不应出现的残余文本'));
        req.controller.addError(
          const ChatException(type: ChatErrorType.network, message: '残余错误'),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final afterResidual = container.read(chatViewModelProvider);
      expect(afterResidual.messages[1].status, MessageStatus.stopped);
      expect(afterResidual.messages[1].content, '从前有座山，山里有座庙。');
      expect(repo.updateCalls, updateCountAtStop);
      await req.controller.close();
    });

    test('pending 首字未到即点击停止：置为 stopped 并给出明确取消状态标识', () async {
      final repo = _FakeChatRepository();
      final container = _createContainer(repository: repo);
      addTearDown(container.dispose);

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      await vm.sendMessage('首字前停止');
      final req = repo.streamRequests.single;
      expect(container.read(chatViewModelProvider).messages[1].status, MessageStatus.pending);

      await vm.stopGeneration();

      expect(req.cancelToken.isCancelled, isTrue);
      final state = container.read(chatViewModelProvider);
      expect(state.messages[1].status, MessageStatus.stopped);
      expect(state.messages[1].content, isEmpty);
      expect(state.messages[1].error?.type, ChatErrorType.cancelled);
      expect(state.messages[1].error?.message, '已取消生成');
      expect(repo.persistedOrdered[1].status, MessageStatus.stopped);
      await req.controller.close();
    });
  });

  group('ChatViewModel 失败处理与原地重试', () {
    test('捕获 ChatException 保留部分内容并落盘；原地重试不产生重复用户消息且复用前置上下文', () async {
      final repo = _FakeChatRepository();
      final container = _createContainer(repository: repo);
      addTearDown(container.dispose);

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      await vm.sendMessage('error_500');
      final req1 = repo.streamRequests[0];

      // 输出前半段后服务端报错
      req1.controller.add(const AiStreamDelta(textDelta: '出错前的部分输出'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      req1.controller.addError(
        const ChatException(
          type: ChatErrorType.httpStatus,
          httpStatusCode: 500,
          message: '模拟服务端内部错误（HTTP 500）',
        ),
      );
      await req1.controller.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await vm.waitForPendingPersistence();

      final failedState = container.read(chatViewModelProvider);
      expect(failedState.isGenerating, isFalse);
      expect(failedState.messages, hasLength(2));
      final failedAi = failedState.messages[1];
      expect(failedAi.status, MessageStatus.failed);
      expect(failedAi.content, '出错前的部分输出');
      expect(failedAi.error?.type, ChatErrorType.httpStatus);
      expect(failedAi.error?.httpStatusCode, 500);
      expect(repo.persistedOrdered[1].status, MessageStatus.failed);

      // 原地点击重试
      final retried = await vm.retryMessage(failedAi.id);
      expect(retried, isTrue);

      // 并发保护：重试进行中再次点击重试或发送均被拦截
      expect(await vm.retryMessage(failedAi.id), isFalse);
      expect(await vm.sendMessage('并发新消息'), isFalse);

      final retryingState = container.read(chatViewModelProvider);
      // 关键断言：消息总数仍为 2，没有产生重复用户消息，AI 消息原地复用原 ID 与 sequence
      expect(retryingState.messages, hasLength(2));
      expect(retryingState.messages[1].id, failedAi.id);
      expect(retryingState.messages[1].sequence, failedAi.sequence);
      expect(retryingState.messages[1].status, MessageStatus.pending);
      expect(retryingState.messages[1].content, isEmpty);
      expect(retryingState.messages[1].error, isNull);
      expect(retryingState.messages[1].retryCount, 1);

      // 校验重试请求携带的上下文仅包含该 AI 消息之前的用户消息
      final req2 = repo.streamRequests[1];
      expect(req2.contextMessages, hasLength(1));
      expect(req2.contextMessages.single.id, failedState.messages[0].id);

      // 重试成功完成
      req2.controller.add(const AiStreamDelta(textDelta: '重试后的完整回答'));
      req2.controller.add(const AiStreamDelta.done(finishReason: 'stop'));
      await req2.controller.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await vm.waitForPendingPersistence();

      final finalState = container.read(chatViewModelProvider);
      expect(finalState.isGenerating, isFalse);
      expect(finalState.messages, hasLength(2));
      expect(finalState.messages[1].status, MessageStatus.completed);
      expect(finalState.messages[1].content, '重试后的完整回答');
      expect(repo.persistedOrdered[1].status, MessageStatus.completed);
      expect(repo.persistedOrdered[1].content, '重试后的完整回答');
    });

    test('禁止对已完成或用户消息触发重试', () async {
      final repo = _FakeChatRepository(
        initialMessages: [
          ChatMessage.user(id: 'u-1', content: 'hi', sequence: 1),
          ChatMessage.assistantPending(id: 'a-1', sequence: 2)
              .appendDelta('hello')
              .markCompleted(),
        ],
      );
      final container = _createContainer(repository: repo);
      addTearDown(container.dispose);

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      expect(await vm.retryMessage('u-1'), isFalse);
      expect(await vm.retryMessage('a-1'), isFalse);
      expect(await vm.retryMessage('not-exist'), isFalse);
      expect(repo.streamRequests, isEmpty);
    });
  });

  group('ChatViewModel 生命周期与后台刷盘安全', () {
    test('退后台调用 flushOnBackground 立即同步未落盘内容且不中断生成', () async {
      final repo = _FakeChatRepository();
      final container = _createContainer(
        repository: repo,
        timingConfig: const ChatTimingConfig(
          uiFlushInterval: Duration(milliseconds: 10),
          persistThrottleInterval: Duration(seconds: 5),
        ),
      );
      addTearDown(container.dispose);

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      await vm.sendMessage('测试后台刷盘');
      final req = repo.streamRequests.single;
      req.controller.add(const AiStreamDelta(textDelta: '第一段'));
      req.controller.add(const AiStreamDelta(textDelta: '第二段'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 此时 5s 节流窗未到，磁盘仍只有首字“第一段”
      expect(repo.persistedOrdered[1].content, '第一段');

      await vm.flushOnBackground();
      expect(repo.persistedOrdered[1].content, '第一段第二段');
      expect(container.read(chatViewModelProvider).isGenerating, isTrue);

      await vm.stopGeneration();
      await req.controller.close();
    });

    test('Controller 销毁（dispose）时释放流订阅、CancelToken 与 Timer 且不泄漏异常', () async {
      final repo = _FakeChatRepository();
      final container = _createContainer(
        repository: repo,
        timingConfig: const ChatTimingConfig(
          uiFlushInterval: Duration(milliseconds: 50),
          persistThrottleInterval: Duration(milliseconds: 80),
        ),
      );

      final vm = container.read(chatViewModelProvider.notifier);
      await vm.initialize();

      await vm.sendMessage('销毁测试');
      final req = repo.streamRequests.single;
      req.controller.add(const AiStreamDelta(textDelta: '首段'));
      req.controller.add(const AiStreamDelta(textDelta: '未刷盘续段'));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // 销毁容器，模拟页面退出/销毁
      container.dispose();

      expect(req.cancelToken.isCancelled, isTrue);
      expect(req.controller.hasListener, isFalse);

      // 等待超过原 Timer 周期，确认计时器均已取消且无任何 StateError 抛出
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(repo.persistedOrdered[1].content, '首段未刷盘续段');
      await req.controller.close();
    });
  });
}
