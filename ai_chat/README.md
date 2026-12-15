# ai_chat（Flutter 移动端工程）

本目录为 AI 聊天应用的 Flutter 移动端代码（Android / iOS）。完整项目说明、本地 Mock SSE 启动与真机联调指南请参阅仓库根目录 [README.md](../README.md) 与 [mock_server/README.md](../mock_server/README.md)。

## 分层目录结构

```text
lib/
├── core/           # 配置模型、异常定义、Dio、SSE 流式转换器、SQLite 与 Keychain/Keystore 存储
├── data/           # SQLite 本地数据源、OpenAI 兼容 SSE 客户端、ChatRepositoryImpl
├── domain/         # ChatMessage、MessageStatus 状态机、AiStreamDelta、ChatRepository 抽象
└── presentation/   # Riverpod ViewModel、ChatPage、Markdown 气泡、智能自动滚动列表、配置弹窗
```

## 常用开发命令

```bash
# 安装依赖
flutter pub get

# 静态代码检查
flutter analyze --fatal-infos

# 运行全部单元与 Widget 测试（46 项）
flutter test

# 默认本地 Mock SSE 启动
flutter run

# 使用 --dart-define 注入真实 OpenAI 兼容接口（不硬编码 Key）
flutter run \
  --dart-define=AI_PROVIDER_MODE=openai_compatible \
  --dart-define=AI_BASE_URL=https://ark.cn-beijing.volces.com/api/v3 \
  --dart-define=AI_MODEL=ep-your-endpoint-id \
  --dart-define=AI_API_KEY=your-api-key
```
