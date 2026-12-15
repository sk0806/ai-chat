import 'package:ai_chat/core/error/chat_error_type.dart';
import 'package:ai_chat/domain/models/chat_message.dart';
import 'package:ai_chat/domain/models/message_role.dart';
import 'package:ai_chat/domain/models/message_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MessageStatus 状态机流转约束', () {
    test('pending 仅允许流转至 streaming / stopped / failed', () {
      expect(MessageStatus.pending.canTransitionTo(MessageStatus.streaming), isTrue);
      expect(MessageStatus.pending.canTransitionTo(MessageStatus.stopped), isTrue);
      expect(MessageStatus.pending.canTransitionTo(MessageStatus.failed), isTrue);

      expect(MessageStatus.pending.canTransitionTo(MessageStatus.completed), isFalse);
      expect(MessageStatus.pending.canTransitionTo(MessageStatus.pending), isFalse);
    });

    test('streaming 允许继续 streaming 或流转至 completed / stopped / failed', () {
      expect(MessageStatus.streaming.canTransitionTo(MessageStatus.streaming), isTrue);
      expect(MessageStatus.streaming.canTransitionTo(MessageStatus.completed), isTrue);
      expect(MessageStatus.streaming.canTransitionTo(MessageStatus.stopped), isTrue);
      expect(MessageStatus.streaming.canTransitionTo(MessageStatus.failed), isTrue);

      expect(MessageStatus.streaming.canTransitionTo(MessageStatus.pending), isFalse);
    });

    test('completed 为严格终态，禁止流转至任何状态', () {
      for (final target in MessageStatus.values) {
        expect(
          MessageStatus.completed.canTransitionTo(target),
          isFalse,
          reason: 'completed 不应允许流转至 ${target.wireValue}',
        );
      }
    });

    test('stopped 与 failed 仅允许流转回 pending（用于重试/重新生成）', () {
      expect(MessageStatus.stopped.allowedNextStatuses, {MessageStatus.pending});
      expect(MessageStatus.failed.allowedNextStatuses, {MessageStatus.pending});
    });
  });

  group('ChatMessage 生命周期与边界行为', () {
    final t0 = DateTime.utc(2026, 12, 15, 12, 0, 0);
    final t1 = DateTime.utc(2026, 12, 15, 12, 0, 1);
    final t2 = DateTime.utc(2026, 12, 15, 12, 0, 2);

    test('正常流式生命周期：pending -> streaming -> completed', () {
      final initial = ChatMessage.assistantPending(
        id: 'ai-1',
        sequence: 2,
        now: t0,
      );
      expect(initial.status, MessageStatus.pending);
      expect(initial.isIncludedInContext, isFalse);

      final chunk1 = initial.appendDelta('你好，', now: t1);
      expect(chunk1.status, MessageStatus.streaming);
      expect(chunk1.content, '你好，');
      expect(chunk1.isIncludedInContext, isFalse);

      final chunk2 = chunk1.appendDelta('世界！', now: t1);
      expect(chunk2.status, MessageStatus.streaming);
      expect(chunk2.content, '你好，世界！');

      final done = chunk2.markCompleted(now: t2);
      expect(done.status, MessageStatus.completed);
      expect(done.content, '你好，世界！');
      expect(done.isIncludedInContext, isTrue);

      // completed 之后禁止再追加增量或改写状态
      expect(
        () => done.appendDelta('迟到尾包'),
        throwsA(isA<InvalidMessageStatusTransitionException>()),
      );
      expect(
        () => done.markStopped(),
        throwsA(isA<InvalidMessageStatusTransitionException>()),
      );
    });

    test('pending 不可直接 markCompleted（防止空响应误标完成）', () {
      final pending = ChatMessage.assistantPending(
        id: 'ai-empty',
        sequence: 2,
        now: t0,
      );
      expect(
        () => pending.markCompleted(),
        throwsA(isA<InvalidMessageStatusTransitionException>()),
      );
    });

    test('生成中停止保留部分内容并允许纳入后续上下文', () {
      final streaming = ChatMessage.assistantPending(
        id: 'ai-stop',
        sequence: 2,
        now: t0,
      ).appendDelta('部分回答内容', now: t1);

      final stopped = streaming.markStopped(now: t2);
      expect(stopped.status, MessageStatus.stopped);
      expect(stopped.content, '部分回答内容');
      expect(stopped.isIncludedInContext, isTrue);

      // 停止后不允许再追加迟到 token
      expect(
        () => stopped.appendDelta('残余数据'),
        throwsA(isA<InvalidMessageStatusTransitionException>()),
      );
    });

    test('pending 阶段立即停止产生空白 stopped 消息，不纳入后续上下文', () {
      final stoppedEmpty = ChatMessage.assistantPending(
        id: 'ai-stop-empty',
        sequence: 2,
        now: t0,
      ).markStopped(now: t1);

      expect(stoppedEmpty.status, MessageStatus.stopped);
      expect(stoppedEmpty.content, isEmpty);
      expect(stoppedEmpty.isIncludedInContext, isFalse);
    });

    test('失败后保留已生成内容，原地重试清空内容与错误并递增 retryCount', () {
      final streaming = ChatMessage.assistantPending(
        id: 'ai-fail',
        sequence: 2,
        now: t0,
      ).appendDelta('出错前的内容', now: t1);

      const error = ChatErrorInfo(
        type: ChatErrorType.network,
        message: '连接中途断开',
      );
      final failed = streaming.markFailed(error, now: t2);
      expect(failed.status, MessageStatus.failed);
      expect(failed.content, '出错前的内容');
      expect(failed.error, error);
      expect(failed.isIncludedInContext, isFalse);

      final retried = failed.resetForRetry(now: t2);
      expect(retried.id, failed.id);
      expect(retried.sequence, failed.sequence);
      expect(retried.status, MessageStatus.pending);
      expect(retried.content, isEmpty);
      expect(retried.error, isNull);
      expect(retried.retryCount, 1);
    });

    test('冷启动强杀恢复：有内容转 stopped，无内容转 failed', () {
      final killedWithText = ChatMessage.assistantPending(
        id: 'ai-crash-1',
        sequence: 2,
        now: t0,
      ).appendDelta('强杀前已落盘文本', now: t1);

      final recoveredStopped = killedWithText.recoverFromCrash(now: t2);
      expect(recoveredStopped.status, MessageStatus.stopped);
      expect(recoveredStopped.content, '强杀前已落盘文本');
      expect(recoveredStopped.error?.type, ChatErrorType.appTerminated);
      expect(recoveredStopped.isIncludedInContext, isTrue);

      final killedEmpty = ChatMessage.assistantPending(
        id: 'ai-crash-2',
        sequence: 4,
        now: t0,
      );
      final recoveredFailed = killedEmpty.recoverFromCrash(now: t2);
      expect(recoveredFailed.status, MessageStatus.failed);
      expect(recoveredFailed.content, isEmpty);
      expect(recoveredFailed.error?.type, ChatErrorType.appTerminated);
      expect(recoveredFailed.isIncludedInContext, isFalse);
    });

    test('用户消息不允许调用 AI 状态流转方法', () {
      final userMsg = ChatMessage.user(
        id: 'u-1',
        content: '你好',
        sequence: 1,
        now: t0,
      );
      expect(userMsg.role, MessageRole.user);
      expect(userMsg.isIncludedInContext, isTrue);
      expect(() => userMsg.appendDelta('x'), throwsStateError);
      expect(() => userMsg.markStopped(), throwsStateError);
    });
  });
}
