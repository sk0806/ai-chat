# AI 协同开发与排障记录总览

本目录归档了 **Flutter AI Chat** 项目从需求拆解、技术方案评审、分阶段工程落地、联调缺陷修复到 Android 编译环境排查的完整 AI 开发记录。所有内容均从原始开发与排障会话中提取，并经过严格脱敏清洗。

## 阶段总览表

| 序号 | 阶段 / 会话类型 | 文档链接 | 核心内容与交付物 | 关键验证结果 |
| --- | --- | --- | --- | --- |
| 01 | 主开发会话 · 需求与技术方案评审 | [01-requirements-and-architecture.md](01-requirements-and-architecture.md) | 确定 `dio` + 自研 SSE 管线 + `flutter_riverpod` + `sqflite` + `flutter_secure_storage` + `flutter_markdown_plus` 技术栈；设计 MVVM 分层、5 态消息状态机及 6 大边界策略 | 方案评审通过，确认单会话 + 轻量 Markdown + 默认 Mock SSE |
| 02 | 主开发会话 · 工程骨架、状态机与目录拆分 | [02-project-scaffold-and-mock-server.md](02-project-scaffold-and-mock-server.md) | 初始化 Flutter 工程与依赖；实现 `ChatMessage` / `MessageStatus` 状态机强校验；编写零依赖 Node.js Mock SSE 服务；将 `ai_chat/` 与 `mock_server/` 迁移为并列独立项目 | `flutter analyze` 零告警；11 项状态机单测通过；7 类 Mock 触发场景 `curl` 实测通过 |
| 03 | 主开发会话 · Data 层 SSE 客户端与本地持久化 | [03-data-layer-sse-and-sqlite.md](03-data-layer-sse-and-sqlite.md) | 实现 `SseByteStreamTransformer`（流式 UTF-8 解码 + 行切分 + 帧状态机）、`OpenAiCompatibleChatApiClient`（细化异常分类与可靠取消）、`AppDatabase` / `ChatLocalDataSource` / `ChatRepositoryImpl`（含强杀重启恢复兜底） | `flutter analyze` 零告警；27 项单测通过（覆盖半包、粘包、中文/Emoji 跨包截断、真实 SQLite 强杀恢复） |
| 04 | 主开发会话 · 业务逻辑与状态管理层 | [04-viewmodel-state-and-concurrency.md](04-viewmodel-state-and-concurrency.md) | 实现 `ChatViewModel`、`ChatState`、`SettingsViewModel` 与 Riverpod Provider 组装；落地同步并发锁、`requestId` 令牌隔离、UI/磁盘双通道节流、串行落盘队列、原地重试与 `dispose` 资源释放 | `flutter analyze` 零告警；36 项单测通过（含高频 25 字仅写库 3 次节流断言与销毁防泄漏断言） |
| 05 | 主开发会话 · UI 层、联调体验优化与 Mock 增强 | [05-ui-and-ux-refinements.md](05-ui-and-ux-refinements.md) | 实现 `ChatPage`、Markdown 气泡、智能吸底 `MessageListView`、`ChatInputBar`、`SettingsBottomSheet`；修复设置弹窗分模式保留回显、Mock 隐藏 API Key、发送即收起键盘、冷启动多帧稳态滚底、Mock 启动输出局域网 Base URL 与端口占用提示 | `flutter analyze` 零告警；40 项单元与 Widget 测试全部通过 |
| 06 | 专项排查会话 · Android 编译环境排障 | [06-android-build-troubleshooting.md](06-android-build-troubleshooting.md) | 依次定位并解决 Android 构建三连阻断：Gradle Wrapper 独占锁 120s 超时、插件与子模块仓库 TLS 握手被远端中断、Android SDK Build-Tools 35.0.0 直连极慢 | 成功安装校验 Gradle 8.14 与 Build-Tools 35.0.0，配置全局阿里云镜像初始化脚本，通过 `flutter build apk --debug` 验证 |

## 脱敏清洗说明

为确保公开仓库安全与隐私合规，导出前已对全部会话记录执行以下清洗处理：

1. **本机路径脱敏**：个人主目录路径统一替换为 `~` 或 `<WORKSPACE>`。
2. **身份与证书信息脱敏**：移除个人姓名、邮箱地址、Apple 开发者签名证书名称与 Team ID。
3. **网络环境脱敏**：内网真实局域网 IP、私有服务地址与本机代理端口均泛化为 `192.168.x.x`、`127.0.0.1:<PROXY_PORT>`。
4. **凭证零残留**：全程不包含任何真实 API Key、Token 或私钥信息。
