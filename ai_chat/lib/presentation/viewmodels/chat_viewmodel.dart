import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/chat_error_type.dart';
import '../../core/error/chat_exception.dart';
import '../../domain/models/ai_stream_delta.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/message_status.dart';
import '../../domain/repositories/chat_repository.dart';
import 'chat_providers.dart';
import 'chat_state.dart';

/// 聊天核心业务控制器（MVVM ViewModel）。
///
/// 职责边界：
/// - 发送防空与单飞互斥锁，防止双击连发或流式生成中并发触发新流；
/// - 递增 `requestId` 代际令牌，彻底隔离过期/取消流的迟到回调；
/// - 流式输出双通道节流：UI 帧级合并刷新 + 磁盘时间窗口节流写入 + 终态强制串行刷盘；
/// - 原地失败重试（复用目标消息前的历史上下文，不产生重复用户消息）；
/// - 销毁时释放所有流订阅、CancelToken 与 Timer，防止内存泄漏。
class ChatViewModel extends Notifier<ChatState> {
  late ChatRepository _repository;
  late ChatTimingConfig _timingConfig;
  late String Function() _generateId;

  bool _initialized = false;
  bool _disposed = false;

  /// 同步请求互斥锁（在任何 async await 之前置位，避免双击竞态）。
  bool _isRequestLocked = false;

  /// 单调递增的请求代际令牌，用于丢弃旧流或已取消流的残留事件。
  int _currentRequestId = 0;

  /// 单调递增的本地消息序号。
  int _nextSequence = 1;

  CancelToken? _activeCancelToken;
  StreamSubscription<AiStreamDelta>? _activeSubscription;
  ChatMessage? _activeMessage;

  Timer? _uiFlushTimer;
  Timer? _persistFlushTimer;
  bool _hasUnpersistedChanges = false;

  /// 串行落盘队列，保证终态强制落盘严格排在早先的节流写入之后，避免乱序覆盖。
  Future<void> _persistQueue = Future<void>.value();

  @override
  ChatState build() {
    _repository = ref.watch(chatRepositoryProvider);
    _timingConfig = ref.watch(chatTimingConfigProvider);
    _generateId = ref.watch(messageIdGeneratorProvider);

    ref.onDispose(_disposeResources);
    return const ChatState();
  }

  /// 启动初始化：执行强杀恢复兜底并加载本地历史消息。
  Future<void> initialize() async {
    if (_initialized || _disposed) {
      return;
    }
    _initialized = true;
    state = state.copyWith(isInitializing: true, globalError: null);

    try {
      final messages = await _repository.loadMessagesWithRecovery();
      if (_disposed) {
        return;
      }
      _nextSequence = messages.isEmpty
          ? 1
          : messages.map((m) => m.sequence).reduce(math.max) + 1;
      state = state.copyWith(
        messages: messages,
        isInitializing: false,
        isGenerating: false,
        activeMessageId: null,
        globalError: null,
      );
    } catch (error) {
      if (_disposed) {
        return;
      }
      _initialized = false;
      state = state.copyWith(
        isInitializing: false,
        globalError: '加载历史记录失败：$error',
      );
    }
  }

