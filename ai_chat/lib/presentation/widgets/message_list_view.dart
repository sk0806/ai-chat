import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../domain/models/chat_message.dart';
import 'message_bubble.dart';
import 'scroll_to_bottom_button.dart';

/// 智能自动滚动消息列表组件。
///
/// 滚动策略：
/// - 维护 `_isAtBottom` 底部吸附态（距底部 <= [bottomThreshold] px 视为吸底）；
/// - App 冷启动恢复历史记录后，采用多帧稳定跳转确保懒加载长列表精准滚到最底部；
/// - 处于吸底态时，新消息到达、流式内容增长或键盘弹出自动对齐底部；
/// - 用户手动上滑浏览历史时立即解除吸附，不与用户抢滚动条，并在右下角展示「回到底部」按钮；
/// - 全程校验 `mounted` 与 `ScrollController.hasClients`，并忽略水平滚动事件，避免异常。
class MessageListView extends StatefulWidget {
  const MessageListView({
    super.key,
    required this.messages,
    required this.isInitializing,
    required this.isGenerating,
    required this.isMockMode,
    required this.canRetryMessage,
    required this.onRetryMessage,
  });

  /// 判定处于底部吸附状态的像素阈值（40px~60px 区间）。
  static const double bottomThreshold = 52.0;

  final List<ChatMessage> messages;
  final bool isInitializing;
  final bool isGenerating;
  final bool isMockMode;
  final bool Function(ChatMessage message) canRetryMessage;
  final void Function(String messageId) onRetryMessage;

  @override
  State<MessageListView> createState() => _MessageListViewState();
}

class _MessageListViewState extends State<MessageListView> {
  static const int _maxSettleFrames = 8;

  final ScrollController _scrollController = ScrollController();

  bool _isAtBottom = true;
  bool _scrollScheduled = false;
  bool _isProgrammaticScrolling = false;
  bool _didInitialScroll = false;
  int _remainingSettleFrames = 0;
  double _lastBottomInset = 0.0;

