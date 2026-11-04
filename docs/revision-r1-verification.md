# TokenDog 第一轮修订验收

2026-11-05，本地 main。验收以[审阅方案](revision-plan-r1.md)和[协作记录](agent-messages.md)中的确认项为准。截图仅使用合成数据，性能和覆盖率只报告汇总数。

## R1 · 数据、读取边界与性能

| 验收项 | 结果 | 测量口径 |
| --- | --- | --- |
| Codex 定价覆盖率 ≥95% | **93.33%，未达标** | v2 账本隔离副本共有 182,865 条事件、24,045,330,084 token，其中 22,442,001,523 token 能估价。分母包含无价目和来源信息不够完整的记录。 |
| 会话标题 | **2,610 / 3,179，82.10%** | 限定有用量记录的 Codex 会话。使用状态库提供的标题，缺标题时显示工具与时间。 |
| 已迁移账本的窗口首屏 ≤1 秒 | **0.246 / 0.194 / 0.199 秒** | 3 次独立 Release 进程，从主窗口可见到总览完成布局并再显示一帧。从 App 初始化到同一时点分别为 0.631 / 0.601 / 0.583 秒。 |
| 常驻内存 <200 MiB | **146.00 / 146.23 / 145.91 MiB** | 上述三轮空闲 30 秒后的进程 RSS。对应物理占用为 64.66 / 72.95 / 71.70 MiB。 |
| 旧账本迁移 | **3.276 秒** | 182,865 条事件的隔离副本，从 schema v2 升至 v3。迁移与首次补齐会话元数据另行测量，均在后台完成。 |

每次 GUI 测量使用一份已迁移的真实账本副本，共 182,949 条事件、24,073,456,128 token，与定价审计不是同一次采样。测量应用沿用生产主窗口，仅重定向数据根、停用合成种子、来源扫描及联网，加入帧时序和进程内存探针。以 `open -W -g -n` 启动独立进程，窗口尺寸为 1170×780。计时包含指标卡、热力图与趋势图。真实副本、测量应用及其 WAL 在验收后清理。