  /// 发送新消息。
  ///
  /// 返回 `true` 表示请求已被受理并启动；若输入为空白或当前存在活跃生成则返回 `false`。
  Future<bool> sendMessage(String rawText) async {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    if (_disposed || state.isInitializing || _isRequestLocked || state.isGenerating) {
      return false;
    }

    // 同步加锁与分配代际令牌（必须在首个 await 之前完成）
    _isRequestLocked = true;
    final requestId = ++_currentRequestId;

    final now = DateTime.now().toUtc();
    final userMessage = ChatMessage.user(
      id: _generateId(),
      content: trimmed,
      sequence: _nextSequence++,
      now: now,
    );
    final assistantPlaceholder = ChatMessage.assistantPending(
      id: _generateId(),
      sequence: _nextSequence++,
      now: now,
    );

    final contextSnapshot = <ChatMessage>[...state.messages, userMessage];
    final nextMessages = <ChatMessage>[
      ...state.messages,
      userMessage,
      assistantPlaceholder,
    ];

    _activeMessage = assistantPlaceholder;
    _hasUnpersistedChanges = false;

    state = state.copyWith(
      messages: nextMessages,
      isGenerating: true,
      activeMessageId: assistantPlaceholder.id,
      globalError: null,
    );

    // 立即将用户消息与占位 AI 消息原子落盘
    await _enqueuePersist(
      () => _repository.saveMessages(<ChatMessage>[
        userMessage,
        assistantPlaceholder,
      ]),
    );

    // 若在等待落盘期间用户已点击停止或控制器已销毁，则中止启动流
    if (_isStaleOrDisposed(requestId)) {
      return false;
    }

    _startStreaming(
      requestId: requestId,
      contextMessages: contextSnapshot,
    );
    return true;
  }

  /// 停止当前正在生成的请求：立即中断底层流与计时器，保留已生成文本并强制落盘。
  Future<void> stopGeneration() async {
    if (_disposed || (!state.isGenerating && !_isRequestLocked)) {
      return;
    }

    // 立即失效当前请求代际，后续任何残留异步事件均将被丢弃
    ++_currentRequestId;

    final current = _activeMessage ?? _findMessageById(state.activeMessageId);
    _teardownActiveStream(cancelReason: 'user_stopped');
    _activeMessage = null;
    _hasUnpersistedChanges = false;
    _isRequestLocked = false;

    if (current != null && current.isActive) {
      final reason = current.hasContent
          ? const ChatErrorInfo(
              type: ChatErrorType.cancelled,
              message: '已停止生成',
            )
          : const ChatErrorInfo(
              type: ChatErrorType.cancelled,
              message: '已取消生成',
            );
      final stopped = current.markStopped(reason: reason);
      state = state.copyWith(
        messages: _replaceMessage(state.messages, stopped),
        isGenerating: false,
        activeMessageId: null,
      );
      await _enqueuePersist(() => _repository.updateMessage(stopped));
      return;
    }

    state = state.copyWith(
      isGenerating: false,
      activeMessageId: null,
    );
  }

  /// 原地重试失败（或中断）的 AI 消息：复用该消息前的历史上下文，不产生重复用户消息。
  Future<bool> retryMessage(String messageId) async {
    if (_disposed || state.isInitializing || _isRequestLocked || state.isGenerating) {
      return false;
    }

    final targetIndex = state.messages.indexWhere((m) => m.id == messageId);
    if (targetIndex < 0) {
      return false;
    }

    final target = state.messages[targetIndex];
    if (!target.isAssistant || !target.status.canResetToPending) {
      return false;
    }

    // 同步加锁与分配代际令牌
    _isRequestLocked = true;
    final requestId = ++_currentRequestId;

    final resetMessage = target.resetForRetry();
    final contextBeforeTarget = state.messages.sublist(0, targetIndex);

    _activeMessage = resetMessage;
    _hasUnpersistedChanges = false;

    state = state.copyWith(
      messages: _replaceMessage(state.messages, resetMessage),
      isGenerating: true,
      activeMessageId: resetMessage.id,
      globalError: null,
    );

    await _enqueuePersist(() => _repository.updateMessage(resetMessage));

    if (_isStaleOrDisposed(requestId)) {
      return false;
    }

    _startStreaming(
      requestId: requestId,
      contextMessages: contextBeforeTarget,
    );
    return true;
  }

  /// 应用退到后台时主动刷盘一次，降低进程被强杀时的丢字风险（不中断当前生成）。
  Future<void> flushOnBackground() async {
    if (_disposed) {
      return;
    }
    final current = _activeMessage;
    if (current != null && _hasUnpersistedChanges) {
      _hasUnpersistedChanges = false;
      await _enqueuePersist(() => _repository.updateMessage(current));
    }
  }

