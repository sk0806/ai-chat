# Flutter AI Chat（移动端流式对话应用 + 本地 Mock SSE 服务）

面向 Android / iOS 的 Flutter AI 聊天页面工程，重点解决 **SSE 字节流解析、流式渲染、可靠停止、异常分类与原地重试、智能吸底自动滚动、SQLite 持久化与强杀恢复** 等移动端核心场景，并配套零外部依赖的 OpenAI 兼容本地 Mock SSE 服务。
<img width="1080" height="2400" alt="ce66eeff128186333379935f7340f76b" src="https://github.com/user-attachments/assets/62704681-5041-457a-89a0-b694f1271161" />

---

## 一、环境要求

| 工具 / 环境 | 版本要求 | 说明 |
| --- | --- | --- |
| **Flutter SDK** | `>= 3.41.0` | 当前开发与验证版本：`Flutter 3.41.2` |
| **Dart SDK** | `^3.11.0` | 与 `ai_chat/pubspec.yaml` 中 `environment.sdk` 一致 |
| **Node.js** | `>= 20.0.0` | 运行零依赖 `mock_server/`（原生 `node:http`，无需 `npm install`） |
| **Android 运行要求** | JDK 17 + Android Studio + Android SDK（`compileSdk` / `minSdk` 随 Flutter 默认配置）+ `adb` | Debug 构建在 `android/app/src/debug/AndroidManifest.xml` 中放行明文 HTTP（仅用于连接本机 Mock SSE），Release 构建保持禁止明文 HTTP |
| **iOS 运行要求** | macOS + Xcode + CocoaPods（真机需配置 Apple 开发者签名） | `ios/Runner/Info.plist` 已配置 `NSAllowsLocalNetworking = true` 与 `NSLocalNetworkUsageDescription`，仅对局域网放行明文 HTTP 调试，公网仍强制 HTTPS |

> 若在 Android 首次构建时遇到 Gradle/JDK/Android SDK 相关问题，可参考排查文档：[docs/ai-dev-log/06-android-build-troubleshooting.md](docs/ai-dev-log/06-android-build-troubleshooting.md)。

---

## 二、快速启动（本地 Mock SSE 服务 + Flutter App）

### 方式 A：单终端一键启动（Mock SSE 后台拉起 + 运行 App）

在仓库根目录执行（退出 `flutter run` 时通过 `trap` 自动关闭 Mock 服务）：

```bash
(cd mock_server && node server.mjs) &
MOCK_PID=$!
trap 'kill $MOCK_PID 2>/dev/null || true' EXIT
cd ai_chat && flutter pub get && flutter run
```

### 方式 B：双终端分步启动（推荐，便于实时查看 Mock SSE 推送日志）

**终端 1：启动本地 Mock SSE 服务**

```bash
cd mock_server
npm start
```

服务默认监听 `0.0.0.0:8787`，启动后终端会自动打印所有可用地址（含自动探测的局域网 IPv4）：

```text
[MockSSE] Listening on http://0.0.0.0:8787
[MockSSE] Local / iOS Base URL:       http://127.0.0.1:8787/v1
[MockSSE] Android Emulator Base URL:  http://10.0.2.2:8787/v1
[MockSSE] LAN Base URL (en0):         http://192.168.x.x:8787/v1
[MockSSE] Chat Completions Endpoint:  POST /v1/chat/completions
[MockSSE] Health check:               GET  http://127.0.0.1:8787/health
```

**终端 2：安装依赖并运行 App**

```bash
cd ai_chat
flutter pub get
flutter run
```

### 各端设备连接本地 Mock SSE 服务指引

App 默认 `MOCK_SSE_BASE_URL` 为 `http://127.0.0.1:8787/v1`，不同运行环境对应的连接方式如下：

| 运行环境 | 推荐 `Base URL` | 启动 / 配置方式 |
| --- | --- | --- |
| **iOS 模拟器** | `http://127.0.0.1:8787/v1` | App 默认值，开箱即用 |
| **Android 模拟器** | `http://10.0.2.2:8787/v1` | 启动时传 `--dart-define=MOCK_SSE_BASE_URL=http://10.0.2.2:8787/v1`，或在 App 右上角「接口配置」中点击 **`Android 模拟器 10.0.2.2`** 快捷标签 |
| **Android 真机（USB 推荐）** | `http://127.0.0.1:8787/v1` | 连接 USB 后执行 `adb reverse tcp:8787 tcp:8787`，直接复用默认 `127.0.0.1`（不受 Wi-Fi 隔离与防火墙影响） |
| **Android 真机（局域网）** | `http://<开发机IP>:8787/v1` | 同 Wi-Fi 下复制终端打印的 `LAN Base URL` 填入「接口配置」，或通过 `--dart-define=MOCK_SSE_BASE_URL=...` 启动 |
| **iOS 真机（局域网）** | `http://<开发机IP>:8787/v1` | 同 Wi-Fi 下填入 `LAN Base URL`；首次请求请点击系统弹窗「允许本地网络访问」，可先用 Safari 访问 `/health` 验证连通性 |

