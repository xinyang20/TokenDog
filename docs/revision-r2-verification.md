# TokenDog 第二轮修订验收

2026-11-05，Apple Silicon macOS。对照审计基线 `88f7b09`、[六项反馈与验收条件](revision-manual-r2.md)及[开发计划](development-plan.md)。下文区分真实服务返回、隔离账本测量与合成用例。图中数据均为演示数据。

## 六项反馈的复核

| 反馈 | 查明的原因 | 修复与验证 |
| --- | --- | --- |
| 1. 界面接近旧式设置页 | 侧栏、数据卡、筛选和设置都使用相似的系统控件和文字层级，数值与操作不容易区分。窄侧栏还会折行。 | 重新设计五页和桌面入口，保留对大表有用的原生分页和行选择。对比八个界面的两种外观，在真实原生窗口点击导航和选择明细。见下方截图。 |
| 2. 功能不完整 | 期间汇总和单请求已有速度，打开一个会话后仍缺整场速度、计时覆盖和包含等待的吞吐。灵动岛使用区间摘要，无法判断任务正在运行还是仅打开了客户端。部分已有 provider 的记录也没有进入相应价目或订阅渠道。 | 补齐整场会话统计、本地进程与任务状态、实时计量和渠道估值。另修正菜单里仅一个小时点时趋势不可见的问题。分项结果见后文。 |
| 3. Cursor 额度读不到 | 旧版只支持录入页面可见值。本地用量缓存存放的是历史活动，无法提供当期账户额度。 | 按本轮授权只读 Cursor 登录令牌并查询三个指定 RPC。本机旧套餐读到 Cursor Models、Other Models、Grok Bot 三池，三个重置时间均在之后，三个请求均成功。共享周池用合成响应验证。 |
| 4. Codex 一直陈旧 | 旧实现只读随使用产生的日志，且把任一行的年龄或重置当成整张卡片陈旧。 | 以本机 app-server 查询为主。刷新失败时才标注保留值与原始观测时间，未登录、超时、缺可执行文件及协议异常分别提示。菜单和灵动岛同步处理保留值。 |
| 5. 仍显示 Spark 条 | 当前查询原来按 `(来源目录, limit_id, slot)` 各自取最新值，使已撤销的限额永久留在当前集合。主要根因在查询口径。 | 官方每次成功响应完整替换当前集合，空集合也可撤销全部。日志备用路径读取最近一个完整 `rate_limits` 事件。旧窗口只供历史查询。本机官方返回一条窗口，名称、期限、重置与解码输出逐字段一致，没有 Spark。 |
| 6. 很久以前的窗口仍当作当前 | 旧查询混合多次观测。按日期分类也无法判断某一池是否已从服务端撤下，缺起始或重置时间时尤其容易显示错。 | 先对照来源、账户和最新集合，再比较重置边界。重置到点即隐藏百分比。同名且无重置日期的独立观测按观测时间区分。来源切换、未登录、请求迟到、明确返回空集均有针对性用例。 |

## 当前额度与历史窗口