  /// 清空当前会话历史记录（若正在生成会先安全停止）。
  Future<void> clearHistory() async {
    if (_disposed) {
      return;
    }
    if (state.isGenerating || _isRequestLocked) {
      await stopGeneration();
    }
    await _enqueuePersist(() => _repository.clearAllMessages());
    if (_disposed) {
      return;
    }
    _nextSequence = 1;
    state = state.copyWith(
      messages: const <ChatMessage>[],
      isGenerating: false,
      activeMessageId: null,
      globalError: null,
    );
  }

  /// 等待当前排队的异步持久化操作全部完成（供测试与生命周期收尾使用）。
  Future<void> waitForPendingPersistence() => _persistQueue;

  void _startStreaming({
    required int requestId,
    required List<ChatMessage> contextMessages,
  }) {
    final cancelToken = CancelToken();
    _activeCancelToken = cancelToken;

    final config = ref.read(settingsViewModelProvider).config;
    final stream = _repository.streamChat(
      contextMessages: contextMessages,
      config: config,
      cancelToken: cancelToken,
    );

    _activeSubscription = stream.listen(
      (delta) => _handleDelta(requestId, delta),
      onError: (Object error, StackTrace stackTrace) =>
          _handleError(requestId, error),
      onDone: () => _handleStreamDone(requestId),
      cancelOnError: true,
    );
  }

  void _handleDelta(int requestId, AiStreamDelta delta) {
    if (_isStaleOrDisposed(requestId)) {
      return;
    }

    if (delta.isDone) {
      _finalizeCompleted(requestId);
      return;
    }

    if (!delta.hasText) {
      return;
    }

    final current = _activeMessage;
    if (current == null || !current.isActive) {
      return;
    }

    final wasPending = current.status == MessageStatus.pending;
    final updated = current.appendDelta(delta.textDelta);
    _activeMessage = updated;

    if (wasPending) {
      // 收到首个有效 token：立即切至 streaming 刷新 UI 并落盘状态转换，
      // 后续高频 token 走节流窗口批量合并
      _hasUnpersistedChanges = false;
      state = state.copyWith(
        messages: _replaceMessage(state.messages, updated),
      );
      unawaited(_enqueuePersist(() => _repository.updateMessage(updated)));
      return;
    }

    _hasUnpersistedChanges = true;
    _scheduleUiFlush(requestId);
    _schedulePersistFlush(requestId);
  }

  void _handleError(int requestId, Object error) {
    if (_isStaleOrDisposed(requestId)) {
      return;
    }

    final exception = error is ChatException
        ? error
        : ChatException(
            type: ChatErrorType.unknown,
            message: '请求异常：$error',
            cause: error,
          );

    if (exception.type == ChatErrorType.cancelled) {
      unawaited(stopGeneration());
      return;
    }

    ++_currentRequestId;
    final current = _activeMessage;
    _teardownActiveStream(cancelReason: 'stream_error');
    _activeMessage = null;
    _hasUnpersistedChanges = false;
    _isRequestLocked = false;

    if (current != null && current.isActive) {
      final failed = current.markFailed(exception.toErrorInfo());
      state = state.copyWith(
        messages: _replaceMessage(state.messages, failed),
        isGenerating: false,
        activeMessageId: null,
      );
      unawaited(_enqueuePersist(() => _repository.updateMessage(failed)));
      return;
    }

    state = state.copyWith(
      isGenerating: false,
      activeMessageId: null,
    );
  }

  void _handleStreamDone(int requestId) {
    if (_isStaleOrDisposed(requestId)) {
      return;
    }
    _finalizeCompleted(requestId);
  }

