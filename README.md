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
2. 在「总览」点击用量墙选中一天，或用工具栏筛选项目、来源与时间。「自定义」可在月历上选择起止日期。趋势图有独立时间范围，可看最近 24 小时、30 个自然日或 4–12 个自然月，点击柱子可逐级查看明细。「模型」分别显示适用的单价、能估算的金额及缺少的计量字段。点击来源卡片可筛选模型，用量墙可切换 2D 和 3D。原币估值保存在本机账本，「设置 → 价目」可选择显示币种、查看月汇率，以及开启每天自动更新公开价目。
3. 可以在「设置 → 数据来源 → 高级核对与导入」选择 Cursor 工作区索引、官方 CSV 或 Codex 状态库。重叠的 Cursor 观测进入待核对列表。
4. 在「额度」点「立即刷新」可读取本机已登录的 Codex 和 Cursor。Codex 通过本机 app-server 获取本次返回的窗口，查询失败时可查看带时间的旧观测或所选来源的日志。Cursor 自动识别旧套餐的模型池、Grok Bot 周池，或 The X Subscription 的共享池。手动录入的 Cursor 快照可以单独查看。在「设置 → 联网额度」可关闭自动来源。Devin、OpenCode Go、GLM 和 DeepSeek 使用用户主动配置的连接，凭据保存在本机应用专属的加密 SQLite 凭据库。
5. 「额度」同时显示剩余时长、具体重置时刻和最近读取时间。在「管理显示」中可隐藏整个方案或个别窗口，这个选择也适用于菜单栏和灵动岛。卡片可切换可见的周期，显示本窗口和上一窗口。点「详情」可分页查看该订阅、额度池和账户读到过的窗口。每个窗口显示平台报告的额度、同期本机 token 和有价格的 API 等价值。仅有重置时间的窗口从首次读取起统计，界面标明覆盖区间。
6. 「会话与项目」可以在「会话」和「项目」之间切换。选择项目后可打开该项目内的会话请求、查看项目用量或更改归属。会话详情可查看整场速度、TPM 和首 token 延迟。对于已启用且保存对话的本地来源，可以直接阅读消息；正文只在打开详情时读取。
7. 菜单栏和灵动岛首次启动均关闭，可在「设置 → 显示」分别开启。灵动岛展开后可看近 24 小时趋势、工具实时活动、关注额度的重置时刻和账本更新时间。只有进程信号时显示「已打开」，速度取自本地计量记录。「通用」可单独调整账户额度的刷新间隔。

## Factory Droid

在「设置 → 数据来源」启用 Factory Droid，默认读取 `~/.factory/sessions`，也可以选择迁移后的目录。CLI 和桌面端共用会话 ID。同一会话的累计快照只记增量；优先使用来源总数，否则按 tokscale 的 Droid 口径合计输入、输出、缓存读、缓存写和推理五项。分项不全时保留未知。会话详情展示原始计数，统一账本的输出包含推理。Factory 点数（FSC）独立记录。首次发现的跨日累计保留在全部用量中，日期图只纳入能归到该日的观测。

「设置 → 联网额度 → Factory Droid」支持填写个人 Factory API Key 或手动记录官方页面的读数。新制账户按服务返回的 Standard、Droid Core 池查看 5 小时、7 天和 30 天窗口；旧制账户按账期查看 Standard、Premium。Extra Usage 余额单独显示美元。窗口内可核对服务商读数和同期本地活动，只有来源明确的金额才显示。以 `custom:` 开头的模型通过自接 API 使用，其本地用量保留在账本中，并从 Factory 订阅窗口统计中排除。API 权限取决于实际账户。

## 请求分析

侧栏的「请求分析」按时间列出当前筛选范围内的计量记录。每页最多 50 条，顶部统计使用整个筛选范围。点击模型名可查看完整数值、计价依据或打开对应会话。

- 缓存命中率使用缓存读取量除以包含缓存的输入量。窗口占用使用该次上下文长度除以来源给出的模型窗口容量。按来源格式解释推理与输出的包含关系，Droid 保留两项原值。
- Codex 读取本次用量快照与实际模型窗口，DSH 使用请求路由的窗口和请求用量。Devin CLI 提供输入侧上下文时显示其读数。缺少窗口容量时保留已知长度，比例显示为「—」。
- 速度优先显示来源实测速率，其次使用输出量除以请求耗时。明细另外显示扣除首 token 等待后的速率。Codex 的回合计时标为「回合」。有同一回合的输出读数和总耗时才显示「回合均速」，其中包含等待时间。
- OpenCode 和 ZCode 的完成、失败或取消状态按本地记录显示。其他来源未报告结果时保留未知。仅有会话总量的 Devin Desktop 记录标为「会话汇总」。

## 演示与验证


```sh
open -n build/Xcode/Build/Products/Release/TokenDog.app --args -TokenDogDemo
swift test
xcodebuild -project TokenDog.xcodeproj -scheme TokenDog -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/Xcode test
```

演示模式只使用合成账本、额度和独立设置。可以追加 `-TokenDogDemoState empty`、`loading` 或 `failed` 查看对应页面。两次修订的命令结果、截图、真实账户与合成测试边界分别见 [R1 验收记录](docs/revision-r1-verification.md) 和 [R2 验收记录](docs/revision-r2-verification.md)。产品范围及账户读取约定见[开发计划](docs/development-plan.md)和[仓库规则](AGENTS.md)。

账户凭据库使用 AES-256-GCM 加密整个 SQLite 文件，密钥由本次安装生成的随机秘密和本机标识派生。随机秘密只有当前用户可读。升级后，已配置的账户可在「额度」点一次「立即刷新」迁移旧钥匙串条目。应用核对新库中的内容后移除对应旧条目。日常刷新从本机凭据库读取。Cursor 首次读取桌面端或钥匙串中的访问令牌后，会保存到同一本机加密凭据库。后续刷新和重启直接读库；令牌过期或服务返回 HTTP 401 时重新读取本机登录。需要钥匙串授权时，在额度页点「立即刷新」。
