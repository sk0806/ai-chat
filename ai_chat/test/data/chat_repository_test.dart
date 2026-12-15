import 'package:ai_chat/core/config/ai_provider_config.dart';
import 'package:ai_chat/core/error/chat_error_type.dart';
import 'package:ai_chat/core/storage/app_database.dart';
import 'package:ai_chat/data/datasources/local/chat_local_datasource.dart';
import 'package:ai_chat/data/datasources/remote/chat_api_client.dart';
import 'package:ai_chat/data/repositories/chat_repository_impl.dart';
import 'package:ai_chat/domain/models/ai_stream_delta.dart';
import 'package:ai_chat/domain/models/chat_message.dart';
import 'package:ai_chat/domain/models/message_status.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _NoopChatApiClient implements ChatApiClient {
  @override
  Stream<AiStreamDelta> streamChat({
    required List<ChatMessage> contextMessages,
    required AiProviderConfig config,
    CancelToken? cancelToken,
  }) {
    return const Stream<AiStreamDelta>.empty();
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  late AppDatabase database;
  late ChatLocalDataSource localDataSource;
  late ChatRepositoryImpl repository;

  setUp(() async {
    database = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    localDataSource = ChatLocalDataSource(database: database);
    repository = ChatRepositoryImpl(
      localDataSource: localDataSource,
      apiClient: _NoopChatApiClient(),
      maxContextMessages: 4,
    );
  });

  tearDown(() async {
    await database.close();
  });

  group('ChatRepositoryImpl 本地持久化 CRUD 与有序查询', () {
    test('支持增、改、删、清空以及按 sequence/createdAt 严格有序查询', () async {
      final sameMoment = DateTime.utc(2026, 12, 15, 13, 0, 0);

      // 故意乱序写入，验证按 sequence ASC, created_at ASC 排序
      final m3 = ChatMessage.user(
        id: 'm3',
        content: '第二轮问题',
        sequence: 3,
        now: sameMoment,
      );
      final m1 = ChatMessage.user(
        id: 'm1',
        content: '第一轮问题',
        sequence: 1,
        now: sameMoment,
      );
      final m2 = ChatMessage.assistantPending(
        id: 'm2',
        sequence: 2,
        now: sameMoment,
      ).appendDelta('初始回复', now: sameMoment).markCompleted(now: sameMoment);

      await repository.saveMessages(<ChatMessage>[m3, m1, m2]);

      expect(await repository.nextSequence(), 4);

      final loaded = await localDataSource.getAllMessages();
      expect(loaded.map((e) => e.id).toList(), <String>['m1', 'm2', 'm3']);

      // 单行更新（含失败错误信息与 retryCount 持久化校验）
      final m4 = ChatMessage.assistantPending(
        id: 'm4',
        sequence: 4,
        now: sameMoment,
      );
      await repository.saveMessages(<ChatMessage>[m4]);
      final m4Failed = m4
          .appendDelta('出错前文本', now: sameMoment)
          .markFailed(
            const ChatErrorInfo(
              type: ChatErrorType.httpStatus,
              message: '服务端内部错误',
              httpStatusCode: 500,
              rawCode: 'mock_500',
            ),
            now: sameMoment,
          );
      await repository.updateMessage(m4Failed);

      final afterUpdate = await localDataSource.getAllMessages();
      final savedM4 = afterUpdate.firstWhere((e) => e.id == 'm4');
      expect(savedM4.status, MessageStatus.failed);
      expect(savedM4.content, '出错前文本');
      expect(savedM4.error?.type, ChatErrorType.httpStatus);
      expect(savedM4.error?.httpStatusCode, 500);
      expect(savedM4.error?.rawCode, 'mock_500');

      // 删除单条
      await repository.deleteMessage('m3');
      final afterDelete = await localDataSource.getAllMessages();
      expect(afterDelete.map((e) => e.id).toList(), <String>['m1', 'm2', 'm4']);

      // 清空全部
      await repository.clearAllMessages();
      expect(await localDataSource.getAllMessages(), isEmpty);
      expect(await repository.nextSequence(), 1);
    });
  });

  group('ChatRepositoryImpl 启动恢复兜底（强杀残留修正）', () {
    test('带部分内容的 streaming 修正为 stopped 并落盘；空内容 pending/streaming 修正为 failed 并可重试', () async {
      final t0 = DateTime.utc(2026, 12, 15, 13, 10, 0);

      final u1 = ChatMessage.user(id: 'u1', content: '问题1', sequence: 1, now: t0);
      final a1StreamingWithContent = ChatMessage.assistantPending(
        id: 'a1',
        sequence: 2,
        now: t0,
      ).appendDelta('这是强杀前已落盘的部分回答', now: t0);

      final u2 = ChatMessage.user(id: 'u2', content: '问题2', sequence: 3, now: t0);
      final a2PendingEmpty = ChatMessage.assistantPending(
        id: 'a2',
        sequence: 4,
        now: t0,
      );

      final u3 = ChatMessage.user(id: 'u3', content: '问题3', sequence: 5, now: t0);
      final a3StreamingWhitespaceOnly = ChatMessage.assistantPending(
        id: 'a3',
        sequence: 6,
        now: t0,
      ).appendDelta('   \n\t ', now: t0);

      final u4 = ChatMessage.user(id: 'u4', content: '问题4', sequence: 7, now: t0);
      final a4Completed = ChatMessage.assistantPending(
        id: 'a4',
        sequence: 8,
        now: t0,
      ).appendDelta('正常完成的回答', now: t0).markCompleted(now: t0);

      // 模拟强杀前数据库残留状态
      await repository.saveMessages(<ChatMessage>[
        u1,
        a1StreamingWithContent,
        u2,
        a2PendingEmpty,
        u3,
        a3StreamingWhitespaceOnly,
        u4,
        a4Completed,
      ]);

      // 模拟 App 重启后执行恢复加载
      final recovered = await repository.loadMessagesWithRecovery();
      expect(recovered, hasLength(8));

      final rA1 = recovered.firstWhere((m) => m.id == 'a1');
      expect(rA1.status, MessageStatus.stopped);
      expect(rA1.content, '这是强杀前已落盘的部分回答');
      expect(rA1.error?.type, ChatErrorType.appTerminated);
      expect(rA1.isIncludedInContext, isTrue);

      final rA2 = recovered.firstWhere((m) => m.id == 'a2');
      expect(rA2.status, MessageStatus.failed);
      expect(rA2.content, isEmpty);
      expect(rA2.error?.type, ChatErrorType.appTerminated);
      expect(rA2.error?.message, contains('上次生成意外中断'));
      expect(rA2.status.canRetry, isTrue);

      // 验证恢复为 failed 后可直接执行原地重试状态流转
      final retriedA2 = rA2.resetForRetry();
      expect(retriedA2.status, MessageStatus.pending);
      expect(retriedA2.retryCount, 1);

      final rA3 = recovered.firstWhere((m) => m.id == 'a3');
      expect(rA3.status, MessageStatus.failed);
      expect(rA3.error?.type, ChatErrorType.appTerminated);

      final rA4 = recovered.firstWhere((m) => m.id == 'a4');
      expect(rA4.status, MessageStatus.completed);
      expect(rA4.content, '正常完成的回答');

      // 关键断言：直接绕过恢复逻辑再次查库，验证修正后的状态已真实落盘
      final persistedRows = await localDataSource.getAllMessages();
      expect(
        persistedRows.where((m) => m.status.isActive),
        isEmpty,
        reason: '冷启动恢复后数据库中不应再残留任何 pending 或 streaming 状态',
      );
      expect(
        persistedRows.firstWhere((m) => m.id == 'a1').status,
        MessageStatus.stopped,
      );
      expect(
        persistedRows.firstWhere((m) => m.id == 'a2').status,
        MessageStatus.failed,
      );
    });
  });

  group('ChatRepositoryImpl 上下文裁剪策略', () {
    test('过滤 failed 与空 stopped，保留有内容的 stopped，并按最大窗口截取最近消息', () {
      final msgs = <ChatMessage>[
        ChatMessage.user(id: '1', content: 'u1', sequence: 1),
        ChatMessage.assistantPending(id: '2', sequence: 2)
            .appendDelta('a1')
            .markCompleted(),
        ChatMessage.user(id: '3', content: 'u2', sequence: 3),
        ChatMessage.assistantPending(id: '4', sequence: 4).markFailed(
          const ChatErrorInfo(type: ChatErrorType.network, message: 'fail'),
        ),
        ChatMessage.assistantPending(id: '5', sequence: 5).markStopped(), // 空白
        ChatMessage.user(id: '6', content: 'u3', sequence: 6),
        ChatMessage.assistantPending(id: '7', sequence: 7)
            .appendDelta('部分有效回复')
            .markStopped(),
        ChatMessage.user(id: '8', content: 'u4', sequence: 8),
      ];

      final window = ChatRepositoryImpl.selectContextWindow(msgs, maxCount: 4);
      expect(window.map((m) => m.id).toList(), <String>['3', '6', '7', '8']);
    });
  });
}
