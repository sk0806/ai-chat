import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/ai_provider_config.dart';
import 'chat_providers.dart';

/// 接口与数据源配置状态（同时持有 Mock 与 OpenAI 兼容两套独立配置，切换不丢失）。
@immutable
class SettingsState {
  const SettingsState({
    required this.settings,
    this.isLoaded = false,
  });

  final AiProviderSettings settings;
  final bool isLoaded;

  /// 当前生效的接口配置。
  AiProviderConfig get config => settings.activeConfig;

  SettingsState copyWith({
    AiProviderSettings? settings,
    bool? isLoaded,
  }) {
    return SettingsState(
      settings: settings ?? this.settings,
      isLoaded: isLoaded ?? this.isLoaded,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SettingsState &&
            other.settings == settings &&
            other.isLoaded == isLoaded);
  }

  @override
  int get hashCode => Object.hash(settings, isLoaded);
}

/// 数据源配置 ViewModel：负责本地 Mock SSE 与真实 OpenAI/火山方舟接口切换及分模式安全落盘。
class SettingsViewModel extends Notifier<SettingsState> {
  bool _disposed = false;

  @override
  SettingsState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
    });
    return SettingsState(
      settings: AiProviderSettings.fromEnvironment(),
      isLoaded: false,
    );
  }

  Future<void> initialize() async {
    final storage = ref.read(secureConfigStorageProvider);
    try {
      final loaded = await storage.loadSettings();
      if (_disposed) {
        return;
      }
      state = SettingsState(settings: loaded, isLoaded: true);
    } catch (_) {
      if (_disposed) {
        return;
      }
      state = state.copyWith(isLoaded: true);
    }
  }

  /// 保存完整多模式配置集合（保留未激活模式的历史配置不被清空）。
  Future<void> saveSettings(AiProviderSettings settings) async {
    if (_disposed) {
      return;
    }
    state = SettingsState(settings: settings, isLoaded: true);
    final storage = ref.read(secureConfigStorageProvider);
    await storage.saveSettings(settings);
  }

  /// 更新单个模式配置并切换为当前激活模式，同时完整保留另一模式已保存配置。
  Future<void> updateConfig(AiProviderConfig config) async {
    final nextSettings = config.isMock
        ? state.settings.copyWith(
            activeMode: AiProviderMode.mockSse,
            mockConfig: config.copyWith(mode: AiProviderMode.mockSse, apiKey: ''),
          )
        : state.settings.copyWith(
            activeMode: AiProviderMode.openAiCompatible,
            openAiConfig: config.copyWith(mode: AiProviderMode.openAiCompatible),
          );
    await saveSettings(nextSettings);
  }
}
