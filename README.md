# Flutter AI Chat（移动端流式对话应用 + 独立 Mock SSE 服务）

面向 Android / iOS 的 Flutter AI 聊天页面工程，聚焦 **SSE 流式渲染、可靠中断、异常分类与原地重试、智能吸底自动滚动、SQLite 本地持久化与冷启动强杀恢复**，并配套一个零依赖的 OpenAI 兼容本地 Mock SSE 验收服务。

---

## 一、核心特性

- **SSE 字节流解析管线**：基于 `Utf8Decoder(allowMalformed: false)` + `LineSplitter` + 有状态 SSE 帧状态机，正确处理 TCP 粘包/半包、多字节中文与 4 字节 Emoji 跨 chunk 截断、心跳注释行与 `[DONE]` 终止符。
- **严谨的消息状态机**：`pending` / `streaming` / `completed` / `stopped` / `failed` 显式流转约束，`completed` 为严格终态；递增 `requestId` 令牌隔离旧流迟到回调。
- **流式双通道节流与安全落盘**：UI 帧级合并刷新（32ms）、SQLite 时间窗口批量写盘（400ms）、串行持久化队列及终态/切后台强制刷盘；App 被强杀后重启自动修正残留状态（有内容转 `stopped`，无内容转 `failed` 可一键重试）。
- **轻量 Markdown 与智能自动滚动**：支持标题、列表、代码块、引用渲染；维护吸底状态机，上滑看历史时不抢滚动条并展示「回到底部」按钮；发送即收起键盘，重启默认多帧稳定定位至最底部。
- **双模式数据源热切换**：默认本地 Mock SSE 开箱体验，支持一键切换至真实 OpenAI 兼容协议（如火山方舟），两套配置分模式独立安全持久化（iOS Keychain / Android Keystore），不硬编码 API Key。

---

## 二、环境要求

| 工具 | 推荐版本 | 说明 |
| --- | --- | --- |
| **Flutter SDK** | `>= 3.41.0` | Dart SDK `^3.11.0` |
| **Node.js** | `>= 20.0.0` | 运行零依赖 `mock_server/`（原生 `node:http`） |
| **Android 工具链** | Android Studio + SDK 35 + Build-Tools 35.0.0 | 构建 Android APK / 真机调试 |
| **iOS 工具链** | macOS + Xcode + CocoaPods | 运行 iOS 模拟器 / 真机调试 |

---

## 三、项目结构

移动端项目与本地 Mock SSE 服务作为两个并列独立子项目组织，开发记录集中归档于 `docs/ai-dev-log/`：

```text
AI Chat/
├── ai_chat/                    # Flutter 移动端项目（Android / iOS）
│   ├── lib/
│   │   ├── core/               # 配置、统一异常、Dio 客户端、SSE 解析管线、SQLite & 安全存储
│   │   ├── data/               # 本地数据源、OpenAI 兼容流式客户端、仓库实现
│   │   ├── domain/             # 不可变消息模型、状态机约束、仓库抽象
│   │   └── presentation/       # Riverpod ViewModel、聊天页面、Markdown 气泡、智能滚动列表、配置弹窗
│   ├── test/                   # 40 项单元与 Widget 测试（SSE/网络/SQLite恢复/ViewModel/UI）
│   └── README.md
├── mock_server/                # 独立本地 Mock SSE 服务（Node.js 零依赖）
│   ├── server.mjs              # OpenAI 兼容 SSE 服务与异常触发器
│   ├── package.json
│   └── README.md               # 模拟器与 Android/iOS 真机连接详解
├── docs/
│   └── ai-dev-log/             # 脱敏清洗后的完整 AI 协同开发与排障记录
│       └── README.md           # 阶段总览索引表
├── .gitignore                  # 仓库级忽略规则
└── README.md
```

---

## 四、快速启动（本地 Mock SSE + App）

### 1. 启动本地 Mock SSE 服务

```bash
cd mock_server
npm start
```

默认监听 `0.0.0.0:8787`，终端会自动打印本机、Android 模拟器及局域网真机 `Base URL`：

- iOS 模拟器：`http://127.0.0.1:8787/v1`（App 默认）
- Android 模拟器：`http://10.0.2.2:8787/v1`
- Android 真机（推荐 USB 转发）：执行 `adb reverse tcp:8787 tcp:8787` 后使用 `http://127.0.0.1:8787/v1`
- Android / iOS 真机（局域网直连）：使用终端输出的 `LAN Base URL`（如 `http://192.168.x.x:8787/v1`）