  void _finalizeCompleted(int requestId) {
    if (_isStaleOrDisposed(requestId)) {
      return;
    }

    ++_currentRequestId;
    final current = _activeMessage;
    _teardownActiveStream(cancelReason: 'stream_completed');
    _activeMessage = null;
    _hasUnpersistedChanges = false;
    _isRequestLocked = false;

    if (current == null || !current.isActive) {
      state = state.copyWith(
        isGenerating: false,
        activeMessageId: null,
      );
      return;
    }

    // 防御空流直接结束：若仍为 pending（未收到任何文本），标记为 emptyResponse 失败
    final ChatMessage terminalMessage;
    if (current.status == MessageStatus.pending) {
      terminalMessage = current.markFailed(
        const ChatErrorInfo(
          type: ChatErrorType.emptyResponse,
          message: '未收到有效回复内容，请点击重试',
        ),
      );
    } else {
      terminalMessage = current.markCompleted();
    }

    state = state.copyWith(
      messages: _replaceMessage(state.messages, terminalMessage),
      isGenerating: false,
      activeMessageId: null,
    );
    unawaited(_enqueuePersist(() => _repository.updateMessage(terminalMessage)));
  }

  void _scheduleUiFlush(int requestId) {
    if (_timingConfig.uiFlushInterval <= Duration.zero) {
      _flushUiNow(requestId);
      return;
    }
    if (_uiFlushTimer?.isActive ?? false) {
      return;
    }
    _uiFlushTimer = Timer(_timingConfig.uiFlushInterval, () {
      _uiFlushTimer = null;
      _flushUiNow(requestId);
    });
  }

  void _flushUiNow(int requestId) {
    if (_isStaleOrDisposed(requestId)) {
      return;
    }
    final current = _activeMessage;
    if (current == null) {
      return;
    }
    state = state.copyWith(
      messages: _replaceMessage(state.messages, current),
    );
  }

  void _schedulePersistFlush(int requestId) {
    if (_timingConfig.persistThrottleInterval <= Duration.zero) {
      _flushPersistNow(requestId);
      return;
    }
    if (_persistFlushTimer?.isActive ?? false) {
      return;
    }
    _persistFlushTimer = Timer(_timingConfig.persistThrottleInterval, () {
      _persistFlushTimer = null;
      _flushPersistNow(requestId);
    });
  }

  void _flushPersistNow(int requestId) {
    if (_isStaleOrDisposed(requestId)) {
      return;
    }
    final current = _activeMessage;
    if (current == null || !_hasUnpersistedChanges) {
      return;
    }
    _hasUnpersistedChanges = false;
    unawaited(_enqueuePersist(() => _repository.updateMessage(current)));
  }

  Future<void> _enqueuePersist(Future<void> Function() action) {
    _persistQueue = _persistQueue
        .then((_) => action())
        .catchError((Object _) {
          // 单次落盘异常不阻断后续串行写入队列
        });
    return _persistQueue;
  }

  void _teardownActiveStream({required String cancelReason}) {
    _uiFlushTimer?.cancel();
    _uiFlushTimer = null;
    _persistFlushTimer?.cancel();
    _persistFlushTimer = null;

    final subscription = _activeSubscription;
    _activeSubscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }

    final cancelToken = _activeCancelToken;
    _activeCancelToken = null;
    if (cancelToken != null && !cancelToken.isCancelled) {
      cancelToken.cancel(cancelReason);
    }
  }

  void _disposeResources() {
    _disposed = true;
    ++_currentRequestId;

    final current = _activeMessage;
    final shouldFlush = current != null && _hasUnpersistedChanges;

    _teardownActiveStream(cancelReason: 'controller_disposed');
    _activeMessage = null;
    _hasUnpersistedChanges = false;
    _isRequestLocked = false;

    if (shouldFlush) {
      unawaited(_enqueuePersist(() => _repository.updateMessage(current)));
    }
  }

  bool _isStaleOrDisposed(int requestId) {
    return _disposed || requestId != _currentRequestId;
  }

  ChatMessage? _findMessageById(String? id) {
    if (id == null) {
      return null;
    }
    for (final message in state.messages) {
      if (message.id == id) {
        return message;
      }
    }
    return null;
  }

  List<ChatMessage> _replaceMessage(
    List<ChatMessage> list,
    ChatMessage updated,
  ) {
    final index = list.indexWhere((m) => m.id == updated.id);
    if (index < 0) {
      return list;
    }
    final next = List<ChatMessage>.of(list, growable: false);
    next[index] = updated;
    return next;
  }
}