Codex 使用 `codex -s read-only -a never app-server`，完成 JSON-RPC 握手后只查询 `account/rateLimits/read`。本机可执行版本为 `0.166.0`，桌面内置版本为 `0.166.0-alpha.6`。本次官方读取为 **1 条有效窗口**，条数、名称和重置逐项核对。取消和超时使用会派生子进程并忽略 SIGTERM 的合成 CLI，验证关闭管道和清理整个进程组。[协议文档](https://developers.openai.com/codex/app-server/)

本机抽查 112 份 rollout，其中 97 份为压缩文件。3,689 个含额度的事件中，1,108 个带一个槽位，2,581 个带两个。共两个 `limit_id`，仅一份文件出现两个 ID。本批样本没有同一时间戳返回多个 ID 的情况。一个事件是备用快照的最小可信边界。旧账本按所选来源重新提取这部分信息，已有用量不重复累加。RPC 不返回账号标识，归档会分开保存独立观测，明确登出后轮换范围。同一配置目录静默换号时无法根据此 RPC 证明账户连续，历史中的百分比不跨观测推导绝对额度。

| 统一规则 | 行为及复核入口 |
| --- | --- |
| 最新成功集合 | 删除一项、返回零、返回空集合、部分接口失败分开处理。见 `CodexLiveQuotaTests`、`CursorQuotaTests`、`LiveQuotaAndActivityTests` 和 `SessionPerformanceTests.latestCollectionCanBeExplicitlyEmpty`。 |
| 名称、额度、单位和期限 | 按服务返回的名称、计量类型、时长、上下限与重置展示。仅有比例时绝对上限未知。GLM 同周期的模型、MCP 次数和不同单位分开。见 `SubscriptionWindowTests` 和 `SubscriptionUsageTests`。 |
| 重置时刻 | 当前读数过期即显示“已重置，等待新数据”。同期本地用量按左闭右开区间统计，恰在重置点的事件进入下一期。历史详情保留原始观测。见 `LiveQuotaAndActivityTests` 和 `SubscriptionUsageTests`。 |
| 失败和保留 | 已确认同一来源时标注旧值和原时间。登录失效、账户不匹配、字段缺失、额度为零分别处理。自动 Cursor 与主动录入使用各自的快照。见 `CursorQuotaTests`、`RecoveryStateTests` 和 `LiveQuotaAndActivityTests`。 |
| 账户及来源隔离 | Cursor 令牌只在内存使用，以本机匿名范围隔离账号。手动记录、Codex 日志目录、RPC 和各凭据连接分开存储。见 `SubscriptionWindowStorageTests`、`SubscriptionWindowViewTests`、`CodexLiveQuotaTests`。 |
| 可复现性 | 账户相关自动化使用合成响应和临时账本。测试覆盖当前/历史筛选、切换模式、落在已过期窗口的观测、修订重置及跨范围写入。 |

### 各服务的口径和实测边界

| 服务 | 已验证的边界 |
| --- | --- |
| Cursor 旧套餐 / The X Subscription | 真实旧套餐三池。`GetCurrentPeriodUsage` 与 `GetPlanInfo` 识别 IDE 用量和方案，`GetSandUsageStatus` 提供 Bot 及统一池数据。明确属于统一周池的 Sand 值优先，同一返回的重置时间配对，预付余额单列。合成 X 场景覆盖旧月轨仍报 0、无权益、试用及缺字段。 |
| Codex / ChatGPT | 真实 RPC 只读、日志样本、动态窗口、切换来源和超时清理。5 小时、周、其他时长分别展示。官方只提供比例时不换算成 token。 |
| OpenCode Go | 按响应返回的窗口、周期、比例与重置读取。验证 90 分钟滚动、仅有边界的 120 分钟及名为 weekly 的 14 天窗口，也覆盖空集、未知结构和接口错误。DSH 明确记录 `opencode-go` 的请求计入该渠道的同期活动。真实账号额度待验。 |
| Devin | 使用已授权的组织只读 GET 与手动凭据。验证日/周/月和带配对重置等证据的命名窗口、隐藏额度、无订阅与余额。单独的折扣百分比不入账。Devin CLI 本地 token 可计算。真实账户额度、本机缺样本的 Devin Desktop 活动待验。 |
| GLM | 国内 Coding Plan、Start Plan 与国际方案分开。积分、token、MCP 次数保持原单位和对应周期。国内/国际接口真实账号待验。 |
| DeepSeek 官方 API | 账户接口提供按币种的余额，本地计量提供实际 token 和 API 估算。测试覆盖合法空余额列表、零和解析错误。余额不产生周/月订阅上限。真实账户余额待验。 |

Cursor 参考实现有分歧。tokscale 对明确标记 `isUnified` 的 Sand 周池使用服务给出的比例。Token Tracker 在某些路径按两条月轨平均推算。CodexBar 另有网页用量入口。本项目以授权响应中能确认的池和期限为准，缺字段时保留未知。`~/.config/tokscale/cursor-cache` 仍由外部程序更新，覆盖到最后一次生成时间。历史明细可用官方 CSV 补充。当前额度与这份缓存独立。无需增加新的账户访问权限。

## 速度与灵动岛

- 总览的「输出速度中位数」可展开核对当前筛选时段的加权输出速度、按请求时长计算的 TPM、首 token 延迟和计时覆盖。选择模型后可核对该模型。在「会话」选中一行即可看到整场会话的对应指标，来源直接报告的速度另列。总览或列表筛选期间的数值可与整场值不同。
- 两条合成请求各输出 200 token，耗时分别为 1 和 9 秒，合计 1,000 token。验证输出为 **40 tok/s、6,000 TPM**。加入缺耗时记录后，速度样本仍为 2。多个会话独立。有效的零输出保留为零。
- 「观察吞吐」包含等待。会话开始时刻可核实时从该时刻计算。缺开始时刻时以首次输出为基线。一个会话只有一条输出且缺开始时间时显示未知。OpenCode、ZCode、Devin CLI 记录请求开始时间时，以有效耗时还原完成时刻，避免把刚结束的长请求当成旧活动。
- 灵动岛只观察已启用的来源。仅发现进程时显示“已打开”。Codex、DSH 的任务标记可显示开始或结束。最近 45 秒有多次可相减计量时显示近期输出吞吐。只有单条有耗时记录时显示“最近请求”速度。缺来源输出时没有逐 token 流速可显示。已收到开始标记、超过 45 秒仍在运行且没有后续记录时显示“等待更新”。
- 本机测试创建独立的无联网临时 `zcode` 进程。原生监视器识别“已打开”，收到合成计量后显示“最近请求 42 tok/s”，真实进程退出后自动回到待机。另在浅、深色展开岛验证演示用的 48 tok/s。真实商业客户端逐个运行、不同屏幕长期切换另列待验。[进程测试结果](../build/revision-r2/harness-process3.xcresult)

## 定价复核

同一隔离账本有 204,899 条记录、26,597,841,472 个已知 token。新版可按适用日期、币种及输入/输出/缓存条件估价的总量为 23,440,588,131。下表的分母是有 token 计数的用量。每个平台的实际账单与 API 等价金额分别展示。

| 工具 | 可估价 token | 已知 token | 覆盖率 |
| --- | ---: | ---: | ---: |
| Codex | 22,814,692,834 | 24,425,191,403 | **93.4064%** |
| Cursor | 211,830,565 | 1,441,544,644 | 14.6947% |
| DSH | 371,975,305 | 372,432,026 | 99.8774% |
| OpenCode | 38,616,149 | 38,629,785 | 99.9647% |
| ZCode | 3,473,278 | 3,473,278 | 100% |
| Devin CLI | 0 | 316,570,336 | 0% |

**Codex ≥95% 未达到。** 在 184,580 条 Codex 记录里，`codex-auto-review` 的 17,593 条、1,330,165,307 token 缺实际模型，`gpt-5.3-codex-spark` 的 3,669 条、280,333,262 token 缺可核实的标准 API 价格。两项合计恰为全部未计价的 1,610,498,569 token。R1 的 93.33% 来自另一时点的账本，不能将差值解释为补价收益。[OpenAI API 价目](https://developers.openai.com/api/docs/pricing)

DSH 的 1,672 条、154,531,892 token 明确记录 OpenCode Go 渠道。按 DeepSeek 和渠道价格的适用条件补价。Cursor 的 Claude 与 Grok 4.5/4.6 及满足上下文条件的部分 4.7 有可验证的价格。单是 Grok Bot 路由就有 991,837,413 token 缺实际模型。另有 61 条 Grok 4.7 共 225,430,172 token 无法还原单次是否越过阈值。Devin CLI 的 1,360 条 Claude 记录有 1,323 条缓存写入时长未知，37 条缺写入数及独立总量。模型页可检查缺价原因。[DeepSeek](https://api-docs.deepseek.com/quick_start/pricing/) · [OpenCode Go](https://opencode.ai/v2/docs/console/go/) · [Cursor Claude](https://cursor.com/docs/models/claude-opus-5-5) · [Cursor Grok 4.7](https://cursor.com/docs/models/grok-4-7) · [Anthropic 缓存计价](https://platform.claude.com/docs/en/about-claude/pricing)

## 原生界面对照与交互

用 `88f7b09` 生成八个界面的浅深色基线，再用相同的演示数据与窗口尺寸生成修订截图。以下对应 Token Tracker 的 `DashboardPage`、`SessionsPage`、`LimitsPage`、`SettingsPage`、`ActivityHeatmap`、`TrendMonitor`、`UsageLimitBar` 及原生 `DynamicIslandView`。只参考布局、图表层次和交互，图形、配色实现与原生组件在本仓库内编写。[浅色基线](../build/revision-r2/review/montage-baseline-light.png) · [深色基线](../build/revision-r2/review/montage-baseline-dark.png)

| 界面 | 具体差距与改动 | 浅色 | 深色 |
| --- | --- | --- | --- |
| 总览 | 参考页有清晰的主数字和第二层指标。总览现以总量为首要指标，年度墙与趋势各自成组，按期间和指标下钻。大数悬停可看完整值。 | [总览](../build/revision-r2/screens/light/dashboard.png) | [总览](../build/revision-r2/screens/dark/dashboard.png) |
| 项目 | 项目规模、总消耗和可估金额区分层次。保留表格行选择、搜索、归属修正和返回。 | [项目](../build/revision-r2/screens/light/projects.png) | [项目](../build/revision-r2/screens/dark/projects.png) |
| 会话 | 参考页在会话内呈现请求性能。列表增加输出速度，详情增加整场指标和覆盖数。原生请求表按 100 行分页。 | [会话](../build/revision-r2/screens/light/sessions.png) | [会话](../build/revision-r2/screens/dark/sessions.png) |
| 模型 | 模型排名、定价覆盖和缺价原因可一起对照，按渠道定价的记录能显示对应估值状态。 | [模型](../build/revision-r2/screens/light/models.png) | [模型](../build/revision-r2/screens/dark/models.png) |
| 额度 | 参考页按方案分组。每张卡独立显示来源、实际读到的池、比例、重置和失败原因，窗口账本独立下钻。 | [额度](../build/revision-r2/screens/light/quota.png) | [额度](../build/revision-r2/screens/dark/quota.png) |
| 设置 | 五类设置统一导航、按钮和卡片，数据源和账户开关分开。 | [设置](../build/revision-r2/screens/light/settings.png) | [设置](../build/revision-r2/screens/dark/settings.png) |
| 菜单栏 | 今日 token、估值、短期趋势和关注额度分层。单小时观测以数据点展示。 | [菜单](../build/revision-r2/screens/light/menu.png) | [菜单](../build/revision-r2/screens/dark/menu.png) |
| 灵动岛 | 展开区呈现期间总量、额度和当前工具活动。收起时可将“速度”放在任意一侧。实体进程状态及计量分别测试。 | [灵动岛](../build/revision-r2/screens/light/island.png) | [灵动岛](../build/revision-r2/screens/dark/island.png) |

`Theme` 的明暗两套语义颜色统一卡片、侧栏、图表和额度条。页面使用 24 pt 内边距、16 pt 组间距、15 pt 卡片圆角，指标数字使用等宽数字。界面测试在原生窗口点击五页侧栏，通过表格选择项目和会话，确认详情出现速度并能返回。两种外观还实际展开岛面板检查指标。原生运行期间修正了窄侧栏标题折行和菜单趋势单点不可见。截图、操作和测试程序在本机可复查。[原生导航结果](../build/revision-r2/visual-nav4.xcresult)

## 功能完整性清单

状态依据本轮和已记录的前轮验收。对真实服务或硬件尚未测到的项目标为部分完成。R1 旧报告中的数据只用于追溯。[首次本地测量](local-verification.md) · [R1 验收及边界](revision-r1-verification.md)

| 计划项 | 结果 | 已验证的功能或剩余条件 |
| --- | --- | --- |
| M0 技术选型、WAL、压缩与界面探针 | 部分完成 | 工程采用系统 SQLite、Zstandard、SwiftUI、AppKit、Swift Charts。已有运行中 WAL、压缩日志与真实规模首屏证据。实体外接屏与跨应用全屏仍待验。 |
| M1 口径和本地账本 | 已完成 | 结构化读入、去重、清除来源、源库只读、缺字段/真实零、schema 迁移和测试用敏感标记隔离有回归。实际 token、API 等价与账户额度分开。 |
| M2 本地读取与对账 | 部分完成 | Codex、DSH、OpenCode、Devin CLI、Cursor 缓存和 ZCode 有本机样本。Devin Desktop 的 `acp-events` 仅合成验证。Cursor 缓存依赖外部更新，CSV 重叠记录可核对。Codex 状态库差额保留为差异。 |
| M3 总览、墙、趋势及项目下钻 | 已完成 | 年墙、小时/日/月趋势、工具/项目/模型/渠道筛选、热力图选日、趋势选时、项目 → 会话 → 请求和 API 估算有实现及测试。图表、费用、计数可回到同一本地账本。 |
| M3.5 速度、价目与灵动岛 | 已完成核心功能 | 请求、整场会话与所选期间的口径可核对。新增长请求完成时钟、缺原生时长的观察吞吐、纯进程与近期计量区分。公开价目更新可预览与重算。各供应商都真实流式生成的覆盖仍取决于来源字段。 |
| M4 账户额度与订阅窗口 | 部分完成 | 两种真实账户链路和多组错误/退订/账户切换合成情况通过。X、Devin、Go、GLM 和 DeepSeek 尚待相应真实账户。当期账户金额与同期原始 token 分开。 |
| M5 性能与发布 | 部分完成 | 本地 Release、签名、真实规模与回归见下节。实体多屏、长时间睡眠唤醒未完成。按负责人要求只维护本地 Git，远程发布、公证和 DMG 均未实施。 |
| R1 数据与性能轮 | 部分完成 | 真实 Codex token 计价仍低于 95%。新写入事件进入账本的测试、来源切换、10,000 行请求分页和首屏均有独立记录。 |
| R1 主窗口视觉轮 | 已完成 | 主要标签用可读名称。大数缩写可看全值。五个主页面浅深截图和原生下钻可复查。 |
| R1 额度、菜单栏、灵动岛轮 | 部分完成 | 三处复用额度数据源，修复集合与重置显示。原生悬停/点击穿透/退出通知已测，实体多屏和长期运行待验。 |
| R1 错误与演示轮 | 已完成 | 加载、空数据、失败和部分读数有单独演示状态与宿主测试。早期三态截图见 R1，本轮新增修订前后浅深对照。 |

Token Monitor 的用量墙、Token Tracker 的趋势/会话性能与菜单/岛、CodexBar 的订阅窗口属于本项目范围。网页账号导入、额外私有端点、服务端团队看板、跨设备同步和非 macOS 客户端均不在本次范围。仍需真实账户、设备或长期使用的数据不影响在本机核对已有记录。

## Release 性能复核

真实账本的隔离副本共有 204,899 条事件、26,597,841,472 个已知 token。两个版本都在同一副本、同一原生探针、1170 × 780 窗口、同一筛选下运行。计时从系统报告主窗可见开始，等指标、年度墙和按来源分组的趋势实际绘制并再显示一帧为止。每轮读取 41,948 条当期记录，墙上有 201 个有用量日，趋势有 91 个分组点。停用扫描和账户读取，展示层仅使用匿名信息。首次换价另计约 9.24 秒。

| 同一账本三次独立启动 | `88f7b09` | 本轮 Release | 中位数变化 |
| --- | --- | --- | --- |
| 窗口可见到完整首屏，ms | 373.370 / 366.117 / 364.696 | 99.729 / 153.681 / 107.176 | 366.117 → **107.176** |
| App 初始化到同一帧，ms | 728.533 / 730.482 / 696.824 | 380.649 / 459.663 / 409.157 | 728.533 → **409.157** |
| 空闲约 30 秒的进程 RSS，MiB | 151.031 / 165.141 / 165.766 | 161.641 / 166.859 / 155.484 | 165.141 → **161.641** |

项目维度的 SQL 原来为各分组重复计算同一套模型排名。将排名结果物化一次后，项目查询从约 133.6 ms 降至 4.7 ms，模型分组从 41.3 ms 降至 4.2 ms。92 个项目、30 个模型和 6 个来源逐行核对，排序与内容一致。总览还改为按可见区域创建卡片。换用 Canvas 的对照没有稳定降低常驻内存，保留原生图表。

**对照手册第 5.7 项，首屏达标，内存须区分两个基准。** 本轮首屏三次均短于 R1 旧报告的 201.577–207.423 ms，RSS 三次均低于 200 MiB。同账本两版的 RSS 区间重叠，本轮中位下降 3.500 MiB。R1 原报告的 150.172–154.234 MiB 是另一批进程的读数，本轮最低 155.484 MiB，尚未重现原报告的内存区间。

复测 R1 时只在隔离副本移除 v5 的 Codex 快照表、回调 schema 至 v4，并采用相容的价目版本标记以避免额外重估。事件与分组查询表相同，首屏数据、排名和绘图计数均经对照。测量结束后已删除真实副本、WAL、实验应用与探针。

## 最终验证与复现

| 检查 | 结果与证据 |
| --- | --- |
| SwiftPM 核心库 | **92 项 Swift Testing + 1 项 XCTest** 均通过，包含与账户有关的合成响应、子进程清理、时间/单位边界、相同历史数据重算和分组查询。[核心测试日志](../build/revision-r2/accepted-core.log) |
| 原生 macOS 宿主 | **40 项 XCTest** 均通过。覆盖同名同百分比但不同单位的额度池、选项切换、会话下钻、真实 CLI 进程的退出通知、深浅色悬停面板。最后一轮日志未再出现测试删除仍打开的 SQLite 文件提示。[最终结果包](../build/revision-r2/accepted-native.xcresult) · [执行日志](../build/revision-r2/accepted-native.log) |
| 从总览打开时段速度 | 在原生窗口实际点击，并对比当前筛选账本。演示样本可见 **102 tok/s、79,294 TPM、首 token 中位数 176 ms**，425 / 431 条记录可计算输出速度。[弹层截图](../build/revision-r2/review/period-speed-popover.png) |
| Release 包 | `xcodebuild` 成功，`codesign --verify --deep --strict` 退出 0。`lipo -archs` 为 arm64，最低 macOS 14.0，Hardened Runtime 与本地临时签名生效。`CFBundleIconName=AppIcon`，包内有 `AppIcon.icns`、原创图标 MIT 授权及 Zstandard 声明。[本地应用](../build/Xcode/Build/Products/Release/TokenDog.app) · [构建日志](../build/revision-r2/accepted-release.log) |

另用 Launch Services 正常打开最终签名 Release 的独立演示实例。在第 1、3、6 秒，WindowServer 均报告 1080 × 740 主窗口可见，检查后仅退出该实例。[自然启动记录](../build/revision-r2/natural-release-window.log)

可在仓库根目录运行 `swift test` 和 README 中的 Xcode 命令。检查屏幕状态时用 `-TokenDogDemo`。截图由宿主结果附件导出，文件放在本地忽略的 `build/` 中。真实账户响应、原始日志及临时私有账本均不进入 Git。

修复提交依次为 `b19ede7`（定价和渠道）、`28751a4`（Codex、快照、速度及活动）、`526ca2e`（Cursor）、`b1f9d02`（原生显示和桌面入口）、`edbfffe`（Devin 与 Go 动态周期）和 `3cedf0e`（首屏性能）。

## 待验证与负责人决定

1. 尚无真实 X Subscription、Devin、OpenCode Go、GLM 及 DeepSeek 账户额度联测证据。这些渠道分别标为合成验证，DSH 的真实 Go 路由只证明本地活动归属。
2. 未逐一驱动商业 harness 发起推理或切换账号。实体外接屏切换、跨应用全屏、长时间睡眠与唤醒、登录项跨重启仍待设备验证。
3. Codex 定价目标仍缺实际模型与公开单价。真实规模首屏已达到目标，旧报告的绝对 RSS 区间未复现。公证和对外分发保留到发布阶段。

本轮没有需要项目负责人扩大授权或决定的事项。
