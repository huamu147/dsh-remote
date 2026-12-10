# Flutter iOS 构建说明

## 本地构建（需要 Mac）

```bash
# 1. 安装 Flutter SDK
brew install --cask flutter

# 2. 安装依赖
flutter pub get

# 3. 安装 iOS Pods
cd ios && pod install && cd ..

# 4. 构建 IPA（开发签名）
flutter build ipa \
  --release \
  --export-options-plist=ios/ExportOptions.plist \
  --build-name=1.0.0 \
  --build-number=1

# 5. IPA 输出位置
# build/ios/ipa/dsh_remote.ipa
```

## 云构建（GitHub Actions）

推送代码到 GitHub 后，GitHub Actions 自动编译 IPA：
- 工作流文件：`.github/workflows/build-ipa.yml`
- Runner：`macos-latest`
- Flutter：3.24.0 stable
- 产物：`build/ios/ipa/*.ipa`

## 签名配置

编辑 `ios/ExportOptions.plist`，替换 `YOUR_TEAM_ID` 为你的 Apple Developer Team ID。

| 签名方式 | method 值 | 说明 |
|---|---|---|
| 开发签名 | `development` | 免费账号，7天过期 |
| Ad-hoc | `ad-hoc` | 指定设备 UDID |
| App Store | `app-store` | 上架 |
| 企业分发 | `enterprise` | 内部分发 |

## iOS 权限

| 权限 | 用途 |
|---|---|
| Camera | 扫描二维码 |
| Local Network | 连接电脑 WebSocket |
| Bonjour | 局域网发现 |

## 架构

```
┌─────────────┐     WebSocket      ┌─────────────┐
│  iOS App     │ ◄──────────────►  │  电脑端服务  │
│  (Flutter)   │   JSON 消息流      │  (Python)   │
│              │                    │             │
│ - QR Scanner │   ws://ip:8080     │ - dsh_server│
│ - Chat UI    │                    │ - CLI 输入   │
│ - 消息同步   │                    │ - 广播      │
└─────────────┘                    └─────────────┘
```

## 协议

| type | 方向 | 说明 |
|---|---|---|
| `pair` | iOS → PC | 配对请求 |
| `pair_ack` | PC → iOS | 配对确认 |
| `message` | iOS → PC | 用户消息 |
| `task` | PC → iOS | 推送消息 |
| `tasks` | PC → iOS | 任务列表 |
| `select_task` | iOS → PC | 切换任务 |
| `ping`/`pong` | 双向 | 心跳 |
| `error` | PC → iOS | 错误信息 |
