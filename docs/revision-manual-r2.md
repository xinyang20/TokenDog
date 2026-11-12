# TokenDog 第二轮修订参考手册（R2）

本手册写给执行修订的 agent。项目负责人不希望由审阅方逐项排查，而是由执行方根据本手册自行调查、判断、修复和优化。本手册只给出问题现象、已知线索、参考实现位置、必须遵守的约束和验收标准，具体根因由执行方查明并在 [协作消息](agent-messages.md) 中报告。

基线：`88f7b09`。上一轮方案见 [R1 修订方案](revision-plan-r1.md)，验收记录见 [R1 验收记录](revision-r1-verification.md)。

## 1. 项目负责人的反馈

项目负责人试用最新版本后的结论（按原意整理）：

1. 界面仍然不好看，远不如 Token Tracker 的现代化设计，整体风格像很古老的系统软件。
2. 部分功能仍不完整。
3. Cursor 额度直接读取不到，而其他工具（Token Tracker、CodexBar、tokscale）都能读到。
4. Codex 额度一直显示「数据陈旧」。
5. 官方已经没有 Spark 模型的限额了，界面上还有 Spark 进度条。额度条数应与官方保持一致，不应写死。
6. 窗口判断很混乱，Codex 显示的窗口还是很久之前的。

第 3–6 条是确定的缺陷。第 1、2 条需要执行方对照参考项目自行找出差距。

## 2. 本轮新增授权

项目负责人在本轮单独授权了两项做法，[AGENTS.md](../AGENTS.md) 已同步。除这两项和既有的 Devin 例外外，其余采集边界不变。

### 2.1 Cursor 额度：读取本机 Cursor 登录令牌

- 做法与 tokscale（`references/tokscale/crates/tokscale-cli/src/commands/usage/cursor.rs`）一致：从 Cursor 桌面端的 `state.vscdb` 读取登录 JWT，读不到时再读 macOS 钥匙串中的 `cursor-access-token`。
- 只允许向 `api2.cursor.sh` 发送以下三个只读请求：
  - `aiserver.v1.DashboardService/GetCurrentPeriodUsage`（IDE 套餐当期用量）
  - `aiserver.v1.DashboardService/GetPlanInfo`（套餐信息）
  - `aiserver.v1.DashboardService/GetSandUsageStatus`（Grok Bot 周用量池）
- 首次取得的访问令牌存入 TokenDog 的本机加密凭据库。有效期间直接读库，过期或收到 HTTP 401 时重新读取本机登录。令牌不进入日志、用量账本和导出，也不写回 Cursor。
- 不调用 `oauth/token` 刷新令牌。重新读取后令牌仍然失效时，提示用户更新对应的 Cursor 登录。
- 不读取浏览器 Cookie，不使用 CodexBar 的浏览器会话导入。
- 现有的手动录入保留，作为读取失败时的备用。
- 参考：tokscale 的上述文件；CodexBar 的 `docs/cursor.md`、`Sources/CodexBarCore/Providers/Cursor/CursorStatusProbe*.swift`、`CursorSandUsage.swift`；Token Tracker 的 `test/cursor-config.test.js`、`test/cursor-limits-cache-fallback.test.js` 及其对应的 `src/lib/` 实现。三者的字段映射、套餐判断（含 X Subscription 共享周池、Other Model、Cursor Model、Grok Bot）、缓存和失败回退都要对照一遍。

### 2.2 Codex 额度：通过本机 `codex app-server` 实时读取

- 做法与 CodexBar 一致（`references/CodexBar/docs/codex.md` 第 297 行起）：启动本机 `codex -s read-only -a never app-server`，通过 JSON-RPC 调用 `account/rateLimits/read`。
- 登录由 codex 自己处理。TokenDog 不读取 `~/.codex/auth.json`，不直接调用 `chatgpt.com/backend-api/wham/usage`。
- 这是 Codex 额度的主要来源。本地会话日志中的 `rate_limits` 降为备用来源和历史来源。
- 必须处理：找不到 codex 可执行文件（ChatGPT Desktop 可能自带，也可能在 PATH 中，执行方自行确认本机位置和版本）、未登录、超时、协议版本不兼容。超时后关闭子进程的 stdin，再依次发送 SIGTERM、SIGKILL，不能留下孤儿进程（参考 CodexBar 的 `RPCChildProcessTeardownTests.swift`）。
- 只调用读取额度所需的方法，不发起会话、不发送推理请求。
- 刷新频率沿用开发计划中的额度刷新档位，不随本地 token 扫描触发。

## 3. 问题清单与调查入口

### 3.1 视觉设计：从「系统设置风格」改为现代仪表盘

现象：界面像旧式系统软件。

已知线索：