> 详细真机连接与防火墙/权限排障见 [mock_server/README.md](mock_server/README.md)。

### 2. 运行 Flutter 移动端 App

```bash
cd ai_chat
flutter pub get
flutter run
```

### 3. 运行静态检查与全量测试

```bash
cd ai_chat
flutter analyze
flutter test
```

---

## 五、切换真实接口（OpenAI 兼容协议 / 火山方舟）

项目**严禁在源码中硬编码 API Key**，提供以下两种安全接入方式：

### 方式 1：App 内「接口配置」弹窗（推荐）

1. 点击页面右上角配置图标，切换到 **「OpenAI 兼容接口」**。
2. 分别填入：
   - **Base URL**：例如火山方舟 `https://ark.cn-beijing.volces.com/api/v3`（兼容是否带末尾 `/` 或 `/chat/completions`）
   - **Model / Endpoint ID**：如推理接入点 ID `ep-xxxxxxxx` 或模型名
   - **API Key**：对应接口密钥（加密保存于系统 Keychain / Keystore）
3. 点击「保存配置」即刻生效；后续切回「本地 Mock SSE」不会清空已保存的 OpenAI 配置。

### 方式 2：启动参数 `--dart-define` / `--dart-define-from-file`

直接通过命令行参数注入默认真实接口配置：

```bash
cd ai_chat
flutter run \
  --dart-define=AI_PROVIDER_MODE=openai_compatible \
  --dart-define=AI_BASE_URL=https://ark.cn-beijing.volces.com/api/v3 \
  --dart-define=AI_MODEL=ep-your-endpoint-id \
  --dart-define=AI_API_KEY=your-api-key
```

或创建本地 `.env.json`（已加入 `.gitignore`，不会被提交）：

```json
{
  "AI_PROVIDER_MODE": "openai_compatible",
  "AI_BASE_URL": "https://ark.cn-beijing.volces.com/api/v3",
  "AI_MODEL": "ep-your-endpoint-id",
  "AI_API_KEY": "your-api-key"
}
```

然后执行：

```bash
cd ai_chat
flutter run --dart-define-from-file=.env.json
```

---

## 六、测试触发词验收指南

在本地 Mock SSE 模式下，直接在聊天输入框发送包含以下关键词的消息即可逐项验收全部核心与边界能力：

| 验收项 | 输入触发词 | 预期结果 |
| --- | --- | --- |
| **正常流式 + Markdown** | `介绍一下 Flutter SSE` | 逐字流式渲染标题、列表、代码块、Emoji；键盘发送即收起；处于底部时自动跟随滚动 |
| **生成中停止** | 发送任意长文本后立即点「停止」 | 按钮由红色「停止」恢复为「发送」；底层 HTTP 流立刻断开；保留已输出文本并弱提示「已停止生成」 |
| **HTTP 非 2xx 错误** | `error_500` 或 `error_429` | 气泡转为 `failed`，展示「服务异常（HTTP 500/429）」与服务端报错文案，点击「重试」原地恢复 |
| **连接/首包超时** | `timeout` | 等待超过 `readTimeout` 后转为 `failed`（响应超时），支持原地重试 |
| **流式块间读取超时** | `read_timeout` | 先输出首段文本进入 `streaming`，随后超时转为 `failed` 并保留已输出前段文本 |
| **中途异常断流** | `broken_stream` | 输出前半段后服务端强制断连，气泡保留已有文本并提示「网络异常」与重试入口 |
| **SSE 解析失败** | `bad_json` | 首包正常后遇到非法 JSON chunk，捕获为「数据解析失败」不崩溃，支持重试 |
| **跨包 UTF-8 & 粘/半包** | `utf8_split` | 服务端故意在中文/Emoji 字节中间切分并粘包发送，客户端零乱码完整还原 |
| **智能自动滚动** | 长文本流式输出期间手动上滑 | 立即停止自动跟滚、不抢滚动条，右下角出现「回到底部」按钮；点击后滑回底部并恢复吸附 |
| **强杀重启恢复** | 生成中途强杀进程后重新打开 App | 历史消息完整恢复且默认滚至最底部；强杀前已有内容的流式气泡修正为「已停止生成」，无内容气泡修正为「生成意外中断」并可重试 |

---

## 七、AI 开发与排障记录

本项目从需求拆解、架构评审、分阶段开发、真机联调修复到 Android 编译环境排查的完整脱敏记录均归档于 [docs/ai-dev-log/README.md](docs/ai-dev-log/README.md)。
