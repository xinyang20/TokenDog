# TokenDog

TokenDog 是个人使用的 macOS token 观察工具。主窗口、菜单栏和灵动岛共用一份本地账本，可从每日用量下钻到项目、会话和具体记录。支持 macOS 14 及以上的 Apple Silicon Mac。

## 本地构建

打开 `TokenDog.xcodeproj`，选择 `TokenDog` scheme 运行。也可以在仓库根目录构建 Release：

```sh
xcodebuild -project TokenDog.xcodeproj -scheme TokenDog -configuration Release -derivedDataPath build/Xcode build
open build/Xcode/Build/Products/Release/TokenDog.app
```

本地构建使用临时签名及 Hardened Runtime。核心库使用系统 SQLite 和随包编译的 Zstandard 解码器。运行时无需安装命令行工具。

## 第一次使用

1. 在「数据来源」启用一个已有记录的工具，也可以改选文件或目录。首次读取可能需要一些时间。之后的刷新会跳过未变化的文件。停用来源后保留历史，「清除」会删除该来源的本地索引。
2. 在「用量总览」选择日期或点击用量墙，再查看项目、会话和来源。金额为按模型公开 API 价估算的等价值，缺价格、总量或时间的记录会单独标记。
3. Cursor 可读取现成用量缓存或官方 CSV。需要把会话关联到本机工作区时，在来源页单独选择 Cursor 的 `User` 目录。重叠且无法证明是同一请求的观测可在「待核对」中查看。
4. 在「订阅与额度」查看本地 Codex 窗口，或录入 Cursor / The X Subscription 官方页面的可见字段。Devin、OpenCode Go、GLM 和 DeepSeek 只有在主动提供凭据并启用后才会联网，凭据由 macOS 钥匙串保存。
5. 需要灵动岛时在来源设置或菜单栏开启。可选择两侧显示的指标，在额度页选择关注的平台。

## 验证

```sh
swift test
xcodebuild -project TokenDog.xcodeproj -scheme TokenDog -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/Xcode test
```

功能范围、数据口径与账号访问限制见 [开发计划](docs/development-plan.md)。参考仓库只用于阅读，不参与构建。