> 更多端口环境变量、防火墙与真机排障说明见 [mock_server/README.md](mock_server/README.md)。

---

## 三、切换到真实接口（OpenAI 兼容协议）

仓库源码中**不包含任何硬编码 API Key 或真实服务密钥**，支持以下两种切换方式：

### 方式 1：命令行 `--dart-define` 启动注入

**火山方舟（Volcengine Ark）示例：**

```bash
cd ai_chat
flutter run \
  --dart-define=AI_PROVIDER_MODE=openai_compatible \
  --dart-define=AI_BASE_URL=https://ark.cn-beijing.volces.com/api/v3 \
  --dart-define=AI_MODEL=ep-your-endpoint-id \
  --dart-define=AI_API_KEY=your-api-key
```

**OpenAI 官方 / 其他兼容网关示例：**

```bash
cd ai_chat
flutter run \
  --dart-define=AI_PROVIDER_MODE=openai_compatible \
  --dart-define=AI_BASE_URL=https://api.openai.com/v1 \
  --dart-define=AI_MODEL=gpt-4o-mini \
  --dart-define=AI_API_KEY=sk-your-api-key
```

**也可使用本地 `.env.json` 文件（已列入 `.gitignore`，不会被提交）：**

```json
{
  "AI_PROVIDER_MODE": "openai_compatible",
  "AI_BASE_URL": "https://ark.cn-beijing.volces.com/api/v3",
  "AI_MODEL": "ep-your-endpoint-id",
  "AI_API_KEY": "your-api-key"
}
```

```bash
cd ai_chat
flutter run --dart-define-from-file=.env.json
```

**支持的 `--dart-define` 参数一览：**

| 参数名 | 默认值 | 说明 |
| --- | --- | --- |
| `AI_PROVIDER_MODE` | `mock_sse` | 启动模式：`mock_sse` 或 `openai_compatible` |
| `MOCK_SSE_BASE_URL` | `http://127.0.0.1:8787/v1` | 本地 Mock SSE 服务地址（Android 模拟器可设为 `http://10.0.2.2:8787/v1`） |
| `AI_BASE_URL` | `""`（空） | 真实接口 Base URL（自动兼容是否带末尾 `/` 或 `/chat/completions`） |
| `AI_MODEL` | `""`（空） | 模型名称或推理接入点 ID |
| `AI_API_KEY` | `""`（空） | 鉴权密钥，请求时自动通过 `Authorization: Bearer <key>` 注入 |

> **配置优先级说明**：若此前已在 App 内点击「保存配置」，运行期保存在本机 Keychain / Keystore 中的配置会优先于 `--dart-define` 默认值；可在 App 内随时切回或修改。

### 方式 2：App 内「接口配置」弹窗热切换

1. 点击聊天页右上角「接口配置」按钮，选择 **「OpenAI 兼容接口」**。
2. 填写 `Base URL`、`Model / Endpoint ID` 与 `API Key`。
3. 点击「保存配置」即刻生效；两套模式配置按独立命名空间保存，切回「本地 Mock SSE」不会清空已填写的 OpenAI 配置。

---

## 四、项目目录结构与核心设计说明

### 1. 目录结构

