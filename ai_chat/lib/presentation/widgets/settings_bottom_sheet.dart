import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/ai_provider_config.dart';
import '../viewmodels/chat_providers.dart';

/// 接口数据源配置弹窗：
/// - 支持本地 Mock SSE 与 OpenAI 兼容接口独立配置与完整回显；
/// - 切换模式时保留两种模式各自已保存及当前编辑中的草稿，不会清空或恢复默认；
/// - 仅在选中「OpenAI 兼容接口」时显示 API Key 输入框，选中「本地 Mock SSE」时隐藏。
class SettingsBottomSheet extends ConsumerStatefulWidget {
  const SettingsBottomSheet({super.key});

  @override
  ConsumerState<SettingsBottomSheet> createState() =>
      _SettingsBottomSheetState();
}

class _SettingsBottomSheetState extends ConsumerState<SettingsBottomSheet> {
  late AiProviderMode _mode;
  late AiProviderConfig _mockDraft;
  late AiProviderConfig _openAiDraft;

  late TextEditingController _baseUrlController;
  late TextEditingController _modelController;
  late TextEditingController _apiKeyController;
  bool _obscureApiKey = true;

  @override
  void initState() {
    super.initState();
    final savedSettings = ref.read(settingsViewModelProvider).settings;
    _mode = savedSettings.activeMode;
    _mockDraft = savedSettings.mockConfig;
    _openAiDraft = savedSettings.openAiConfig;

    final active = savedSettings.configFor(_mode);
    _baseUrlController = TextEditingController(text: active.baseUrl);
    _modelController = TextEditingController(text: active.model);
    _apiKeyController = TextEditingController(text: _openAiDraft.apiKey);
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _modelController.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  /// 将当前输入框内容同步回当前模式草稿，避免切换模式时丢失内容。
  void _captureCurrentDraft() {
    if (_mode == AiProviderMode.mockSse) {
      _mockDraft = _mockDraft.copyWith(
        mode: AiProviderMode.mockSse,
        baseUrl: _baseUrlController.text.trim(),
        model: _modelController.text.trim(),
        apiKey: '',
      );
    } else {
      _openAiDraft = _openAiDraft.copyWith(
        mode: AiProviderMode.openAiCompatible,
        baseUrl: _baseUrlController.text.trim(),
        model: _modelController.text.trim(),
        apiKey: _apiKeyController.text.trim(),
      );
    }
  }

  void _onModeChanged(AiProviderMode nextMode) {
    if (nextMode == _mode) {
      return;
    }
    // 切换前先保存当前模式输入框草稿，再回显目标模式已保存/已编辑的配置
    _captureCurrentDraft();
    setState(() {
      _mode = nextMode;
      final target = nextMode == AiProviderMode.mockSse
          ? _mockDraft
          : _openAiDraft;
      _baseUrlController.text = target.baseUrl;
      _modelController.text = target.model;
      if (nextMode == AiProviderMode.openAiCompatible) {
        _apiKeyController.text = _openAiDraft.apiKey;
      }
    });
  }

  Future<void> _save() async {
    _captureCurrentDraft();
    final activeDraft = _mode == AiProviderMode.mockSse
        ? _mockDraft
        : _openAiDraft;

    if (activeDraft.baseUrl.isEmpty || activeDraft.model.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请填写完整的接口地址（Base URL）与模型名称')),
      );
      return;
    }

    await ref
        .read(settingsViewModelProvider.notifier)
        .saveSettings(
          AiProviderSettings(
            activeMode: _mode,
            mockConfig: _mockDraft,
            openAiConfig: _openAiDraft,
          ),
        );

    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final isOpenAiMode = _mode == AiProviderMode.openAiCompatible;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  '接口数据源配置',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            const SizedBox(height: 12),
            SegmentedButton<AiProviderMode>(
              segments: const [
                ButtonSegment<AiProviderMode>(
                  value: AiProviderMode.mockSse,
                  label: Text('本地 Mock SSE'),
                ),
                ButtonSegment<AiProviderMode>(
                  value: AiProviderMode.openAiCompatible,
                  label: Text('OpenAI 兼容接口'),
                ),
              ],
              selected: <AiProviderMode>{_mode},
              onSelectionChanged: (selection) => _onModeChanged(selection.first),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey<String>('settings_base_url_field'),
              controller: _baseUrlController,
              decoration: InputDecoration(
                labelText: 'Base URL',
                hintText: isOpenAiMode
                    ? '请输入 OpenAI 兼容接口地址'
                    : '如 http://127.0.0.1:8787/v1',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            if (!isOpenAiMode) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  ActionChip(
                    label: const Text('iOS / 本机 127.0.0.1'),
                    onPressed: () {
                      _baseUrlController.text = 'http://127.0.0.1:8787/v1';
                    },
                  ),
                  ActionChip(
                    label: const Text('Android 模拟器 10.0.2.2'),
                    onPressed: () {
                      _baseUrlController.text = 'http://10.0.2.2:8787/v1';
                    },
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '真机联调：Android 可执行 adb reverse tcp:8787 tcp:8787 复用 127.0.0.1；'
                '或填入 mock_server 启动日志中的局域网 IP（如 http://192.168.x.x:8787/v1）。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey<String>('settings_model_field'),
              controller: _modelController,
              decoration: InputDecoration(
                labelText: 'Model / Endpoint ID',
                hintText: isOpenAiMode
                    ? '请输入模型名称或推理接入点 ID'
                    : AiProviderConfig.defaultMockModel,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            if (isOpenAiMode) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey<String>('settings_api_key_field'),
                controller: _apiKeyController,
                obscureText: _obscureApiKey,
                decoration: InputDecoration(
                  labelText: 'API Key（加密存储于本机安全区）',
                  hintText: '请输入 API Key',
                  border: const OutlineInputBorder(),
                  isDense: true,
                  suffixIcon: IconButton(
                    onPressed: () {
                      setState(() {
                        _obscureApiKey = !_obscureApiKey;
                      });
                    },
                    icon: Icon(
                      _obscureApiKey ? Icons.visibility_off : Icons.visibility,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey<String>('settings_save_button'),
              onPressed: _save,
              child: const Text('保存配置'),
            ),
          ],
        ),
      ),
    );
  }
}
