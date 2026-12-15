# 阶段 05：聊天页面 UI、联调体验优化与 Mock 服务增强

- **来源会话**：主开发会话（阶段 4 + 联调修复 + Mock 增强）
- **日期**：2026-12-15

---

## 一、UI 层核心实现

1. **消息气泡（[message_bubble.dart](../../ai_chat/lib/presentation/widgets/message_bubble.dart)）**：
   - 用户消息右对齐主色气泡、AI 消息左对齐卡片气泡，限制最大宽度（84%，上限 640px）防溢出，外层包裹 `RepaintBoundary`。
   - 集成 `flutter_markdown_plus` 渲染 Markdown，完整区分 `pending`（正在思考...）、`streaming`（逐字 + 生成中...）、`completed`、`stopped`（保留内容 + 已停止生成）、`failed`（错误分类标题 + 原因 + 重试按钮）。
2. **智能自动滚动（[message_list_view.dart](../../ai_chat/lib/presentation/widgets/message_list_view.dart)、[scroll_to_bottom_button.dart](../../ai_chat/lib/presentation/widgets/scroll_to_bottom_button.dart)）**：
   - 维护底部吸附态 `_isAtBottom`（阈值 `52px`）；忽略嵌套代码块横向滚动；仅在用户主动上滑离开底部时解除吸附并在右下角展示「回到底部」按钮；全程校验 `mounted` 与 `ScrollController.hasClients`。
3. **底部自适应输入栏（[chat_input_bar.dart](../../ai_chat/lib/presentation/widgets/chat_input_bar.dart)）**：
   - 适配底部 `SafeArea`，多行 1~5 行自适应限高 `120px`；空输入禁用「发送」，生成中切换为红色「停止」。
4. **页面组装与网络调试配置**：
   - [chat_page.dart](../../ai_chat/lib/presentation/pages/chat_page.dart) 混入 `WidgetsBindingObserver` 实现切后台主动刷盘；
   - [main/AndroidManifest.xml](../../ai_chat/android/app/src/main/AndroidManifest.xml) 补充 `INTERNET` 权限，[debug/AndroidManifest.xml](../../ai_chat/android/app/src/debug/AndroidManifest.xml) 仅在 Debug 下放开明文 HTTP；[Info.plist](../../ai_chat/ios/Runner/Info.plist) 配置 `NSAllowsLocalNetworking = true` 与本地网络权限说明。

---

## 二、真机与模拟器联调发现的 6 项问题及修复

联调后共定位并修复了以下 6 个具体体验问题：

| 编号 | 问题描述 | 根因与修复方案 |
| --- | --- | --- |
| 1 | Mock SSE 模式下设置页仍显示 API Key 输入框 | 在 [settings_bottom_sheet.dart](../../ai_chat/lib/presentation/widgets/settings_bottom_sheet.dart) 中改为仅 `_mode == AiProviderMode.openAiCompatible` 时渲染 API Key 输入框 |
| 2 | 本地 Mock SSE 默认 Model 与服务名未对齐 | 客户端 [ai_provider_config.dart](../../ai_chat/lib/core/config/ai_provider_config.dart) 与服务端 [server.mjs](../../mock_server/server.mjs) 统一默认模型为 `ai-chat-mock-sse` |
| 3 | OpenAI 兼容接口预填了默认地址 | 移除 OpenAI 兼容模式预填默认值，未配置时全部保持空白 |
| 4 | 切换数据源配置时，已保存的配置被恢复默认或清空 | 将单组存储重构为分模式独立存储模型 `AiProviderSettings`（[secure_config_storage.dart](../../ai_chat/lib/core/storage/secure_config_storage.dart) 分 `mock` / `openai` 独立键名持久化并兼容旧键迁移）；设置弹窗内维护两份草稿，切换模式与保存后均完整回显 |
| 5 | 点击发送后软键盘未收起 | 在 [chat_input_bar.dart](../../ai_chat/lib/presentation/widgets/chat_input_bar.dart) 发送入口立即调用 `FocusManager.instance.primaryFocus?.unfocus()` |
| 6 | 重启 App 后长列表未滑到最底部 | 根因是 `ListView.builder` 对变高 Markdown 气泡首帧估算 `maxScrollExtent` 偏小导致单次 `jumpTo` 落点偏上；改为多帧稳定校准 `_scheduleJumpToBottom(settle: true)` 并加 `_isProgrammaticScrolling` 保护，重启后精准停在最底部 |

---

## 三、Mock 服务联调体验增强

1. **启动自动输出局域网 `LAN Base URL`**：在 [mock_server/server.mjs](../../mock_server/server.mjs) 中使用 `node:os` 探测非虚拟隧道（过滤 `utun`/`awdl`/`docker` 等）的私有 IPv4 地址，启动即打印 `Local / iOS`、`Android Emulator` 与 `LAN Base URL`，方便真机直接复制配置。
2. **端口占用友好提示**：联调中遇到旧 `node server.mjs` 进程占用 `8787` 端口触发 `EADDRINUSE` 未捕获堆栈；补充 `server.on('error')` 捕获并输出排查与换端口命令。

---

## 四、最终测试验证

- 新增 [chat_page_widget_test.dart](../../ai_chat/test/presentation/chat_page_widget_test.dart)（4 项端到端 Widget 测试），覆盖空输入禁用/发送收起键盘/停止保留内容、失败重试、24 轮变高 Markdown 冷启动精准滚底 + 上滑回底、设置页分模式隐藏/无默认值/切换回显。
- `flutter analyze --no-pub`：零告警、零错误。
- `flutter test --no-pub`：**40/40** 全量通过。