  @override
  void initState() {
    super.initState();
    if (!widget.isInitializing && widget.messages.isNotEmpty) {
      _didInitialScroll = true;
      _scheduleJumpToBottom(settle: true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    if (bottomInset != _lastBottomInset) {
      final keyboardExpanded = bottomInset > _lastBottomInset;
      _lastBottomInset = bottomInset;
      if (keyboardExpanded && _isAtBottom && widget.messages.isNotEmpty) {
        _scheduleJumpToBottom(settle: true);
      }
    }
  }

  @override
  void didUpdateWidget(covariant MessageListView oldWidget) {
    super.didUpdateWidget(oldWidget);

    // 冷启动加载完成后多帧稳定跳至最底部（解决 ListView.builder 懒加载估算高度偏小问题）
    if (!_didInitialScroll &&
        !widget.isInitializing &&
        widget.messages.isNotEmpty) {
      _didInitialScroll = true;
      _isAtBottom = true;
      _scheduleJumpToBottom(settle: true);
      return;
    }

    // 清空记录后重置吸附态与首次滚动标记
    if (widget.messages.isEmpty) {
      _didInitialScroll = false;
      _remainingSettleFrames = 0;
      if (!_isAtBottom) {
        _isAtBottom = true;
      }
      return;
    }

    // 场景 1：消息数量增加（发送新消息），恢复底部吸附并滚到底部
    if (widget.messages.length > oldWidget.messages.length) {
      final lastMsg = widget.messages.last;
      if (lastMsg.isUser || lastMsg.isActive || _isAtBottom) {
        _setAtBottom(true);
        _scheduleJumpToBottom(settle: true);
      }
      return;
    }

    // 场景 2：流式内容或终态高度变化，仅在吸底态下自动跟随
    if (_isAtBottom && oldWidget.messages.isNotEmpty) {
      final currentLast = widget.messages.last;
      final previousLast = oldWidget.messages.last;
      final contentChanged =
          currentLast.id != previousLast.id ||
          currentLast.content.length != previousLast.content.length ||
          currentLast.status != previousLast.status;
      if (contentChanged) {
        _scheduleJumpToBottom();
      }
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _setAtBottom(bool nextValue) {
    if (!nextValue) {
      // 用户主动离开底部时立刻停止任何剩余的多帧自动对齐
      _remainingSettleFrames = 0;
    }
    if (_isAtBottom != nextValue && mounted) {
      setState(() {
        _isAtBottom = nextValue;
      });
    }
  }

  /// 调度滚到底部；当 [settle] 为 `true` 时，会在后续几帧持续校准
  /// `maxScrollExtent`，确保变高 Markdown 长列表在冷启动后真正到达最底部。
  void _scheduleJumpToBottom({bool settle = false}) {
    if (settle && _remainingSettleFrames < _maxSettleFrames) {
      _remainingSettleFrames = _maxSettleFrames;
    }
    if (_scrollScheduled) {
      return;
    }
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_isAtBottom) {
        _remainingSettleFrames = 0;
        return;
      }
      if (!_scrollController.hasClients) {
        if (_remainingSettleFrames > 0) {
          _remainingSettleFrames -= 1;
          _scheduleJumpToBottom();
        }
        return;
      }
      final position = _scrollController.position;
      if (!position.hasContentDimensions) {
        if (_remainingSettleFrames > 0) {
          _remainingSettleFrames -= 1;
          _scheduleJumpToBottom();
        }
        return;
      }

      final maxExtent = position.maxScrollExtent;
      final distanceToBottom = (maxExtent - position.pixels).abs();
      if (distanceToBottom > 0.5) {
        _isProgrammaticScrolling = true;
        try {
          _scrollController.jumpTo(maxExtent);
        } finally {
          _isProgrammaticScrolling = false;
        }
        // 跳转后可能触发新气泡懒加载导致 maxScrollExtent 继续增大，下一帧复核对齐
        if (_remainingSettleFrames > 0) {
          _remainingSettleFrames -= 1;
          _scheduleJumpToBottom();
        }
      } else if (_remainingSettleFrames > 0 && maxExtent == 0.0) {
        // 极端情况下首帧尚未完成排版，允许再复核一帧
        _remainingSettleFrames -= 1;
        _scheduleJumpToBottom();
      } else {
        _remainingSettleFrames = 0;
      }
    });
  }

  Future<void> _handleScrollToBottomPressed() async {
    _setAtBottom(true);
    if (!mounted || !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (!position.hasContentDimensions) {
      return;
    }
    _isProgrammaticScrolling = true;
    try {
      await _scrollController.animateTo(
        position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    } catch (_) {
      // 忽略动画中途被手动打断或组件销毁导致的取消
    } finally {
      _isProgrammaticScrolling = false;
      if (mounted && _isAtBottom) {
        _scheduleJumpToBottom(settle: true);
      }
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    // 忽略程序自动跳转/动画过程以及内部代码块横向滚动
    if (_isProgrammaticScrolling ||
        notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }

    final metrics = notification.metrics;
    final distanceFromBottom = metrics.maxScrollExtent - metrics.pixels;

    if (notification is UserScrollNotification) {
      if (notification.direction == ScrollDirection.forward &&
          distanceFromBottom > MessageListView.bottomThreshold) {
        _setAtBottom(false);
      } else if (notification.direction == ScrollDirection.reverse &&
          distanceFromBottom <= MessageListView.bottomThreshold) {
        _setAtBottom(true);
      }
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      // dragDetails != null 表示用户手指正在主动拖动
      if (notification.dragDetails != null) {
        _setAtBottom(distanceFromBottom <= MessageListView.bottomThreshold);
      }
      return false;
    }

    if (notification is ScrollEndNotification) {
      _setAtBottom(distanceFromBottom <= MessageListView.bottomThreshold);
    }

    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isInitializing) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.2),
        ),
      );
    }

    if (widget.messages.isEmpty) {
      return _buildEmptyPlaceholder(context);
    }

    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: ListView.builder(
            key: const ValueKey<String>('chat_message_list'),
            controller: _scrollController,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.only(top: 12, bottom: 20),
            itemCount: widget.messages.length,
            itemBuilder: (context, index) {
              final message = widget.messages[index];
              return MessageBubble(
                key: ValueKey<String>(message.id),
                message: message,
                canRetry: widget.canRetryMessage(message),
                onRetry: () => widget.onRetryMessage(message.id),
              );
            },
          ),
        ),
        if (!_isAtBottom)
          Positioned(
            right: 14,
            bottom: 12,
            child: ScrollToBottomButton(
              isGenerating: widget.isGenerating,
              onPressed: _handleScrollToBottomPressed,
            ),
          ),
      ],
    );
  }

  Widget _buildEmptyPlaceholder(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.chat_bubble_outline_rounded,
              size: 40,
              color: colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text(
              '开始一段新对话',
              style: theme.textTheme.titleMedium?.copyWith(
                color: colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              widget.isMockMode
                  ? '当前为本地 Mock SSE 模式，支持输入普通问题或触发词\nerror_500 / timeout / broken_stream / bad_json'
                  : '当前为 OpenAI 兼容接口模式，输入内容即可流式对话',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