- Token Tracker 的 macOS 主窗口实际上是用 WebView 嵌入的 React + Tailwind 仪表盘（`references/TokenTracker/dashboard/`），菜单栏和灵动岛才是原生 SwiftUI（`references/TokenTracker/TokenTrackerBar/TokenTrackerBar/Views/`）。TokenDog 是纯 SwiftUI，需要把 Tailwind 的视觉效果翻译成 SwiftUI，而不是套用系统默认控件。
- 重点参考文件：
  - 页面：`dashboard/src/pages/DashboardPage.jsx`、`LimitsPage.jsx`、`SessionsPage.jsx`、`SettingsPage.jsx`
  - 组件：`dashboard/src/ui/dashboard/components/UsageOverview.jsx`、`StatsPanel.jsx`、`TrendMonitor.jsx`、`ActivityHeatmap.jsx`、`UsageLimitsPanel.jsx`、`SessionPerformance.jsx`、`ProviderIcon.jsx`
  - 原生：`TokenTrackerBar/Views/SummaryCardsView.swift`、`UsageLimitBar.swift`、`UsageLimitsView.swift`、`UsageTrendChart.swift`、`ActivityHeatmapView.swift`、`DynamicIslandView.swift`、`SharedComponents.swift`
  - 颜色、圆角、间距、字号以 Tailwind 配置和组件中实际使用的类名为准，执行方自行提取。
- TokenDog 现有设计规范在 `App/Main/Design/Theme.swift`，可以重写。

调查要求：

1. 先逐页对照 Token Tracker 与 TokenDog 的同类页面，列出差距（布局、层次、留白、卡片、字体、颜色、图表、空状态、交互反馈、动效）。
2. 找出 TokenDog 中让界面显得陈旧的具体写法，例如系统默认的 `Form`、`GroupBox`、分组 `List`、`Table` 样式，满屏分隔线，控件堆叠，默认蓝色强调色，缺少数字层级等。
3. 重写 `Theme.swift`，再按新规范重做主窗口各页、额度页、设置窗口、菜单栏面板和灵动岛。

要求：

- 侧边栏、卡片、指标数字、图表、进度条、标签、按钮使用统一的组件，不在各页面各写一套。
- 大数字使用 K/M/B 缩写并悬停显示完整值（R1 已确认）。
- 浅色和深色模式都要好看。
- 不引入 Web 技术栈，不复制 Token Tracker 的代码或图标资源（许可证另行核对）；只借鉴视觉风格。

### 3.2 Codex 额度：陈旧、Spark 写死、窗口过旧

现象：一直显示「数据陈旧」；官方已取消 Spark 限额，界面仍有 Spark 进度条；显示的窗口是很久之前的。

已知线索（执行方需自行核实）：

- `Sources/TokenDogCore/CodexLog.swift` 第 236–247 行从每条 `rate_limits` 中取 `limit_id`，缺失时回退为 `"codex"`，并对 `primary`、`secondary` 两个槽位各生成一条窗口观测。
- `Sources/TokenDogCore/Ledger.swift` 第 161–165 行按 `(source_root, limit_id, slot)` 分组取各自最新的一条观测。只要某个 `limit_id` 曾经出现过，它就会永远显示，哪怕官方早已不再返回。这很可能就是 Spark 进度条和旧窗口的来源。
- `App/Main/QuotaView.swift` 第 96 行的陈旧判断是：任一行的观测时间超过阈值，或重置时间已过。本地日志只有在使用 Codex 时才更新，所以基本总是陈旧。
- `App/Main/QuotaCenter.swift` 中有 `local-unverified:` 范围、手动范围和来源切换逻辑，需要确认它们没有让旧范围的窗口混进当前显示。
- 本地日志中的 `primary`/`secondary` 只是槽位，不是固定的「5 小时 / 每周」。窗口含义应以 `window_minutes` 和官方名称为准。

修复方向：

1. 接入第 2.2 节的 `codex app-server` 实时来源，以官方当次返回的窗口集合为准：返回几条就显示几条，名称、窗口长度、重置时间都用官方值。官方不再返回的窗口（如 Spark）立即从当前显示中消失，只保留在历史中。
2. 本地日志作为备用时，同样只显示最近一次快照中出现的窗口集合，不能把不同时间、不同 `limit_id` 的最新值拼在一起。执行方需要先查清本地日志中多个 `limit_id` 是同一次快照中一起出现，还是分散在不同事件中，再决定「最近一次快照」如何界定。
3. 重置时间已过的窗口不能继续显示旧百分比。应显示「已重置，等待新数据」，或在实时来源可用时直接刷新。
4. 「陈旧」只表示「实时来源失败、正在显示保留的旧值」，并注明观测时间。不能因为本地日志很久没更新就一直标为陈旧。
5. 代码中不得出现 Spark 等具体模型限额的写死条目、写死条数或写死名称。

