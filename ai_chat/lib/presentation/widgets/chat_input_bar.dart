import 'package:flutter/material.dart';

/// 底部多行自适应输入栏。
///
/// - 适配底部安全区（[SafeArea]）；
/// - 输入框支持 1~5 行自适应并限制最大高度，避免溢出；
/// - 空闲态展示「发送」按钮（空白输入时禁用），生成中切换为「停止」按钮。
class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    super.key,
    required this.isGenerating,
    required this.isDisabled,
    required this.onSend,
    required this.onStop,
  });

  final bool isGenerating;
  final bool isDisabled;
  final Future<bool> Function(String text) onSend;
  final Future<void> Function() onStop;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  final TextEditingController _controller = TextEditingController();
  bool _hasNonBlankText = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final nextHasText = _controller.text.trim().isNotEmpty;
    if (nextHasText != _hasNonBlankText) {
      setState(() {
        _hasNonBlankText = nextHasText;
      });
    }
  }

  Future<void> _handleSend() async {
    if (widget.isGenerating || widget.isDisabled || !_hasNonBlankText) {
      return;
    }
    // 点击发送后立即收起软键盘，确保完整视野查看 AI 流式回复
    FocusManager.instance.primaryFocus?.unfocus();
    final text = _controller.text;
    final accepted = await widget.onSend(text);
    if (accepted && mounted) {
      _controller.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final canPressSend =
        !widget.isGenerating && !widget.isDisabled && _hasNonBlankText;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.7),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 120),
                  child: TextField(
                    key: const ValueKey<String>('chat_input_field'),
                    controller: _controller,
                    enabled: !widget.isDisabled,
                    minLines: 1,
                    maxLines: 5,
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      hintText: widget.isGenerating
                          ? 'AI 正在回复，可随时点击停止...'
                          : '输入消息...',
                      isDense: true,
                      filled: true,
                      fillColor: colorScheme.surfaceContainerLow,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide(
                          color: colorScheme.outlineVariant,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide(
                          color: colorScheme.outlineVariant,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide(
                          color: colorScheme.primary,
                          width: 1.4,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 40,
                child: widget.isGenerating
                    ? FilledButton.icon(
                        key: const ValueKey<String>('chat_stop_button'),
                        onPressed: widget.onStop,
                        icon: const Icon(Icons.stop_rounded, size: 18),
                        label: const Text('停止'),
                        style: FilledButton.styleFrom(
                          backgroundColor: colorScheme.error,
                          foregroundColor: colorScheme.onError,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                      )
                    : FilledButton.icon(
                        key: const ValueKey<String>('chat_send_button'),
                        onPressed: canPressSend ? _handleSend : null,
                        icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                        label: const Text('发送'),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
