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
4. 在「额度」点「立即刷新」可读取本机已登录的 Codex 和 Cursor。Codex 通过本机 app-server 获取本次返回的窗口，查询失败时可查看带时间的旧观测或所选来源的日志。Cursor 自动识别旧套餐的模型池、Grok Bot 周池，或 The X Subscription 的共享池。手动录入的 Cursor 快照可以单独查看。在「设置 → 联网额度」可关闭自动来源。Devin、OpenCode Go、GLM 和 DeepSeek 使用用户主动配置的连接，凭据保存在钥匙串。
5. 在「额度 → 订阅窗口账本」按订阅和账期查看当前与历史窗口，核对原始上限、已用比例、同期本地用量及 API 等价值。若账户页提供了更多字段，可点「录入官方观测」补齐起止、上限和单位。
6. 在「总览」点击「输出速度中位数」，可查当前筛选时段的加权速度、每分钟 token 和计时覆盖。在「会话」选择一次会话，详情列出整场会话的输出速度、每分钟 token、首 token 延迟和包含等待的观察吞吐。展开单条请求可核对来源计时。没有输出或耗时依据时，相应指标显示为「—」。
7. 在「设置 → 显示」启用灵动岛，并选择两侧指标。展开后可看已启用工具的实时活动，速度来自本地计量记录。只有进程信号时显示「已打开」，最近请求没有速度时显示活动状态。已启用来源通过文件变化、唤醒和定时补扫更新本地账本。「通用」可单独调整账户额度的刷新间隔。

## 演示与验证

```sh
open -n build/Xcode/Build/Products/Release/TokenDog.app --args -TokenDogDemo
swift test
xcodebuild -project TokenDog.xcodeproj -scheme TokenDog -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/Xcode test
```

演示模式只使用合成账本、额度和独立设置。可以追加 `-TokenDogDemoState empty`、`loading` 或 `failed` 查看对应页面。两次修订的命令结果、截图、真实账户与合成测试边界分别见 [R1 验收记录](docs/revision-r1-verification.md) 和 [R2 验收记录](docs/revision-r2-verification.md)。产品范围及账户读取约定见[开发计划](docs/development-plan.md)和[仓库规则](AGENTS.md)。