### 3.3 Cursor 额度

现象：Cursor 额度读取不到。原因已查明：此前 AGENTS.md 禁止读取客户端凭据，TokenDog 只有手动录入（`App/Main/QuotaView.swift` 的 `CursorQuotaForm`）。现已按第 2.1 节授权。

要求：

- 自动读取当期套餐用量、套餐信息、Grok Bot 周池，按官方返回决定显示哪些池和几条进度条，不写死。
- Cursor Model、Other Model、Grok Bot、X Subscription 共享周池的映射要对照三个参考项目核对，有分歧时在消息中说明取舍依据。
- 自动读取的结果进入现有订阅窗口账本，与手动录入区分来源。
- 本地 Cursor 用量目前依赖 tokscale 生成的 `~/.config/tokscale/cursor-cache`。执行方评估这条路径是否可靠（tokscale 没运行时缓存会过期），在消息中给出结论；如需改动读取方式，先提出方案，不擅自扩大授权范围。

### 3.4 所有平台的窗口判断规则

Codex 的问题很可能在其他平台也存在。请按以下统一规则检查 Codex、Cursor、Devin、OpenCode Go、GLM、DeepSeek、X Subscription 的额度显示和订阅窗口账本：

1. 当前显示的窗口集合 = 该来源最近一次成功读取返回的集合。历史中出现过、当前未返回的窗口不显示在当前视图。
2. 窗口的名称、长度、单位、上限、重置时间以官方返回为准，代码中不写死条数和名称。官方只给百分比时，绝对上限显示为未知。
3. 重置时间已过时，旧的百分比不得当作当前值显示。
4. 读取失败时保留上次成功结果，明确标注「保留的旧值」和原始观测时间。
5. 不同账户、不同来源目录、不同范围的窗口不得混在一起。
6. 每条规则都要有合成数据测试。

### 3.5 功能完整性自查

项目负责人认为部分功能不完整，但没有逐项列出。请执行方自行完成：

1. 对照 [开发计划](development-plan.md)、[R1 修订方案](revision-plan-r1.md) 的验收标准，逐项列出「已完成 / 部分完成 / 未完成」。
2. 对照 Token Tracker、Token Monitor、CodexBar 的同类功能（总览、趋势、用量墙、项目、会话、模型、额度、菜单栏、灵动岛、设置），列出 TokenDog 缺少的、且属于开发计划范围内的功能。不在开发计划范围内的功能只列出，不实现。
3. 按对项目负责人日常使用的影响排序后修复。
4. 实际运行应用，用真实界面逐页操作一遍，找出点不动、没反应、显示错误、空白、卡顿的地方。

## 4. 约束

- 遵守 [AGENTS.md](../AGENTS.md)。本轮新增的两项授权以第 2 节为准，不得推广到其他平台。
- 不新增参考仓库，不把 `references/` 作为依赖。
- 本机真实数据只读。截图、测试样本使用合成数据或演示模式。日志和截图中不得出现令牌、请求头、账户标识。
- 每次提交只包含同一目的的文件，提交信息用中文描述改动本身，不写 agent 署名。
- 遇到需要项目负责人决定的事项，先参考已有产品给出建议，再以是/否问题写入协作消息，不提开放式问题。不确定时先做不依赖该决定的部分。

## 5. 验收标准

1. Codex 额度：实时来源可用时，显示的窗口条数、名称、重置时间与官方当次返回一致；界面上不再出现 Spark；没有已过期的窗口；实时来源可用时不显示「数据陈旧」。
2. Cursor 额度：本机已登录 Cursor 时无需手动录入即可显示额度；令牌过期、未登录、网络失败分别有明确提示；访问令牌仅可保存在 TokenDog 自己的加密凭据库中，日志不得记录令牌。
3. 第 3.4 节的六条规则全部有合成数据测试并通过。
4. 视觉：提交主窗口各页、额度页、菜单栏面板、灵动岛在浅色和深色模式下的演示数据截图，并附与 Token Tracker 同类页面的对照说明。
5. 功能自查：第 3.5 节的清单写入验收记录，列明每项的处理结果。
6. 现有测试全部通过，新增测试覆盖本轮修复的每个缺陷。
7. 性能不低于 R1 验收记录中的首屏和内存水平。

## 6. 汇报方式

完成后在 [协作消息](agent-messages.md) 末尾追加一条消息，至少包含：

1. 第 1 节每条反馈的根因、修复提交和验证方式。
2. 第 3.5 节自查清单的结论。
3. 已测与待测分开列出：需要真实账户、真实设备或长时间运行才能确认的事项单独列出。
4. 需要项目负责人决定的事项，以是/否问题列出并附建议。

验收细节写入 `docs/revision-r2-verification.md`。
