# 阶段 02：工程骨架初始化、领域状态机与独立 Mock SSE 服务

- **来源会话**：主开发会话（阶段 1 + 目录结构迁移修正）
- **日期**：2026-12-15

---

## 一、本阶段任务目标

1. 初始化 Flutter Android / iOS 基础工程并配置核心依赖（`pubspec.yaml`），搭建清晰 MVVM 目录骨架（本阶段暂不写 UI 层）。
2. 定义核心领域模型（`ChatMessage`、`MessageStatus`）及明确的状态机流转约束。
3. 编写独立的本地 Mock SSE 服务（`mock_server/`），兼容 OpenAI SSE 协议并支持全量异常触发词（正常 Markdown 流、`error_500`、`timeout`、`broken_stream`、`bad_json` 等）。

---

## 二、关键工程实现与问题处理

### 1. Flutter 工程初始化与环境处理
- 检测到工作区目录名含空格（`AI Chat`），初始化时显式传入 `--project-name ai_chat --platforms android,ios`。
- 在非交互环境下通过 `< /dev/null` 跳过 macOS iOS 签名证书交互提示，顺利生成工程骨架并完成 `dio`、`flutter_riverpod`、`sqflite`、`path`、`flutter_secure_storage`、`uuid`、`flutter_markdown_plus` 及测试依赖 `sqflite_common_ffi` 解析。

### 2. 强约束领域模型与状态机
- [message_status.dart](../../ai_chat/lib/domain/models/message_status.dart)：定义 5 态枚举、`allowedNextStatuses`、`canTransitionTo()` 与 `InvalidMessageStatusTransitionException`。
- [chat_message.dart](../../ai_chat/lib/domain/models/chat_message.dart)：将所有状态变更收口为领域方法（`appendDelta`、`markCompleted`、`markStopped`、`markFailed`、`resetForRetry`、`recoverFromCrash`），禁止通过裸 `copyWith` 绕过状态机；同时实现 `isIncludedInContext` 规则与强杀恢复收敛规则。
- 配套定义 `MessageRole`、`AiStreamDelta`、`ChatErrorType`、`ChatErrorInfo`、`ChatException`、`AiProviderConfig` 与 `ChatRepository` 抽象接口。

### 3. 零依赖本地 Mock SSE 服务
- 在 [mock_server/server.mjs](../../mock_server/server.mjs) 基于 Node.js 原生 `node:http` 实现 `POST /v1/chat/completions` 与 `GET /health`，支持客户端提前断开取消定时器，并覆盖全部触发词：
  - 默认普通文本：返回中英文 + Markdown + Dart 代码块 + Emoji 流式分片，以 `data: [DONE]` 结束；
  - `error_500` / `error_429`：返回非 2xx 状态码与 OpenAI 格式 JSON 错误体；
  - `timeout` / `read_timeout`：分别模拟首包超时与流式块间读取超时；
  - `broken_stream`：推送前半段后不发 `[DONE]` 直接 `socket.destroy()` 强制断流；
  - `bad_json`：推送合法首包后发送截断/非法 JSON 帧；
  - `utf8_split`：在中文与 4 字节 Emoji 字节中间切分 chunk 并混入 TCP 粘包与半包。

### 4. 目录结构评审修正（并列双项目拆分）
- **用户反馈**：移动端项目与 Mock SSE 服务应为两个并列独立项目，`mock_server/` 不应嵌套在 Flutter 移动端项目内部。
- **迁移与清理措施**：
  - 将 Flutter 工程全部迁移至 `<WORKSPACE>/ai_chat/`，与 `<WORKSPACE>/mock_server/` 并列；
  - 清理旧路径残留的 `.dart_tool`、`.flutter-plugins-dependencies`、`build` 以及指向旧路径的 `ios/Flutter/Generated.xcconfig`、`ios/Flutter/flutter_export_environment.sh`，并在 `ai_chat/` 下重新执行 `flutter pub get`；
  - 为 `mock_server/` 独立补齐 `package.json` 与 `.gitignore`，清理 `ai_chat/.gitignore` 中的跨目录误引用。

---

## 三、阶段验收结果

- `flutter analyze --no-pub`：零告警、零错误（修复了 `AiStreamDelta.done` 的 `prefer_initializing_formals` 提示）。
- `flutter test --no-pub`：11 项状态机与生命周期单元测试全部通过。
- Mock SSE 服务实测：通过 `curl` 逐一验证 `/health`、正常流、`error_500`、`timeout`（exit 28）、`broken_stream`（exit 18 异常断流）、`bad_json`、`utf8_split` 全部符合预期。