```text
AI Chat/
├── ai_chat/                                  # Flutter 移动端应用（MVVM + 分层架构）
│   ├── lib/
│   │   ├── main.dart                         # 应用入口（ProviderScope）
│   │   ├── app.dart                          # Material 3 主题与根路由
│   │   ├── core/
│   │   │   ├── config/ai_provider_config.dart # 双模式配置模型（Mock / OpenAI 兼容）
│   │   │   ├── error/
│   │   │   │   ├── chat_error_type.dart      # 错误类型枚举与持久化结构 ChatErrorInfo
│   │   │   │   └── chat_exception.dart       # 统一业务异常 ChatException
│   │   │   ├── network/dio_client.dart       # Dio 实例工厂（动态注入请求配置）
│   │   │   ├── sse/
│   │   │   │   ├── sse_event.dart            # 标准 SSE 事件帧模型
│   │   │   │   └── sse_transformer.dart      # 字节流 -> UTF-8 -> 行切分 -> SSE 帧状态机
│   │   │   └── storage/
│   │   │       ├── app_database.dart         # SQLite 建表、索引与连接生命周期管理
│   │   │       └── secure_config_storage.dart # Keychain/Keystore 分模式安全配置存储
│   │   ├── domain/
│   │   │   ├── models/
│   │   │   │   ├── message_role.dart         # system / user / assistant
│   │   │   │   ├── message_status.dart       # 5 态消息状态机与合法流转断言
│   │   │   │   ├── chat_message.dart         # 不可变消息领域模型与状态迁移方法
│   │   │   │   └── ai_stream_delta.dart      # 协议无关的流式增量事件模型
│   │   │   └── repositories/chat_repository.dart # 仓库抽象接口
│   │   ├── data/
│   │   │   ├── models/message_record.dart    # SQLite 行记录映射器
│   │   │   ├── datasources/
│   │   │   │   ├── local/chat_local_datasource.dart # SQLite CRUD 与冷启动事务恢复
│   │   │   │   └── remote/chat_api_client.dart      # OpenAI 兼容 SSE 客户端与异常映射
│   │   │   └── repositories/chat_repository_impl.dart # 上下文裁剪与双数据源协调
│   │   └── presentation/
│   │       ├── viewmodels/
│   │       │   ├── chat_providers.dart       # Riverpod 依赖注入与资源 onDispose 管理
│   │       │   ├── chat_state.dart           # 不可变页面状态与节流窗口配置
│   │       │   ├── chat_viewmodel.dart       # 发送互斥、requestId 隔离、双通道节流、重试
│   │       │   └── settings_viewmodel.dart   # 双模式接口配置状态管理
│   │       ├── pages/chat_page.dart          # 主页面与 WidgetsBindingObserver 后台刷盘
│   │       └── widgets/
│   │           ├── chat_input_bar.dart       # 1~5 行自适应输入栏、发送/停止切换、收起键盘
│   │           ├── message_list_view.dart    # 智能吸底列表与多帧冷启动回底对齐
│   │           ├── message_bubble.dart       # Markdown 气泡、状态标识与失败重试入口
│   │           ├── scroll_to_bottom_button.dart # 悬浮回底按钮
│   │           └── settings_bottom_sheet.dart   # 数据源配置与真机/模拟器快捷填充面板
│   ├── test/                                 # 单元与 Widget 自动化测试（46 项）
│   │   ├── core/sse_transformer_test.dart
│   │   ├── data/chat_api_client_test.dart
│   │   ├── data/chat_repository_test.dart
│   │   ├── domain/chat_message_state_machine_test.dart
│   │   └── presentation/
│   │       ├── chat_viewmodel_test.dart
│   │       └── chat_page_widget_test.dart
│   └── README.md
├── mock_server/                              # 独立本地 Mock SSE 服务（Node.js 零依赖）
│   ├── server.mjs                            # OpenAI 兼容 SSE 端点与 7 类边界触发器
│   ├── package.json
│   └── README.md
├── docs/ai-dev-log/                          # 完整开发与排障记录
├── .gitignore
└── README.md
```

### 2. 核心消息状态机

所有 AI 消息状态迁移均封装在 `ChatMessage` 领域方法与 `MessageStatus.allowedNextStatuses` 中，越界流转直接抛出 `InvalidMessageStatusTransitionException`：

```mermaid
stateDiagram-v2
    [*] --> pending: 发送消息创建 AI 占位
    pending --> streaming: 收到首个有效 token (appendDelta)
    pending --> stopped: 首字前手动停止 (markStopped)
    pending --> failed: 首包失败/超时/强杀无内容 (markFailed)

    streaming --> streaming: 持续追加 token (appendDelta)
    streaming --> completed: 收到 [DONE] 或 finish_reason (markCompleted)
    streaming --> stopped: 生成中手动停止/强杀有内容 (markStopped)
    streaming --> failed: 断流/读取超时/SSE解析失败 (markFailed)

    failed --> pending: 原地重试 (resetForRetry, retryCount+1)
    stopped --> pending: 原地重新生成 (resetForRetry)
    completed --> [*]: 严格终态（禁止任何迁移）
```

**上下文过滤规则（`ChatMessage.isIncludedInContext`）**：
- `user` / `system`：内容非空即纳入后续请求上下文；
- `assistant`：仅 `completed` 或带有效文本的 `stopped` 纳入上下文；`failed`、`pending`、`streaming` 及空白 `stopped` 自动过滤，且仓库层默认裁剪最近 `20` 条合法消息作为上下文窗口。

### 3. 边界处理策略

