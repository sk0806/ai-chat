import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../viewmodels/chat_providers.dart';
import '../widgets/chat_input_bar.dart';
import '../widgets/message_list_view.dart';
import '../widgets/settings_bottom_sheet.dart';

/// AI 聊天主页面。
///
/// - 启动时触发历史消息冷启动恢复与数据源配置加载；
/// - 监听 [WidgetsBindingObserver]，应用切后台时主动触发流式缓冲刷盘；
/// - 组合智能吸底消息列表、底部自适应输入栏与数据源切换面板。
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key});

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future<void>.microtask(() {
      if (!mounted) {
        return;
      }
      ref.read(settingsViewModelProvider.notifier).initialize();
      ref.read(chatViewModelProvider.notifier).initialize();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      ref.read(chatViewModelProvider.notifier).flushOnBackground();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _openSettingsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const SettingsBottomSheet(),
    );
  }

  Future<void> _confirmClearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空聊天记录'),
        content: const Text('确定清空本地全部对话记录吗？此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await ref.read(chatViewModelProvider.notifier).clearHistory();
    }
  }

  @override
  Widget build(BuildContext context) {
    final chatState = ref.watch(chatViewModelProvider);
    final providerConfig = ref.watch(
      settingsViewModelProvider.select((s) => s.config),
    );
    final viewModel = ref.read(chatViewModelProvider.notifier);
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            const Text('AI 聊天'),
            const SizedBox(width: 8),
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: providerConfig.isMock
                      ? colorScheme.secondaryContainer
                      : colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  providerConfig.isMock ? 'Mock SSE' : 'OpenAI 兼容',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: providerConfig.isMock
                        ? colorScheme.onSecondaryContainer
                        : colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '清空记录',
            onPressed: chatState.messages.isEmpty ? null : _confirmClearHistory,
            icon: const Icon(Icons.delete_outline_rounded),
          ),
          IconButton(
            tooltip: '接口配置',
            onPressed: _openSettingsSheet,
            icon: const Icon(Icons.tune_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          if (chatState.globalError != null)
            MaterialBanner(
              content: Text(chatState.globalError!),
              backgroundColor: colorScheme.errorContainer,
              actions: [
                TextButton(
                  onPressed: viewModel.initialize,
                  child: const Text('重试加载'),
                ),
              ],
            ),
          Expanded(
            child: MessageListView(
              messages: chatState.messages,
              isInitializing: chatState.isInitializing,
              isGenerating: chatState.isGenerating,
              isMockMode: providerConfig.isMock,
              canRetryMessage: chatState.canRetryMessage,
              onRetryMessage: viewModel.retryMessage,
            ),
          ),
          ChatInputBar(
            isGenerating: chatState.isGenerating,
            isDisabled: chatState.isInitializing,
            onSend: viewModel.sendMessage,
            onStop: viewModel.stopGeneration,
          ),
        ],
      ),
    );
  }
}
