import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../core/error/chat_error_type.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/message_status.dart';

/// 单条聊天消息气泡组件。
///
/// - 用户消息右对齐，纯文本展示；
/// - AI 消息左对齐，使用轻量 Markdown 渲染，清晰展示
///   `pending` / `streaming` / `completed` / `stopped` / `failed` 状态；
/// - 外层包裹 [RepaintBoundary]，隔离历史气泡重绘开销。
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.canRetry,
    required this.onRetry,
  });

  final ChatMessage message;
  final bool canRetry;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final isUser = message.isUser;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxBubbleWidth = (constraints.maxWidth * 0.84).clamp(
              180.0,
              640.0,
            );
            return Align(
              alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxBubbleWidth),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: isUser
                        ? colorScheme.primary
                        : colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(16),
                      topRight: const Radius.circular(16),
                      bottomLeft: Radius.circular(isUser ? 16 : 4),
                      bottomRight: Radius.circular(isUser ? 4 : 16),
                    ),
                    border: isUser
                        ? null
                        : Border.all(
                            color: colorScheme.outlineVariant.withValues(
                              alpha: 0.6,
                            ),
                          ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: isUser
                        ? _buildUserContent(theme, colorScheme)
                        : _buildAssistantContent(theme, colorScheme),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildUserContent(ThemeData theme, ColorScheme colorScheme) {
    return SelectableText(
      message.content,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: colorScheme.onPrimary,
        height: 1.45,
      ),
    );
  }

  Widget _buildAssistantContent(ThemeData theme, ColorScheme colorScheme) {
    switch (message.status) {
      case MessageStatus.pending:
        return _buildPendingIndicator(theme, colorScheme);
      case MessageStatus.streaming:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildMarkdownBody(theme, colorScheme),
            const SizedBox(height: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '生成中...',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        );
      case MessageStatus.completed:
        return _buildMarkdownBody(theme, colorScheme);
      case MessageStatus.stopped:
        return _buildStoppedContent(theme, colorScheme);
      case MessageStatus.failed:
        return _buildFailedContent(theme, colorScheme);
    }
  }

  Widget _buildPendingIndicator(ThemeData theme, ColorScheme colorScheme) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: colorScheme.primary,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '正在思考...',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildStoppedContent(ThemeData theme, ColorScheme colorScheme) {
    final hintText = message.hasContent
        ? (message.error?.type == ChatErrorType.appTerminated
              ? '已停止生成（应用上次意外关闭）'
              : '已停止生成')
        : (message.error?.message ?? '已停止生成');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (message.hasContent) ...[
          _buildMarkdownBody(theme, colorScheme),
          const SizedBox(height: 8),
        ],
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.stop_circle_outlined,
              size: 14,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                hintText,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildFailedContent(ThemeData theme, ColorScheme colorScheme) {
    final error = message.error;
    final errorTitle = _formatErrorTitle(error);
    final errorDetail = error?.message ?? '请求失败，请稍后重试';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (message.hasContent) ...[
          _buildMarkdownBody(theme, colorScheme),
          const SizedBox(height: 10),
          Divider(
            height: 1,
            color: colorScheme.outlineVariant.withValues(alpha: 0.7),
          ),
          const SizedBox(height: 8),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.error_outline,
                size: 16,
                color: colorScheme.error,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    errorTitle,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    errorDetail,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: canRetry ? onRetry : null,
            icon: const Icon(Icons.refresh, size: 15),
            label: const Text('重试'),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              foregroundColor: colorScheme.error,
              side: BorderSide(
                color: canRetry
                    ? colorScheme.error.withValues(alpha: 0.6)
                    : colorScheme.outlineVariant,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMarkdownBody(ThemeData theme, ColorScheme colorScheme) {
    final baseTextStyle = theme.textTheme.bodyMedium?.copyWith(
      color: colorScheme.onSurface,
      height: 1.5,
    );
    final codeStyle = theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'monospace',
      color: colorScheme.onSurface,
      backgroundColor: colorScheme.surfaceContainerHighest.withValues(
        alpha: 0.7,
      ),
    );

    return MarkdownBody(
      data: message.content,
      selectable: true,
      softLineBreak: true,
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: baseTextStyle,
        listBullet: baseTextStyle,
        h1: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        h2: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        h3: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
        code: codeStyle,
        codeblockPadding: const EdgeInsets.all(10),
        codeblockDecoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(8),
        ),
        blockquoteDecoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: colorScheme.primary.withValues(alpha: 0.5),
              width: 3,
            ),
          ),
        ),
        blockquotePadding: const EdgeInsets.only(left: 10, top: 2, bottom: 2),
      ),
    );
  }

  String _formatErrorTitle(ChatErrorInfo? error) {
    if (error == null) {
      return '请求失败';
    }
    switch (error.type) {
      case ChatErrorType.network:
        return '网络异常';
      case ChatErrorType.connectTimeout:
        return '连接超时';
      case ChatErrorType.readTimeout:
        return '响应超时';
      case ChatErrorType.httpStatus:
        final code = error.httpStatusCode;
        return code != null ? '服务异常（HTTP $code）' : '服务响应异常';
      case ChatErrorType.sseParse:
        return '数据解析失败';
      case ChatErrorType.emptyResponse:
        return '未收到有效回复';
      case ChatErrorType.appTerminated:
        return '生成意外中断';
      case ChatErrorType.cancelled:
        return '已取消生成';
      case ChatErrorType.unknown:
        return '请求失败';
    }
  }
}
