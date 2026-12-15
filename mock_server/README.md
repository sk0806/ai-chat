# 本地 Mock SSE 服务说明

基于 Node.js 原生 `node:http` 实现，零外部依赖，兼容 OpenAI Chat Completions SSE 协议（`POST /v1/chat/completions`），默认模型名为 `ai-chat-mock-sse`。

## 一、启动方式

在 `mock_server` 目录下执行：

```bash
cd mock_server
npm start
# 或直接运行
node server.mjs
```

启动后终端会自动输出所有可用访问地址（含自动探测的局域网 IPv4）：

```text
[MockSSE] Listening on http://0.0.0.0:8787
[MockSSE] Local / iOS Base URL:       http://127.0.0.1:8787/v1
[MockSSE] Android Emulator Base URL:  http://10.0.2.2:8787/v1
[MockSSE] LAN Base URL (en0):         http://192.168.x.x:8787/v1
[MockSSE] Chat Completions Endpoint:  POST /v1/chat/completions
[MockSSE] Health check:               GET  http://127.0.0.1:8787/health
```

### 可选环境变量

| 环境变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PORT` | `8787` | 监听端口（端口被占用时可切换，如 `PORT=8788 npm start`） |
| `HOST` | `0.0.0.0` | 监听地址，默认监听全部网卡以支持模拟器与真机访问 |
| `MOCK_CHUNK_DELAY_MS` | `45` | 正常流式回复相邻 chunk 的推送间隔（毫秒） |
| `MOCK_TIMEOUT_HOLD_MS` | `120000` | `timeout` / `read_timeout` 场景挂起时长（毫秒） |

---

## 二、各端设备连接指南

### 1. 模拟器连接

| 运行环境 | App 配置页 `Base URL` | 说明 |
| --- | --- | --- |
| **iOS 模拟器** | `http://127.0.0.1:8787/v1` | App 默认值，开箱即用 |
| **Android 模拟器** | `http://10.0.2.2:8787/v1` | 可在 App 设置面板点击 `Android 模拟器 10.0.2.2` 快捷芯片填充 |

### 2. Android 真机连接

#### 方式 A：USB 数据线 + `adb reverse`（推荐，最稳定）

无需关心局域网隔离或电脑防火墙，直接通过 USB 端口转发访问本机服务：

1. 用 USB 连接 Android 手机并开启「USB 调试」，确认设备已识别：
   ```bash
   adb devices
   ```
2. 执行反向端口转发，将手机上的 `8787` 端口映射到开发机 `8787` 端口：
   ```bash
   adb reverse tcp:8787 tcp:8787
   ```
   > 拔插数据线或重启手机后需重新执行该命令；如需解除映射，可执行 `adb reverse --remove tcp:8787`。
3. 在 App 右上角「接口配置 → 本地 Mock SSE」中保持 `Base URL` 为：
   ```text
   http://127.0.0.1:8787/v1
   ```
4. 移动端 `Debug` 构建已在 `android/app/src/debug/AndroidManifest.xml` 开启 `usesCleartextTraffic="true"`，可直接发起明文 HTTP 调试请求（`Release` 构建仍保持禁用明文 HTTP）。

#### 方式 B：局域网 Wi-Fi 直连

1. 确保 Android 真机与运行 `mock_server` 的开发机连接在**同一局域网 Wi-Fi** 下（部分公司/公共 Wi-Fi 开启了 AP 隔离会拦截局域网互访，此时请改用方式 A）。
2. 从 Mock 服务启动日志复制 `LAN Base URL`，例如 `http://192.168.x.x:8787/v1`。
3. 若开发机为 macOS 且开启了系统防火墙，请在「系统设置 → 网络 → 防火墙」允许 `node` 接收传入连接，或先在手机浏览器打开 `http://192.168.x.x:8787/health` 验证连通性。
4. 在 App 右上角「接口配置 → 本地 Mock SSE」中填入上述 `LAN Base URL` 并保存即可。