| 边界场景 | 处理机制 |
| --- | --- |
| **TCP 粘包/半包 & 跨包 UTF-8** | `SseByteStreamTransformer` 按 `Utf8Decoder(allowMalformed: false)` -> `LineSplitter` -> 有状态 SSE 帧状态机处理，自动缓存跨 chunk 被截断的 3 字节中文与 4 字节 Emoji，忽略 BOM 与 `:` 心跳注释，流尾自动 flush 残留帧 |
| **连点防重与并发互斥** | `ChatViewModel` 在首个 `await` 之前置位同步锁 `_isRequestLocked` 并递增代际令牌 `_currentRequestId`；发送、重试与生成期间严格单飞互斥 |
| **停止后旧流迟到回调** | 点击「停止」立即自增 `_currentRequestId`、触发 `CancelToken.cancel()`、退订 `StreamSubscription` 并清理 `Timer`；任何迟到事件因代际不匹配被静默丢弃 |
| **高频流式渲染与磁盘 I/O 压力** | 收到首字立即切至 `streaming` 刷新 UI 并落盘；后续采用 **UI 32ms 合并窗口** + **SQLite 400ms 节流窗口** 双通道批处理；气泡外层加 `RepaintBoundary` 隔离重绘 |
| **全链路错误分类与原地重试** | 统一映射为 `network` / `connectTimeout` / `readTimeout` / `httpStatus` / `sseParse` / `emptyResponse` / `appTerminated` / `cancelled` / `unknown`；中途出错保留已输出文本；点击「重试」原地复用原消息 `id` 与 `sequence`，不生成重复用户消息 |
| **智能吸底自动滚动** | 距底 `<= 52px` 视为吸底态；用户手动上滑立即解除吸附、停止跟滚并显示「回到底部」按钮；忽略代码块横向滚动与程序性滚动事件；冷启动加载变高 Markdown 历史时采用最多 8 帧的 `addPostFrameCallback` 校准滚动至最底端 |
| **全链路资源释放** | `ChatViewModel` 销毁时释放订阅/CancelToken/Timer；`chatApiClientProvider` 与 `appDatabaseProvider` 通过 `ref.onDispose` 关闭 `Dio/HttpClient` 与 SQLite 连接；所有 `ScrollController` / `TextEditingController` / `WidgetsBindingObserver` 均在 `dispose()` 中清理 |

### 4. 持久化方案

1. **SQLite 表结构（`ai_chat.db` -> `messages` 表）**：
   - 字段包含 `id (PK)`、`role`、`content`、`status`、`error_type`、`error_message`、`error_http_status`、`error_raw_code`、`sequence`、`created_at`、`updated_at`、`retry_count`。
   - 建立复合索引 `idx_messages_order ON messages (sequence ASC, created_at ASC)`，确保同一毫秒写入的用户/AI 消息顺序严格稳定。
2. **串行写盘队列与生命周期刷盘**：
   - 所有落盘操作通过 `_persistQueue` 串行排队，保证终态（`completed`/`stopped`/`failed`）强制落盘严格排在早先节流写盘之后，杜绝乱序覆盖。
   - `ChatPage` 监听 `WidgetsBindingObserver`，在应用进入 `inactive` / `paused` / `detached` 时触发 `flushOnBackground()` 主动刷盘且不中断生成。
3. **冷启动事务级强杀恢复（`loadMessagesWithRecovery`）**：
   - 每次冷启动在单个 SQLite 事务内扫描残留的 `pending` / `streaming` 记录：
     - **已有非空文本**：修正为 `stopped`（标记 `appTerminated`）并写回数据库，重启后保留已生成内容；
     - **内容为空（或纯空白）**：修正为 `failed`（提示「上次生成意外中断，请点击重试」）并写回数据库，重启后可直接点击「重试」原地恢复。
4. **分模式安全存储（`SecureConfigStorage`）**：
   - 基于 `flutter_secure_storage`（iOS Keychain / Android Keystore），将 `mock` 与 `openai` 两套配置分键独立存储，支持旧版键位平滑迁移，切换模式不丢失参数。

---

## 五、测试与验收指引

### 1. 静态分析与自动化测试

```bash
cd ai_chat
flutter analyze --fatal-infos
flutter test
```

