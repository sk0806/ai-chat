# 阶段 06：Android 编译构建问题排查实录

- **来源会话**：Android 编译排查专项会话
- **日期**：2026-12-15

---

## 一、问题总览

首次在本地执行 Android Debug 构建（`assembleDebug`）时，依次遇到 3 个由网络环境与缓存锁引发的构建阻断。以下按排查顺序记录现象、根因与最终解决方案。

---

## 二、问题 1：Gradle Wrapper 独占文件锁 120 秒超时

### 报错现象
```text
Exception in thread "main" java.lang.RuntimeException: Timeout of 120000 reached waiting for exclusive access to file:
~/.gradle/wrapper/dists/gradle-8.14-all/<hash>/gradle-8.14-all.zip
    at org.gradle.wrapper.ExclusiveFileAccessManager.access(ExclusiveFileAccessManager.java:61)
Error: Gradle task assembleDebug failed with exit code 1
```

### 根因定位
- 后台残留了一个早期触发的 Gradle 进程，因直连 `services.gradle.org` 速度极慢（20 余分钟仅拉取约 37MB），持续占用锁文件 `gradle-8.14-all.zip.lck`；
- 后续新的 `assembleDebug` 任务等待同一压缩包独占锁超过 120 秒即超时退出。

### 解决步骤
1. 终止后台卡死的残留 Gradle 进程，清理目录中残留的 `.lck` 锁文件与残缺的 `.part` 文件；
2. 尝试腾讯云镜像后发现 55MB 处限速停滞，改用华为云镜像拉取完整 `gradle-8.14-all.zip`（224,116,304 字节）；
3. 核对 Gradle 官方 SHA-256 校验值（`efe9a3d147d948d7528a9887fa35abcf24ca1a43ad06439996490f77569b02d1`）完全一致；
4. 在 `ai_chat/android` 目录执行 `./gradlew --version` 完成自动解压并生成 `gradle-8.14-all.zip.ok` 校验标记，Gradle 8.14 恢复正常启动。

---

## 三、问题 2：Gradle 插件与依赖仓库 TLS 握手被远端中断

### 报错现象
```text
* Where:
Settings file '<WORKSPACE>/ai_chat/android/settings.gradle.kts' line: 20

* What went wrong:
Error resolving plugin [id: 'dev.flutter.flutter-plugin-loader', version: '1.0.0']
> Could not get resource 'https://plugins.gradle.org/m2/org/jetbrains/kotlin/.../kotlin-sam-with-receiver-2.0.21.pom'
   > Remote host terminated the handshake
```

### 根因定位
- Gradle 解析 Flutter 插件加载器（`dev.flutter.flutter-plugin-loader`）与 Kotlin DSL 依赖时，直连 `plugins.gradle.org` 触发 TLS 握手中断；
- 初次注入前置镜像后，`:sqflite_android` 等 Flutter 插件子模块的 `buildscript` 仓库仍显式声明并命中了 `dl.google.com`。

### 解决步骤
1. 在全局目录 `~/.gradle/init.d/aliyun-mirrors.gradle` 编写 Gradle 初始化镜像脚本；
2. 在仓库注册阶段（覆盖 `pluginManagement`、`buildscript` 及项目依赖）实时将 `plugins.gradle.org`、`dl.google.com`、`repo.maven.apache.org` 与 Flutter 制品源重定向至阿里云镜像（`gradle-plugin`、`google`、`public`）及 `storage.flutter-io.cn`；
3. 重新验证构建，所有 Gradle 插件与第三方依赖（含 `:sqflite_android`）全部顺畅解析。

---

## 四、问题 3：Android SDK Build-Tools 35.0.0 自动下载极慢

### 报错现象
- Gradle 依赖解析通过并进入 Android 编译阶段后，AGP 检测到本机缺少 `Android SDK Build-Tools 35.0.0`，自动尝试直连 Google 官方源下载，实际速率仅约 `18 KB/s`，导致编译长时间卡在安装阶段。

### 解决步骤
1. 中断慢速直连任务；
2. 先尝试通过本机代理（`127.0.0.1:<PROXY_PORT>`）使用 `sdkmanager` 安装，速度仍不理想；
3. 切换至腾讯云 Android SDK 镜像高速拉取（约 `5 MB/s`），完成 SHA-1 校验与解压安装至本机 SDK `build-tools/35.0.0` 目录；
4. 随后重新执行 `flutter build apk --debug` 验证出包。

---

## 五、经验沉淀与预防建议

- **首次构建较慢的常见原因**：首次构建需完成 Gradle Wrapper 拉取、Kotlin/AGP 依赖缓存与对应版本 `build-tools` / `platforms` 下载，建议提前配置 `~/.gradle/init.d/` 国内镜像或 `~/.gradle/gradle.properties` 代理。
- **遇到 `ExclusiveFileAccessManager` 超时**：优先使用 `ps` / `lsof` 检查后台残留 `gradle` 进程并清理 `.lck` / `.part`，切勿重复并发启动多个构建窗口。
- **构建产物与本机配置不入库**：`android/local.properties`、`android/.gradle/`、`build/` 仅属本机环境产物，已全部纳入仓库根目录 `.gitignore`。