### 3. iOS 真机连接

iOS 真机默认使用 **局域网 Wi-Fi 直连**：

1. 确保 iPhone / iPad 与开发机处于**同一局域网 Wi-Fi**（无 AP 隔离）。
2. 从 Mock 服务启动日志复制 `LAN Base URL`，例如 `http://192.168.x.x:8787/v1`。
3. 工程已在 `ai_chat/ios/Runner/Info.plist` 中配置：
   - `NSAppTransportSecurity -> NSAllowsLocalNetworking = true`（仅对局域网放行明文 HTTP 调试，公网接口仍强制 HTTPS）；
   - `NSLocalNetworkUsageDescription`（本地网络权限说明）。
4. 首次在 iOS 真机发起请求时，系统会弹出「允许查找并连接到本地网络上的设备」提示，点击**允许**即可正常流式通信（若误点拒绝，可在 iOS「设置 → 隐私与安全性 → 本地网络」中重新开启）。
5. 可先在 iPhone Safari 访问 `http://192.168.x.x:8787/health` 确认能返回 `{"status":"ok",...}`，再将 `http://192.168.x.x:8787/v1` 填入 App 的 `Base URL` 配置。

---

## 三、触发词与验收场景

在请求体 `messages` 最后一条 `user` 消息中包含以下关键词（不区分大小写）即可触发对应场景：

| 触发词 | 模拟场景 | 预期行为 |
| --- | --- | --- |
| *(任意其他文本)* | 正常长文本流式输出 | 返回中英文 + Markdown + 代码块 + Emoji 流式 chunk，以 `data: [DONE]` 结束 |
| `error_500` | 非 2xx 服务端错误 | 返回 `HTTP 500` 及 OpenAI 格式错误 JSON |
| `error_429` | 非 2xx 限流错误 | 返回 `HTTP 429` 及 OpenAI 格式错误 JSON |
| `timeout` | 连接/首包响应超时 | 挂起不返回响应头（默认 120s），触发客户端超时异常 |
| `read_timeout` | 流式块间读取超时 | 先返回 `HTTP 200` 与首段 chunk，随后挂起不再推送数据 |
| `broken_stream` | 中途异常断流 | 正常推送前半段后，不发 `[DONE]` 直接 `socket.destroy()` 断开 TCP |
| `bad_json` | SSE 解析失败 | 推送一条正常 chunk 后发送截断/非法 JSON 帧，测试解析兜底 |
| `utf8_split` | 跨 chunk UTF-8 & 粘/半包 | 在中文与 Emoji 字节中间切分 chunk，并混入 TCP 粘包与半包 |

---

## 四、快速 `curl` 联调示例

```bash
# 0. 健康检查
curl -s http://127.0.0.1:8787/health

# 1. 正常 Markdown 流式响应
curl -N -X POST http://127.0.0.1:8787/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"ai-chat-mock-sse","stream":true,"messages":[{"role":"user","content":"介绍一下 Flutter SSE"}]}'

# 2. HTTP 500 错误
curl -i -X POST http://127.0.0.1:8787/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"ai-chat-mock-sse","stream":true,"messages":[{"role":"user","content":"error_500"}]}'

# 3. 响应超时（使用 --max-time 2 模拟客户端 2 秒超时）
curl -i --max-time 2 -X POST http://127.0.0.1:8787/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"ai-chat-mock-sse","stream":true,"messages":[{"role":"user","content":"timeout"}]}'

# 4. 异常断流
curl -N -X POST http://127.0.0.1:8787/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"ai-chat-mock-sse","stream":true,"messages":[{"role":"user","content":"broken_stream"}]}'

# 5. 非法 JSON chunk
curl -N -X POST http://127.0.0.1:8787/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"ai-chat-mock-sse","stream":true,"messages":[{"role":"user","content":"bad_json"}]}'
```