当前包含 **46 项**自动化测试（全部通过，静态分析 0 警告）：
- `test/core/sse_transformer_test.dart`：SSE 帧解析、心跳注释、CRLF、跨包 UTF-8 中文/Emoji、单字节极端半包、粘包与非法 UTF-8 报错。
- `test/data/chat_api_client_test.dart`：URL 规范化、Header 注入、非 2xx 错误体提取、非法 JSON、异常断流、SocketException、连接/块间超时、CancelToken 取消、空配置校验与 `close()` 资源释放。
- `test/data/chat_repository_test.dart`：SQLite CRUD、有序查询、强杀残留事务级恢复落盘与上下文窗口裁剪。
- `test/domain/chat_message_state_machine_test.dart`：5 态流转矩阵、`completed` 严格终态、禁止空完成与崩溃恢复。
- `test/presentation/chat_viewmodel_test.dart`：空输入拦截、连点并发互斥、双通道节流计数验证、停止与旧流隔离、原地重试、后台刷盘与 `dispose` 资源释放。
- `test/presentation/chat_page_widget_test.dart`：输入禁用/发送收起键盘/流式 Markdown 渲染/停止切换/500 与中途断流原地重试/清空二次确认/冷启动长列表吸底与回底按钮/强杀恢复 UI/设置弹窗双模式回显。

### 2. 端到端手动验收（触发词复现指南）

启动 `mock_server` 与 App（保持「本地 Mock SSE」模式），在聊天框发送下列触发词即可逐项验收：

| 验收项 | 输入触发词 / 操作 | 预期结果 |
| --- | --- | --- |
| **正常流式 + Markdown** | `介绍一下 Flutter SSE` | 点击发送后键盘立刻收起、输入框清空；展示「正在思考...」并切出红色「停止」按钮；逐字渲染标题/列表/代码块/Emoji，完成后恢复「发送」按钮 |
| **生成中停止** | 发送任意问题，输出数行后点「停止」 | 按钮立刻切回「发送」，服务端终端打印 `Client disconnected early (cancelled)`；气泡保留已输出内容并提示「已停止生成」 |
| **HTTP 500 / 429 错误** | `error_500` 或 `error_429` | 气泡转为 `failed`，显示「服务异常（HTTP 500/429）」及服务端报错详情与「重试」按钮；点击「重试」原地重新发起请求（不新增重复用户气泡） |
| **连接 / 首包超时** | `timeout` | 服务端挂起不返回响应头，等待超过 `readTimeout`（默认 30s）后转为 `failed`（响应超时），支持点击「重试」 |
| **流式块间读取超时** | `read_timeout` | 先输出首段提示进入 `streaming`，随后挂起超过 `readTimeout` 转为 `failed`（响应超时），保留首段文本且支持重试 |
| **中途异常断流** | `broken_stream` | 输出前半段后服务端强制 `socket.destroy()` 断连，气泡保留已有文本并提示「网络异常：服务端连接异常中断」，支持重试 |
| **SSE 解析失败** | `bad_json` | 首条正常 chunk 上屏后遇到非法 JSON，捕获为「数据解析失败」不闪退，保留前段内容且支持重试 |
| **跨包 UTF-8 & 粘/半包** | `utf8_split` | 服务端故意从中文与 Emoji 字节中间切分并粘包推送，客户端零乱码完整还原 `中文多字节字符与Emoji🚀...✅` |
| **智能自动滚动** | 长回复流式输出期间手动上滑 | 立刻停止自动拉回底部，右下角出现「回到底部 · 生成中」按钮；点击后平滑滚回底部并恢复自动跟滚 |

### 3. 杀进程重启恢复专项验收步骤

- **场景 A（流式输出中途强杀 -> 恢复为 `stopped` 保留文本）**：
  1. 发送一条普通消息（如 `介绍一下 Flutter SSE`），等待 AI 流式输出超过约 0.5 秒（触发首次落盘/节流刷盘）或先切一次后台再切回。
  2. 在生成尚未结束时，从系统多任务界面直接上滑**强杀 App 进程**（或终端执行 `adb shell am force-stop com.example.ai_chat`）。
  3. 重新启动 App：历史消息完整加载且自动滚动到最底部，刚才未完成的气泡已修正为「**已停止生成（应用上次意外关闭）**」并保留已落盘文本，不会卡死在加载转圈态。

- **场景 B（`pending` 无内容阶段强杀 -> 恢复为 `failed` 支持重试）**：
  1. 发送触发词 `timeout`，此时 AI 气泡处于「正在思考...」（无有效文本）。
  2. 立刻强杀 App 进程并重新启动 App。
  3. 重启后该气泡自动修正为 `failed`，显示「**生成意外中断** / **上次生成意外中断，请点击重试**」及「**重试**」按钮；点击「重试」即可原地重新发起生成。

---

## 六、开发与排障记录

从需求拆解、架构设计、SSE 管线与 SQLite 实现、并发状态管理到 Android 构建排查的完整记录见 [docs/ai-dev-log/README.md](docs/ai-dev-log/README.md)。
