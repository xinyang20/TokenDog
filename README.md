# TokenDog

TokenDog 是面向 Apple Silicon Mac 的本地 token 用量观察工具，支持 macOS 14 及以上版本。总览、菜单栏和灵动岛共用本地账本，可以从逐小时、逐日、逐月的用量下钻到项目、会话及单条请求。

## 本地构建

打开 `TokenDog.xcodeproj`，选择 `TokenDog` scheme 运行，或在仓库根目录执行：

```sh
xcodebuild -project TokenDog.xcodeproj -scheme TokenDog -configuration Release -derivedDataPath build/Xcode build
open build/Xcode/Build/Products/Release/TokenDog.app
```

本地构建使用临时签名及 Hardened Runtime。应用使用系统 SQLite 和随包编译的 Zstandard 解码器。图标是原创矢量绘制，附可商用的 MIT 许可。[图标源文件与授权说明](Design/AppIcon/README.md)

## 第一次使用

1. 在欢迎面板点「开始扫描」。应用逐个读取本机已有记录，扫描时可以关掉面板、切换页面和查看已导入的来源。没有记录的来源会自动关闭。在「设置 → 数据来源」可查看记录数、更换路径或重新扫描。停用来源会保留历史。
2. 在「总览」点击用量墙选中一天，或用工具栏选择时间范围以及工具、项目、模型、计费渠道。「项目」可更改归属，「会话」可展开请求详情，「模型」列出缺价原因和覆盖率。API 等价金额、订阅额度与服务商账单分别展示。人民币价目单独计价。
3. 可以在「设置 → 数据来源 → 高级核对与导入」选择 Cursor 工作区索引、官方 CSV 或 Codex 状态库。重叠的 Cursor 观测进入待核对列表。
4. 「额度」展示 Codex 本地窗口，也支持手动记录 Cursor Models、Other Models、Grok Bot 或 The X Subscription 的官方可见数值。Devin、OpenCode Go、GLM 和 DeepSeek 仅在手动配置并启用后联网。凭据存放于 macOS 钥匙串。
5. 在「额度 → 订阅窗口账本」按订阅和账期查看当前与历史窗口，核对原始上限、已用比例、同期本地用量及 API 等价值。若账户页提供了更多字段，可点「录入官方观测」补齐起止、上限和单位。
6. 在「设置 → 显示」配置菜单栏数字、灵动岛、两侧指标及关注的额度。「通用」设置账号额度的刷新间隔。已启用的本地来源由文件变化、唤醒和定时补扫更新。

## 演示与验证

```sh
open -n build/Xcode/Build/Products/Release/TokenDog.app --args -TokenDogDemo
swift test
xcodebuild -project TokenDog.xcodeproj -scheme TokenDog -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/Xcode test
```

演示模式只使用合成账本、额度和独立设置。可以追加 `-TokenDogDemoState empty`、`loading` 或 `failed` 查看对应页面。修订的验收数据、截图和仍未达到的指标见[修订验收记录](docs/revision-r1-verification.md)。产品范围及账户读取约定见[开发计划](docs/development-plan.md)。参考项目只用于本地查阅。
