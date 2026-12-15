import 'package:flutter/material.dart';

/// 用户上滑浏览历史消息时，在右下角展示的轻量「回到底部」悬浮按钮。
class ScrollToBottomButton extends StatelessWidget {
  const ScrollToBottomButton({
    super.key,
    required this.isGenerating,
    required this.onPressed,
  });

  final bool isGenerating;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 2,
      color: colorScheme.surfaceContainerHigh,
      shape: const StadiumBorder(),
      child: InkWell(
        key: const ValueKey<String>('scroll_to_bottom_button'),
        onTap: onPressed,
        customBorder: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 4),
              Text(
                isGenerating ? '回到底部 · 生成中' : '回到底部',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