在定价审计样本中，`codex-auto-review` 有 17,490 条事件、1,322,995,299 token，能关联的状态库也只记录了该标记。`gpt-5.3-codex-spark` 有 280,333,262 token，未核实到独立的标准 API 公开单价。前者须有实际模型记录才能估价。后者可以在取得有效单价后补录并重算。两项已足以使本样本低于 95%。模型页显示每一项未定价的 token、占比和原因。[Codex Spark 官方说明](https://openai.com/index/introducing-gpt-5-3-codex-spark/) · [GPT-5.6 官方发布记录](https://openai.com/index/gpt-5-6/)

只读配置键为 `desktop.projectlessWorkspaceRoot`。配置缺失时保留普通项目归属。扫描文件、目录事件和已知数据库重读共用相同范围。合成测试覆盖状态库 WAL、单文件、归档、OpenCode 旧版存储及目录内不应读取的同名文件。

## R2 · 主窗口与请求表

总览从小时汇总查询用量墙、分层趋势、构成、覆盖率和最近会话。项目支持搜索、排序、归属与恢复。会话按最近活动显示，详情按页读取。模型页可查看缺价原因和手动补价。长会话验收在同一会话插入一万条合成请求，两次请求各返回 100 行，原生表格只挂载可见部分。切换筛选器、价目重算和新记录都使用同一份账本。

## R3 · 额度与桌面展示

「额度」保留各服务实际返回的单位和观测时间。设置包含数据来源、联网额度、显示、价目、通用五个标签页。菜单栏、灵动岛共用按日、7 日、30 日等区间计算的摘要。原生窗口测试覆盖固定展开窗口的大小、模拟副屏刘海安全区、透明区域点击穿透和悬停进入。真实账号凭据、实体多屏切换以及长时间睡眠唤醒未纳入这轮自动化验收。

## R4 · 演示与截图

每个页面均有浅色、深色和三种状态截图。下表链接指向本机 build 目录，PNG 不纳入版本控制。运行 Xcode 宿主测试后也可在测试结果附件中找到 R2 和 R4 图片。

| 页面 | 浅色 | 深色 | 空数据 | 加载 | 失败 |
| --- | --- | --- | --- | --- | --- |
| 总览 | [查看](../build/revision-r1/screens/light/dashboard.png) | [查看](../build/revision-r1/screens/dark/dashboard.png) | [查看](../build/revision-r1/screens/empty/dashboard.png) | [查看](../build/revision-r1/screens/loading/dashboard.png) | [查看](../build/revision-r1/screens/failed/dashboard.png) |
| 项目 | [查看](../build/revision-r1/screens/light/projects.png) | [查看](../build/revision-r1/screens/dark/projects.png) | [查看](../build/revision-r1/screens/empty/projects.png) | [查看](../build/revision-r1/screens/loading/projects.png) | [查看](../build/revision-r1/screens/failed/projects.png) |
| 会话 | [查看](../build/revision-r1/screens/light/sessions.png) | [查看](../build/revision-r1/screens/dark/sessions.png) | [查看](../build/revision-r1/screens/empty/sessions.png) | [查看](../build/revision-r1/screens/loading/sessions.png) | [查看](../build/revision-r1/screens/failed/sessions.png) |
| 模型 | [查看](../build/revision-r1/screens/light/models.png) | [查看](../build/revision-r1/screens/dark/models.png) | [查看](../build/revision-r1/screens/empty/models.png) | [查看](../build/revision-r1/screens/loading/models.png) | [查看](../build/revision-r1/screens/failed/models.png) |
| 额度 | [查看](../build/revision-r1/screens/light/quota.png) | [查看](../build/revision-r1/screens/dark/quota.png) | [查看](../build/revision-r1/screens/empty/quota.png) | [查看](../build/revision-r1/screens/loading/quota.png) | [查看](../build/revision-r1/screens/failed/quota.png) |

### 验证记录

- SwiftPM 的 51 项 Swift Testing 与 1 项 XCTest 通过；Xcode 宿主 16 项 XCTest 通过。测试记录保存在本机 [Xcode 结果包](../build/revision-r1/accepted.xcresult)。
- 通过原生文件监听写入一份合成 Codex 日志，3.031 秒后已入账，用量从 10 增至 27 token。首次扫描期间锁定来源开关，完成后六个无数据的来源均自动关闭。
- 一万请求的会话中，两次各取 100 行的 SQL 查询共 0.0032 秒，原生请求表五次滚动耗时 0.149 秒，测量时可见 18 行。
- 应用图标源自本项目绘制的猎犬和用量刻度。macOS 资产目录有十个尺寸/倍率配置，覆盖 16 至 1024 像素。应用随包附 [MIT 图标许可](../App/Main/AppIcon-LICENSE.txt)。

## 补充 · 订阅计费窗口

从「额度 → 订阅窗口账本」选择服务、周期和已结束的窗口，查看起止时间、首次与最近观测、已用百分比、原始上限、同期 token 与 API 等价金额。当前或历史窗口均按各自的实际重置时间归集。来源只给出百分比时，绝对上限显示未知；有同单位的原始量可推算时，结果标出推算依据。「录入官方观测」可补录带单位的上限、用量或余额，来源标为手动录入。

| 订阅 | 可用于窗口统计的证据 |
| --- | --- |
| Codex / ChatGPT | 在授权读取的 rollout 中按 limit ID、窗口槽位及 reset 区分周期。同一日志跨多个周期也保留每个周期的首末样本。旧文件指纹一致时仅补读额度，保留既有用量记录。 |
| Devin | 按组织连接范围记录实际返回的日、周额度与重置时间。额外余额独立列示。来源没有标出扣款去向的本地 CLI / Desktop 活动单独列出。 |
| OpenCode Go | 保存来源提供的短、周、月窗口。路由明确的本地记录可归入 Go 通道。不同模型对应的美元额度可能不同，套餐月费不能充当统一上限。[OpenCode Go 官方规则](https://opencode.ai/v2/docs/console/go/) |
| Cursor | 区分 Cursor Models 月池、Other Models 月池、Grok Bot 周池。窗口和原单位来自用户提供的官方可见字段。 |
| The X Subscription | 共享周池和预付余额分别处理。只能识别活动但缺少实际扣款证据的 Cursor 记录列为同期候选；不同池的候选量可能重叠，不能相加。[Cursor 在 X Subscription 中的计量规则](https://docs.x.ai/x-subscription/cursor-token-rate) |
| GLM | 区分国内 Coding Plan、Start Plan 和国际套餐。保留来源报告的窗口及原单位，可以补录官网明确给出的月度或其他账期。 |
| DeepSeek 官方 API | 余额按来源币种保留。余额快照本身没有订阅周期。 |

窗口查询使用半开区间。恰好等于重置时刻的请求不会归入上一窗口。无法归属到所选订阅的本地活动、缺时间的记录、无价目和无官方上限分别展示。不同账户连接使用独立范围。没有观测的周期不补造记录。

设计对照了本地 CodexBar 的 `CostUsageModels+QuotaWindows.swift` 与 `PlanUtilizationHistoryStore.swift`，实现和图形均由 TokenDog 自行编写。没有使用真实凭据发送测量请求。

### 窗口功能验收

- 用只读方式抽查本机 6 份实际 Codex rollout，6 份成功读入隔离账本。得到 9 份已测量的周窗口观测，对应 5 个不同的重置窗口。该批样本没有可测量的 5 小时窗口。临时账本已清理。
- schema v4 为 Codex 额度按授权来源分区。用量不因同一份日志先按目录、后按文件选择而重复。旧观测缺来源身份时，仅在重新读取可定位的日志后才归入对应来源。切换来源、清除 Codex 和迟到查询均有原生回归用例。
- SQLite 归档按账户隔离。手工保存以持久化成功为准，失败保留输入。旧 JSONL 可从持久化偏移补读，单个旧账户的损坏记录不阻断其他账户的已存历史。测试还覆盖了夏令时、闰年、跳月、同刻冲突及重置预测交错。
- SwiftPM 通过 66 项 Swift Testing 和 1 项 XCTest。Xcode 宿主的 30 项 XCTest 全部通过，其中新增了真实窗口切换、截图文字验证及存储失败后重试。[原生测试结果](../build/revision-r1/verified.xcresult)
- [窗口总览](../build/subscription-windows/screens/subscription-window-ledger.png) · [MCP 次数与模型 token](../build/subscription-windows/screens/subscription-window-mcp.png) · [起止未知](../build/subscription-windows/screens/subscription-window-unresolved.png) · [切换 Codex 来源后](../build/subscription-windows/screens/subscription-window-codex-root-b.png)

## 总览最终性能复测

窗口统计接入后，用 182,949 条事件、24,073,456,128 token、4,021 条旧额度快照的隔离账本复测。schema v3 升至 v4 耗时 12.3 毫秒。另从 v2 直接升级至 v4 耗时 3.199 秒，迁移与首次补扫均单独计时。

早期查询在系统默认时区下多次换算本地日期，年度墙耗时 819–848 毫秒。修复后，应用按本地日历生成每个有数据的时段边界，用索引汇总完整小时，仅对被边界切开的小时读取请求时间。复测未设置 TZ 环境变量。

| 同一套 Release 查询 | 第 1 轮 | 第 2 轮 | 第 3 轮 |
| --- | ---: | ---: | ---: |
| 打开已迁移账本至完整默认总览数据返回 | 99.6 ms | 99.7 ms | 99.9 ms |
| 含菜单栏、最近速度、来源摘要及已选 Codex 窗口的整组启动查询 | 121.7 ms | 100.0 ms | 100.8 ms |

每轮总览都返回相同的 24,581 条当期记录、199 个年度日桶、28 个趋势点。年度墙单项为 8.1–8.3 毫秒。新回归包含 UTC+05:45 的月界、夏令时的 23 小时日、重复的小时与半小时回拨。金额和请求按各自本地边界归属。

最终代码通过 69 项 Swift Testing、1 项核心 XCTest 和 30 项 macOS 宿主 XCTest。SwiftPM 与 Xcode 使用各自的测试目标。新增 Codex 文件在 3.136 秒后进入可查询账本。[最终 Xcode 结果](../build/revision-r1/series-acceptance.xcresult)

Release 为 arm64，已通过本地签名校验。应用包包含 AppIcon.icns、模型价目、原创图标 MIT 许可和 Zstandard 许可；通过 NSWorkspace 的 Finder 图标接口也取得了猎犬图案。

### 最终原生窗口

对同一份已迁移的隔离账本，在默认 30 天总览、365 天用量墙和日趋势下启动三个独立的 Release 进程。WindowServer 确认窗口无遮挡，三个区域均发布真实的非空查询结果并绘制，再取下一次 display-link 刷新为就绪点。未采集真实账本截图。

| 验收项 | 第 1 轮 | 第 2 轮 | 第 3 轮 |
| --- | ---: | ---: | ---: |
| 从窗口无遮挡至三块内容就绪 | 206.580 ms | 201.577 ms | 207.423 ms |
| 从应用初始化至同一就绪点 | 629.596 ms | 628.208 ms | 601.944 ms |
| 就绪后约 31 秒的进程 RSS | 154.234 MiB | 150.172 MiB | 150.313 MiB |
