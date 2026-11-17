# TokenDog · macOS 开发计划

**第二版 · 已批准开始开发 · 2026-11-04** 本地 Git 仓库已初始化，四个参考项目已浅克隆到 `references/`，本机可用数据的结构已经过只读抽查。第一版由 Codex 起草，第二版整合了 Devin 的审阅补充和项目负责人的审核决定（见第 8 节）。以下里程碑与验收指标描述开发目标，完成情况以实际验证为准。

**开发预览进度。** 本地 Release 应用已构建，真实来源首扫、增量、线程对账及尚待验收的范围见 [本地验证记录](local-verification.md)。计时字段的核对结果已回复至 [协作留言](agent-messages.md)。

**项目定位。** TokenDog 是个人开源项目，只覆盖项目负责人实际使用的平台与工具，满足自用需求即可，不追求大而全。团队席位、多组织管理等通用产品功能不在范围内。

## 1. 首版要回答的问题

1. 今天、这周或指定期间，我用了多少 token？分别来自哪个项目、哪个工具、哪个模型？其中多少是缓存读取、缓存写入或推理输出？
2. 按同模型、同档位、调用当时有效的公开 API 价格计算，这些调用约值多少美元？其中多少用量能够定价？
3. 各平台还剩多少额度或余额，何时重置，这些信息是什么时候获取的？Cursor 的旧套餐或 The X Subscription 下，Grok Bot 的活动消耗的是哪份额度？
4. 哪一天、哪个小时用量最高？能否从用量墙直接找到贡献最大的项目，并在灵动岛看到当前活动、输出速度和关注的额度？

首版先打通 **今日总览 → 项目 → 会话 → 用量来源与计算依据** 这条路径，订阅额度另设入口。同一次调用可能来自 OpenCode、使用 GLM 模型、由 GLM Coding Plan 结算，这三个维度（工具、模型、计费渠道）都要保留。

## 2. 已完成的探索

### 2.1 参考项目

四个上游项目均按默认分支浅克隆到 `references/`，根仓库通过 `/references/` 整体忽略，参考仓库不参与构建。四个仓库的根许可证均为 MIT。若以后引入具体代码、图标或第三方组件，逐项核实许可证并保留声明。

| 参考项目 | 主要阅读位置 | 对 TokenDog 的作用 |
| --- | --- | --- |
| [Token Monitor](https://github.com/Javis603/token-monitor) 0.85.0 | `docs/providers/`、`docs/architecture.md`、`src/shared/providers/` | 功能主参考。本机用量、项目归属、API 估值与订阅额度分开处理；Devin、OpenCode Go 的额度读取方式按它的方案实现（见第 4 节）。它本身不解析大部分本地格式，token 汇总和计价交给内置的 tokscale。 |
| [tokscale](https://github.com/junhoyeo/tokscale) `b26c433`（2026-11-02） | `crates/tokscale-core/src/sessions/`（各来源解析器）、`crates/tokscale-core/src/pricing/` | 解析与计价参考。查阅 `dsh.rs`、`devin.rs`、`opencode.rs`、`codex.rs`、`cursor.rs` 等的字段语义与去重规则，以及 LiteLLM、OpenRouter、models.dev 三个公开价目源的合并方式。 |
| [Token Tracker](https://github.com/xiufengsun/TokenTracker) 1.5.5 | `DESIGN.md`、`dashboard/src/pages/DashboardPage.jsx`、`TokenTrackerBar/` 下的 Swift 视图 | 外观和可视化主参考：简洁侧栏、克制的强调色、等宽数字、活动热力图、时间范围筛选、灵动岛。 |
| [CodexBar](https://github.com/steipete/CodexBar) 0.83.1 开发版 | `docs/refresh-loop.md`、各平台说明 | 菜单栏与额度状态的补充：手动刷新、保留上次有效结果、标明数据陈旧时间、按来源减少后台工作。 |

三个参考应用的主程序都没有启用 App Sandbox，只有 WidgetKit 小组件启用（这是 WidgetKit 的强制要求）。CodexBar 主程序的 entitlements 只有 App Group 与 iCloud，Token Tracker 主程序只有 `network.client`。

### 2.2 本机只读抽查

核对方式是查看文件类型、SQLite 表和字段、JSON 字段名与计数，只记录不含身份标识的结果，没有输出对话正文。下列计数是 2026-11-04 的快照，单位分别是文件、线程、请求或消息，不能横向相加。

| 客户端 | 本机观察 | 开发时采用的读取方式与边界 |
| --- | --- | --- |
| DeepSeek Harness / DSH（含 DSH TUI） | `~/.dsh/sessions/**/session*.jsonl.zstd` 共 97 份，能看到基础、v3、v4 格式。头部有 `id/cwd`，assistant 消息有 ID、model、provider、usage。v4 样本中 45 条记录均满足 `total = input + output + cacheRead`。v4 记录有 `time` 和流式分块 `data.stream[].time/time0`。 | 流式解压，按会话与消息合并不同版本和分块更新。TUI 索引只帮助定位。`~/.dsh-tui/usage.json` 只有启动次数和时长，没有 token。 |
| OpenCode CLI / Desktop | `~/.local/share/opencode/opencode.db` 有 `project/session/message`，452 条 assistant 记录。provider 分布为 `xiaomi-token-plan-cn` 436 条、`deepseek` 16 条，没有 OpenCode Go 或 GLM 记录。每条消息有 `cost`（订阅渠道为 0）和 `time.created/completed`。 | 消息是明细粒度，step 与会话汇总只用于对账。兼容 `OPENCODE_DB`、旧 JSON 存储及 2.x 的 `session_v2/session_message`，迁移记录只计一次。`cost` 是 OpenCode 自己的计算结果，只作对照。CLI 与 Desktop 共用库时合并为 OpenCode。OpenCode Go 暂无本机样本，先用合成数据，标为「待真实样本验证」。 |
| Devin CLI | `~/.local/share/devin/cli/sessions.db`，`message_nodes.chat_message` 中 7,266 行有 `metadata.metrics`，含输入、输出、两类缓存，以及 `ttft_ms`、`total_time_ms`、`tpot_ms`、`tokens_per_sec`。 | 按会话、消息和 `metadata.generation_model` 取明细，验证消息树的分支和重试。项目取 `sessions.working_directory`。`adaptive` 是路由名，不是模型，保留用量，价格标为待定。 |
| Devin Desktop | `~/Library/Application Support/Devin/User/acp-messages/` 中的数据库只有 `user_message`、`agent_thought`、`tool_call` 三类对话内容，没有用量字段；数据库数量会变化（调研时 58 个，复查时 3 个）。本机没有 `acp-events/`。 | 照 Token Monitor 与 tokscale 的做法：只读 `acp-events/*.ndjson` 中的 `usage_update` 事件，不读 `acp-messages/`。默认云 agent 在本地没有用量记录，只能通过 Devin 账户额度看到（第 4.2 节）。同一会话同时出现在 CLI 库时以 CLI 为准。 |
| Cursor Desktop | 全局 `state.vscdb` 中抽查的 6,162 条 bubble 有输入/输出字段，但全部没有正值。52 条 composer 索引中 40 条能用工作区 ID 匹配本机目录。 | 只用来识别会话标题与项目归属。占位零值不能证明零消费。无法匹配的会话归入「未归属」。 |
| Cursor CLI 与账户用量 | `~/.cursor/chats/**/store.db` 有会话与模型元数据，未确认有可计量的 token。`~/.config/tokscale/cursor-cache/` 中已有 14,325 条事件，13,174 条有 `tokenUsage`。 | 用户选定后可离线读取已有的 tokscale 缓存，标明是第三方快照和覆盖期间，TokenDog 不启动它的同步。没有缓存或缓存陈旧时，导入用户从 Cursor 官方 Usage 页面导出的 CSV。按会话 ID 关联本地项目。 |
| ChatGPT Desktop（原 Codex） | 应用标识 `com.openai.codex`。`~/.codex/state_5.sqlite` 有 3,707 条线程，其中 3,491 条的日志需在索引路径后加 `.zst` 才能定位。一个旧会话 851 次累计快照中 428 次与前一次相同。 | 联合扫描 `sessions/` 与 `archived_sessions/`。`session_meta/turn_context` 提供目录和模型，`token_count` 提供累计量与末次量，`rate_limits` 提供额度窗口快照。`threads.tokens_used` 只用于对账。计时只有事件时间戳，速度标为「近似」。 |
| ZCode | `~/.zcode/cli/db/db.sqlite` 有 `model_usage/turn_usage/session`，85 条请求中 84 条有非零 token。`provider_id` 为 `account:bigmodel-individual-coding-plan` 或 `account:bigmodel-start-plan`。计时字段齐全：`started_at`、`first_token_at`、`completed_at`、`duration_ms`、`time_to_first_token_ms`。 | 以请求及 `attempt_index` 区分不同尝试并保留状态，turn 只作核对。本样本的缓存读已包含在输入中。已知 `provider_id` 直接映射计费渠道（GLM 国内 Coding Plan / Start Plan），未见过的取值按未知渠道处理。 |
| Claude Code（CLI 与 Claude Desktop 的 Code） | 2026-11-14 补充：`~/.claude/projects/**/*.jsonl` 共 66 份，其中 16 份为 `<会话>/subagents/` 下的子代理转录。2,694 条去重后的 assistant 消息都有 `usage`（输入、输出、缓存读、缓存写，以及 5 分钟与 1 小时写入的拆分），每条内容块各写一行，同一消息 ID 会出现占位零值和流式中间值。198 条消息被续接或分叉的会话复制到别的会话文件。入口 `entrypoint` 全部为 `claude-desktop-3p`，即 Claude Desktop 经第三方推理服务调用。 | 按消息 ID 取最完整的一行，跨文件保留最完整的读数，并归入开始时间最早的会话。子代理用量计入父会话。项目取 `cwd`，标题只取 `custom-title`/`ai-title`。`<synthetic>` 占位记录不入账。入口以 `-3p` 结尾或位于 `Claude-3p` 目录的记为「Claude 第三方推理服务」渠道，其余记为「Claude（订阅或 API 待确认）」。另按参考项目读取 `~/.config/claude/` 和 Claude Desktop 会话目录下的 `.claude/projects|transcripts`（本机补回 3 月 80 条、8–9 月 21 条），不读 `audit.jsonl`。Claude Code 默认只保留 30 天转录（`cleanupPeriodDays`），3–6 月的转录已不在本机；`~/.claude/stats-cache.json` 的 23 条按日按模型合计按模型的累计比例拆成输入和输出，6 个模型的缓存读写总量作为无日期记录导入，均不估值、不计请求数，有转录的日期不再导入。缓存写入按记录的时长分别计价，拆分缺失时按 5 分钟估算并标明；快速模式按标准价 2 倍推算并标明，美国区域推理按官方 1.1 倍计价。 |
### 2.3 计费平台：本地用量与账户数据

本地用量来自第 2.2 节的读取器。账户额度与余额只通过用户主动提供的凭据联网读取，细节见第 4 节。

| 平台 | 本地用量 | 账户额度或余额 | 明确不采用 |
| --- | --- | --- | --- |
| DeepSeek 官方 API | DSH、OpenCode 等记录中明确指向官方服务的 token 与模型，按官方模型、缓存和时段规则估值。 | 用户提供 API key，读取公开文档的 `GET https://api.deepseek.com/user/balance`：CNY/USD 总余额、赠送与充值余额。无法拆分到项目。 | `platform.deepseek.com/api/v0/...` 等网页私有接口；从浏览器读取 `userToken`。 |
| OpenCode Go | 本地消息中 provider 指向 Go 的记录。 | 用户提供 Go API key，读取官方接口 `GET https://opencode.ai/zen/go/v1/usage`：5 小时、周、月三个窗口的已用比例与重置时间。 | 浏览器 Console cookie；从 OpenCode CLI 数据库或 `auth.json` 读取已有登录凭据；用本地成本推算额度。 |
| Devin | Devin CLI 本地明细；Desktop 仅 `acp-events` 中有 `usage_update` 的会话。 | 项目负责人单独授权的 Token Monitor 方案：用户复制网页登录会话的 Bearer 值与组织 ID，TokenDog 读取日/周额度与额外余额。 | 自动读取浏览器 localStorage 或 cookie；读取 Devin CLI 的凭据文件并调用其他服务的 RPC。 |
| Cursor 与 The X Subscription | tokscale 已有缓存或官方 CSV 导出；本地 composer / workspace 索引补足项目归属。 | 没有公开额度接口。从官方页面导入用户提供的可见字段，详见第 2.4 节。 | `WorkosCursorSessionToken` cookie；本机 Cursor access token；dashboard RPC。 |
| ChatGPT 订阅 / Codex | 编码会话的实际 token。 | 本地 rollout 中的 `rate_limits` 窗口与重置时间。编码日志不覆盖普通 ChatGPT 对话。 | 读取 `~/.codex/auth.json` 中的 OAuth token 调用 `chatgpt.com` 接口。 |
| GLM 订阅 | ZCode、OpenCode 等记录中的 provider、模型和付费渠道。国内 BigModel 与国际 Z.ai 分开。 | 用户提供 API key，读取智谱官方用量查询插件使用的 `{open.bigmodel.cn 或 api.z.ai}/api/monitor/usage/quota/limit`：5 小时与周窗口、重置时间、套餐等级，仅个人版套餐。 | 从 ZCode 本地凭据库取 JWT 调用其套餐余额接口。 |
| Claude 订阅 / Claude Code | 转录中的实际 token，第三方推理服务的记录单列渠道，不计入订阅窗口。 | 项目负责人单独授权（第 4.7 节）：读取 Claude Code 自己的访问令牌，查询 5 小时、本周、按模型的周窗口和额外用量；另可使用 Claude Code 在 `~/.claude.json` 中缓存的上一次读数。 | 读取刷新令牌或调用刷新接口；Claude 网页 cookie；运行 `claude /usage`。 |
| 其他渠道（如小米 MiMo Token Plan） | 保留原始 provider，归入「其他渠道」，不丢弃用量。 | 首版不读取。 | — |

相关文档：[DeepSeek 余额接口](https://api-docs.deepseek.com/api/get-user-balance) · [DeepSeek 定价](https://api-docs.deepseek.com/quick_start/pricing/) · [OpenCode Go](https://opencode.ai/v2/docs/console/go/) · [Devin 套餐与额度](https://docs.devin.ai/admin/billing/self-serve) · [Cursor 套餐](https://cursor.com/docs/models-and-pricing) · [OpenAI API 定价](https://developers.openai.com/api/docs/pricing) · [智谱用量查询插件](https://docs.bigmodel.cn/cn/coding-plan/extension/usage-query-plugin) · [Z.ai 套餐](https://docs.z.ai/devpack/overview)

### 2.4 Cursor 三类额度与 The X Subscription

Grok Bot 活动保留产品入口，剩余额度归到实际使用的额度池。这样既能单看 Bot 活动，也能在多个产品共用一个池时只显示一份余额。

| 套餐及展示项 | 读取和展示口径 |
| --- | --- |
| 旧版 · Cursor Models | Cursor 自有模型的月度池，保留页面上的已用或剩余比例、账期与重置时间。 |
| 旧版 · Other Models | 第三方模型的独立月度池。Pro、Pro+、Ultra 有两个模型池；Hobby 等没有 Other Models 权益的套餐显示「套餐不包含」。两个池的百分比分列，不相加。[旧版套餐规则](https://cursor.com/docs/account/pricing/legacy-cursor-plans) |
| 旧版 · Grok Bot | 有相应权益时显示 Grok Bot 周额度及重置时间。试用到期与付费周额度重置使用不同标签。[Grok Bot 套餐与账务](https://cursor.com/help/grok-bot/plans) |
| The X Subscription · 共享周池 | 个人席位一份第一方用量周池，覆盖 Cursor、Grok 和有权使用的 Grok Bot。Grok Bot 可作为活动筛选项，点击额度进入同一周池。[共享额度](https://docs.x.ai/x-subscription/usage-limits) |
| The X Subscription · 预付与额外消费 | Cursor 第三方模型从首次使用起消耗预付额度；第一方用量超出周池后才消耗预付额度。月度额外消费上限独立显示。周池重置时预付余额不变。[预付与额外消费](https://docs.x.ai/x-subscription/extra-usage) |

- **导入来源。** 旧版从 Cursor Dashboard 的 Spending 与 Grok Bot 的 Usage & Billing 导入；统一订阅从 Grok Dashboard 的 Usage 与 Billing 导入。导入前预览账户范围、套餐代际、字段和日期。代际无法确认时标「待确认」，看不到余额时标「不可见」。旧版迁入新版时各自保留生效区间，不把月池百分比换成周池百分比。
- **Grok Bot 识别。** 参考 Token Monitor：会话 ID 以 `sand-subagent-` 开头，或存在正用量的 `grok-bot-*` 模型，即判为 Bot 会话，会话内其他模型（包括 Claude）一并归入。普通 Grok 模型名不足以判定。需用 Cursor 导出样本验证。Bot 页面不披露逐请求的后端模型，缺少模型证据时只保留活动和已报告消费，不估算 API 美元。
- **Auto 模式命名。** 旧版 CSV 记为 `auto`，JSON 用量事件记为 `default`，在 Cursor 来源内统一为 Cursor Auto。
- **周池不能换算 token。** 不同产品消耗周池的速率不同（[Cursor Token Rate](https://docs.x.ai/x-subscription/cursor-token-rate)），周池只显示原始百分比。

## 3. 本地技术方案

**Swift 6、SwiftUI、Swift Charts、SQLite、Xcode，最低 macOS 14，先在 Apple Silicon 验收。** 本机已有 Xcode 27.2 与 Swift 6.4.2。主窗口用 SwiftUI 导航与表格，菜单栏用 `MenuBarExtra`，灵动岛面板、窗口激活和文件选择接 AppKit。主窗口、菜单栏和灵动岛读取同一份本地汇总。

- **权限模式。** 主程序不启用 App Sandbox，使用 Hardened Runtime，与三个参考应用一致。原因：用户无需逐个授权 `~/.codex`、`~/.local/share/opencode`、`~/.zcode` 等隐藏目录，也避开只读沙盒下打开 WAL 数据库的问题。只读与最小字段约束由代码和测试保证。暂不做桌面小组件。
- **工程结构。** 读取器、账本、价目和聚合放在本地 Swift Package `TokenDogCore`，App target 只负责界面和系统集成。核心逻辑用 Swift Testing 编写测试，可在命令行用 `swift test` 运行。自有账本使用 GRDB.swift（MIT）还是系统 SQLite3，在 M0 决定。
- **读取外部数据源。** SQLite 以只读方式打开，按 schema 选择字段。正在写入的 WAL 库若无法一致读取，就把主库、`-wal`、`-shm` 一起复制到应用临时目录后读取副本，读完删除。不对来源执行迁移、checkpoint 或修复，也不把运行中的库当作 immutable。JSONL 逐行解析。Zstandard 使用随应用打包的 facebook/zstd（选用其 BSD 许可条款），同时支持 `.zst` 和 `.zstd`，不依赖本机 Homebrew。
- **隐私。** 只投影计量字段。即使来源中包含正文，也不保存、不输出对话、代码、工具输入或认证信息。用户可以停用某个来源并清除它的索引与快照。
- **凭据与联网。** 仅本地模式不联网。第 4 节列出的额度读取、以及价目更新，各自独立开关，默认关闭。汇率读取（只访问 `api.frankfurter.dev`）是例外，默认打开（[R4 手册](revision-manual-r4.md)第 13 节）。用户填写的凭据存入本机加密 SQLite，密钥由安装随机秘密和本机标识派生。首次手动迁移可读取旧钥匙串条目。凭据只发往对应平台的域名，日志与索引中不出现凭据。
- **增量处理。** 后台串行写入自有账本，各来源独立读取。文件事件只提示有变化，再按水位与主键更新。启动、唤醒或事件丢失时补扫。处理文件迁移、轮换、末行未写完、归档压缩和回填。解析版本、事件与进度在同一事务提交，可中断重跑。时间以 UTC 存储，显示时按用户时区分桶，额度另保留服务商的窗口边界。
- **历史保留。** 来源删除、轮换或压缩旧日志后，账本继续保留已入账的事件，并标记「源已不可读」。只有用户主动清除某个来源时才删除对应事件。
- **价目数据。** 仓库内维护一份带来源链接和生效日期的价目 JSON，人工核对 DeepSeek、OpenAI、智谱、小米 MiMo 等官方价格，随版本发布。优先采用官方美元价目（如 DeepSeek 英文文档、Z.ai 国际版）；显示币种按计费渠道决定：ZCode 和 DeepSeek API 渠道用人民币，其余渠道用美元；人民币渠道优先采用官方人民币价目。设置中可选默认、强制美元、强制人民币。默认选项下必须合计时换算为美元，汇率按 Frankfurter 每月 1 日之前 30 天的均值逐月固定（R4 手册第 13 节）。用户可手动点击，从公开价目源（LiteLLM 的 `model_prices_and_context_window.json`、models.dev、OpenRouter，与 tokscale 相同）获取更新；应用先显示与内置价目的差异，用户确认后才重算估值。官方人工核对的价格优先于公开价目源。官方价目不适用时，依次整条换用用户自定义价目和已拉取的公开价目，并标明所用层级。另有「每天自动更新公开价目」开关，默认关闭，只补官方和自定义都没有覆盖的模型（[R4 手册](revision-manual-r4.md)第二部分）。
- **其他功能。** 登录时启动（`SMAppService`）。首次启动自动探测已知路径，在数据来源页逐项开关。界面支持简体中文（默认）、繁体中文、英文、日文、韩文和德文，按 macOS 规则跟随系统语言，也可在设置中指定（[R5 手册](revision-manual-r5.md)第 5 节）。
- **打包。** Xcode App target 与 SwiftPM 锁定依赖，日常使用本地构建的 `.app`。在 GitHub 发布版本时再做 Developer ID 签名、公证和 DMG，没有签名条件时注明为未签名构建。只支持 Apple Silicon。
- **明确不做。** 多设备同步、Windows/Linux 与 Intel 版本、遥测上报、桌面小组件、团队席位与多组织管理、额度通知、账本导出、自动更新、Devin ACU。

## 4. 账户额度的联网读取

### 4.1 通用规则

- 只使用用户主动填写的凭据。不读取浏览器存储、cookie、各 CLI 的凭据文件，不复制或重放客户端流量，不发送推理请求。
- 只发只读 GET 请求，只发往该平台的官方域名。
- 刷新间隔：默认每 5 分钟自动刷新一次，菜单栏和额度页提供「立即刷新」，设置中可改为仅手动、15 分钟或 30 分钟。依据：Token Monitor 默认 5 分钟；CodexBar 提供手动与 1–30 分钟多档，旧版默认 5 分钟；Token Tracker 为 2 分钟。本地 token 用量变化不会触发额度刷新。
- 每次结果保存为快照：平台、账户/组织、窗口种类、已用比例或余额、单位、重置时刻、观测时间。刷新失败时保留上次有效快照及其原始观测时间。
- 401、403、429、网络错误、字段缺失、接口改版分别显示为不同状态。403 或明确的「无订阅」不等于凭据失效。
- 为每个接口保存合成的响应样例，测试中覆盖字段变化。

### 4.2 Devin（项目负责人单独授权的例外）

本节按 Token Monitor 的方案实现。它需要复制网页登录会话的请求头并调用网页使用的接口，属于 AGENTS.md 一般规则之外的单独授权，只适用于 Devin。

1. **用户操作。** 在浏览器中登录 Devin，选择组织，打开 Settings → Usage & limits。在开发者工具 Network 中找到成功的 `billing/quota/usage` 请求，复制 `Authorization` 的 Bearer 值和 `x-cog-org-id`，粘贴到 TokenDog。输入框接受带或不带 `Bearer ` 前缀的值。
2. **请求。** `GET https://app.devin.ai/api/<x-cog-org-id>/billing/quota/usage`。套餐名不在额度响应中时，可尽力读取 `GET https://app.devin.ai/api/billing/subscription`（同样的请求头），取订阅 `slug`，失败不影响额度显示。
3. **字段。** 日、周已用比例与重置时间；`hide_daily_quota` 为 `true` 时不显示日额度（如 Max 只有周额度）；`overage_balance` 或 `overage_balance_cents` 显示为额外余额（美元）。
4. **错误。** 凭据过期或被拒时提示用户重新登录并重新复制。返回 `No organizations found for auth1 user` 时提示填写内部组织 ID（`org-` 或 `org_` 开头），而不是判为过期。
5. **不做。** 不像 CodexBar 那样自动读取浏览器 localStorage；不像 Token Tracker 那样读取 Devin CLI 的 `credentials.toml` 调用 `server.codeium.com` 的 RPC。不读取 ACU，也不使用 Devin v3 API。

Devin 只显示两类数据：上面的额度（日/周比例、重置时间、额外余额）和第 2.2 节的本地用量。参考：[Token Monitor 的 Devin 说明](https://github.com/Javis603/token-monitor/blob/main/docs/providers/devin.md)

### 4.3 OpenCode Go

- **请求。** `GET https://opencode.ai/zen/go/v1/usage`，请求头 `Authorization: Bearer <用户提供的 Go API key>`。该接口由 OpenCode 上游实现（anomalyco/opencode#16513），Token Monitor、Token Tracker、CodexBar、tokscale 都使用它。
- **字段。** 只实现当前的响应结构 `usage.rolling/weekly/monthly`（`percent` + `resetsAt`），对应 5 小时滚动、周、月三个窗口，缺失的窗口保持未知。不兼容早期的 `rollingUsage/weeklyUsage/monthlyUsage` 结构，遇到无法识别的结构显示「接口改版」。
- **错误。** 401 表示 key 无效或过期；新版可能用 403 表示没有 Go 订阅，显示为「无订阅」。
- **不做。** 不读取浏览器 Console cookie，不从 OpenCode CLI 数据库或 `auth.json` 取已有登录凭据，不用本地成本除以固定金额来推算额度。

### 4.4 GLM Coding Plan

- **请求。** 用户选择地区（国内 `open.bigmodel.cn` 或国际 `api.z.ai`）并提供 API key，请求 `/api/monitor/usage/quota/limit`。这是智谱官方用量查询插件使用的接口，没有独立版本化的 REST 文档，需保留样例并检测字段变化。
- **字段。** `data.limits[]` 中的 token 窗口（5 小时、周）的已用比例与 `nextResetTime`，`TIME_LIMIT`（MCP 次数）单独显示，套餐等级取 `level` 等字段。仅支持个人版套餐。空的或无法识别的 limits 显示为「不可用」，不显示为 0%。
- **不做。** 不从 ZCode 本地凭据库读取 JWT 调用 `zcode.z.ai` 的套餐余额接口。

### 4.5 DeepSeek

`GET https://api.deepseek.com/user/balance`，用户提供 API key。显示 `is_available` 以及每种币种的总余额、赠送余额、充值余额，保留原币种。余额变化不归因到项目。

### 4.6 Cursor 与 The X Subscription

没有可用的公开接口，首版只做手动导入：官方 CSV 导出（用量明细），以及从官方页面粘贴的可见字段（额度与余额）。导入前预览，确认后只保存允许的字段，丢弃原始粘贴文本。规则见第 2.4 节。

### 4.7 Claude Code（项目负责人单独授权的例外）

参考 Token Monitor、Token Tracker 和 CodexBar 的 OAuth 方案，只保留读取额度所需的最小部分。

- **开关。** 「设置 → 联网额度」中的 Claude Code 自动读取默认关闭，开启后才会读取钥匙串和联网。
- **凭据。** 从钥匙串 `Claude Code-credentials` 读取 `claudeAiOauth`，只取访问令牌、过期时间、`subscriptionType` 和 `rateLimitTier`，刷新令牌不提取、不保存。访问令牌存入 TokenDog 加密凭据库复用，过期或返回 401 时重新读取钥匙串；钥匙串里仍是同一个被拒的令牌时提示用户在 Claude Code 中重新登录。后台刷新不弹钥匙串授权，只有点「立即刷新」时才会出现系统对话框。
- **请求。** `GET https://api.anthropic.com/api/oauth/usage`，请求头为 `Authorization: Bearer`、`anthropic-beta: oauth-2025-04-20` 和 `User-Agent: TokenDog`，不跟随重定向。不加 `cedar_ember` 参数，也不冒充 Claude Code 的 User-Agent，因此不读取重置券。
- **字段。** `five_hour`、`seven_day`、`seven_day_opus`、`seven_day_sonnet` 的 `utilization` 与 `resets_at`，`limits[]` 中按模型的 `weekly_scoped` 周窗口，`extra_usage` 启用时的已用额和月上限（按最小货币单位换算）。套餐名由 `subscriptionType`/`rateLimitTier` 或 `~/.claude.json` 的 `organizationType` 得出，例如 Claude Pro、Claude Max 20x。卡片不显示邮箱，账户与组织 UUID 只用于生成本机作用域。
- **Claude Code 的缓存。** `~/.claude.json` 的 `cachedUsageUtilization` 与当前 `oauthAccount.accountUuid` 一致时可用。三分钟内的缓存直接使用，不发请求；联网读取失败时显示缓存并保留原观测时间和失败原因。
- **错误。** 未登录、登录过期、需要钥匙串授权、钥匙串拒绝、403（例如 API key 或 setup-token 登录）、429、网络错误和字段改版分别显示。

## 5. 用量账本、项目和美元估算

| 记录 | 粒度与必要字段 | 核对方式 |
| --- | --- | --- |
| 来源与观测 | 来源类型、读取器版本、可访问区间、观测时间、字段完整性、客户端类型、最近错误 | 区分本机原始日志、第三方缓存、官方导出、联网快照。每个数字都能查看来源和时间。 |
| 用量事件 | 一次请求或已确认的增量：原生请求/尝试/会话标识、时间、模型、客户端、计费渠道、输入/输出及缓存细项，保留可空字段和原始语义 | 会话累计、账号汇总与请求明细各有粒度。缺少可靠明细时可以显示会话总量，但不虚构时间、模型拆分或逐轮数据。 |
| 计费渠道 | 渠道 ID、来源中的原始 provider 值、映射依据 | 已知 provider 值（如 ZCode 的 `account:bigmodel-*`、OpenCode 的 `deepseek`）直接映射；未知值保留原文，归入「其他渠道」。 |
| 请求计时 | 请求标识、开始、首 token、完成或来源直接报告的耗时、计时来源 | 计数与耗时必须来自同一请求。原生指标与推算值分列。缺少计时只影响速度统计，不影响用量入账。 |
| 项目与会话 | 稳定的本地项目 ID，工作目录或 workspace 映射，会话父子关系与归属依据 | 优先使用来源的项目 ID 或目录所在的 Git 根，其次工作区映射，否则进「未归属」。用户可手动合并或改名项目。 |
| 额度与余额 | 平台、套餐代际与生效区间、账户、额度池、单位、窗口、已用比例、余额、重置时刻、观测时间 | 同一池可关联多个产品入口，只计一次。保存历次快照。余额、额外消费上限、套餐费与 token 各自汇总，不相加。 |
| 价目与估算 | 来源链接、提供方、模型/版本、币种、计价单位、生效区间、缓存读写与特殊时段、价目版本 | 按事件发生时适用的价目计算，按原币保存计算明细。显示时按渠道币种和月度汇率换算，换算在查询时进行，不写回账本。 |

**去重规则。** 有原生事件 ID 时，在来源账户范围内按请求、尝试和会话取唯一记录。同一消息的流式修订只更新这一条。Codex 的累计量要识别重复快照、计数重置、fork 继承的前缀和子代理。同一轮可能有多次真实请求，不能只凭 turn ID 去重。跨来源只有可靠 ID 或经验证的一对一映射才合并；只是时间或模型相近时保留两份观测，指定一个来源参与汇总，其余列为待核对。Cursor CSV 没有稳定事件 ID 时，按账户和明确的覆盖区间整体替换同源快照，不直接追加重叠的导出。对账应能复现「各项目之和 + 未归属 = 同一筛选下的总量」。

**价格规则。** 先为每种格式确认输入是否已包含缓存、输出是否已包含推理，再转换为互不重叠的计价分项。公式为 `API 等价美元 = Σ(该档位可计价数量 × 每百万 token 美元单价 / 1,000,000)`。验收例：100 万输入中 20 万为缓存命中，另有 10 万输出，未命中输入、缓存读取、输出的单价分别为 1、0.1、2 美元/百万，结果应为 `0.8 × 1 + 0.2 × 0.1 + 0.1 × 2 = 1.02 美元`。历史别名、长上下文、价格生效日、时段和地区都会影响估值。缺模型、缺缓存拆分或缺适用价目时标为「无法完整估算」。显示已定价 token 占总量已知 token 的比例，并单独列出总量未知的记录数。订阅月费和实际扣费单独展示，不与估值相加。

**估值默认档（2026-11-15 补充）。** 来源未记录缓存写入时长时，按价目的默认时长计价，即最低的缓存创建单价，并在价目层级注明，不再因此标为无法估算。Devin 模型名的推理强度后缀不参与价目匹配。Cursor 的 Grok 4.7 汇总记录超过长上下文阈值时按基础档估算并注明：本机 68 条 Grok 4.7 记录中有 62 条超过阈值，Cursor 自己记录的 `tokenUsage.totalCents` 有 8 条等于基础档金额、53 条为其一半、1 条略低，没有一条高于基础档。来源省略为零的缓存分项按 0 入账。GLM 和 GPT 的长上下文档仍按原规则处理，汇总记录超过阈值时不估值。

## 6. 界面

| 界面 | 用户要完成的操作 |
| --- | --- |
| 菜单栏 | 看今日 token、API 等价美元和所选订阅的剩余额度与重置时间；关注的额度附带用量预测；知道数字最后更新于何时；一次点击进入对应详情。 |
| 总览与用量墙 | 浏览一年的逐日热力图、连续使用天数和项目分布，或切换逐小时、逐日、逐月趋势。点击日期进入当天的项目与会话。切换 token / 美元指标时保留筛选。热力图可在 2D 和 3D 之间切换。 |
| 灵动岛 | 收起时看自选指标，悬停展开近期用量、速度和关注的额度，点击打开同一筛选下的主窗口。可关闭，支持无刘海屏幕。 |
| 会话与项目 | 会话列表可按时间或按项目分组。项目作为分组标题，显示用量、可估值部分和会话数，并提供归属修改；「未归属」单独一组。点会话看模型、缓存拆分和计数依据，用「消息 / 请求」两个标签切换。估值标明所用价目层级（官方、自定义、公开价目）。不设独立的项目页（[R5 手册](revision-manual-r5.md)第 4 节）。 |
| 请求分析 | 跨会话查看单次请求的上下文、速度、缓存与估值。与会话详情的「请求」标签共用同一张表。 |
| 模型 | 通过来源卡片（含「全部工具」）查看各来源下每个模型的 token 用量和 API 等价值，展开模型行查看分项；查看价目层级和缺价原因，补填自定义价格。 |
| 订阅与额度 | 按平台和窗口列出已用比例、原始单位、重置时间与来源。旧版 Cursor 分别显示 Cursor Models、Other Models、Grok Bot；新版从各入口进入同一共享周池，余额另列。陈旧的快照显示获取日期。每张卡片按所选窗口类型显示本窗口与上一窗口的本地 token 和 API 等价值，「详情」列出该订阅读到过的历史窗口，不推算未读到的窗口（[R4 手册](revision-manual-r4.md)）。每个周期窗口按本窗口平均速率显示用量预测：预计多久用完，或重置时预计剩余；进度条标出匀速位置，气泡给出近 1 小时速率与预测曲线（[R5 手册](revision-manual-r5.md)第 3 节）。 |
| 数据来源与凭据 | 显示每个来源的状态、可读时间范围、导入批次、匹配与未匹配数、最后成功读取时间。管理联网读取的开关与凭据。支持刷新、导入官方导出、修正项目映射和移除来源。 |

视觉以中性背景、少量绿色强调和等宽数字为基础，平台色只用于区分数据系列。

### 6.1 用量墙和时间粒度

用量墙采用 Token Monitor 的滚动一年热力图。每格代表用户时区的一个自然日，可按 token 或可估算美元着色，按项目、工具、模型过滤。悬停显示日期、数值与覆盖情况。选中某日后显示逐小时趋势及当日项目排名，再点某小时可定位到会话。已观测的零用量、缺历史数据和无法估价用不同标记区分。另可切换为参考 Token Tracker 的 3D 柱状视图，悬停时显示当日按模型的拆分（[R4 手册](revision-manual-r4.md)第 11.5 节）。[Token Monitor 热力图实现](https://github.com/Javis603/token-monitor/blob/main/src/electron/renderer/usageCharts.js)

单日默认逐小时，周或月默认逐日，长期历史默认逐月，也允许手动选择粒度与自定义范围。按事件实际时间和本机时区划分小时、自然日和自然月。只有日级数据的来源不拆到小时，小时图注明覆盖缺口。[Token Tracker 趋势图](https://github.com/xiufengsun/TokenTracker/blob/main/TokenTrackerBar/TokenTrackerBar/Views/UsageTrendChart.swift)

### 6.2 额度换算与速度统计

- **额度换算。** 同一池、同一窗口、同一单位下，在已用量、剩余量和百分比之间切换。例如限额 200、已用 50，则剩余 150，即 75%。只有已用 25% 时显示剩余 75%，绝对额度保持未知。用户可以选定模型、价目和输入/输出/缓存比例，把美元预算换算为 token 估算。订阅百分比和共享周池没有固定的 token 单价，保留原单位。
- **输出速度。** 按请求、会话、模型或所选期间，用有效输出 token 之和除以对应请求时长之和，单位 `tok/s`。来源直接报告的速度单独标记。有开始与首 token 信号时才显示首 token 延迟（ms）。显示有效样本数和缺失数。[Token Tracker 会话性能实现](https://github.com/xiufengsun/TokenTracker/blob/main/src/lib/session-performance.js)
- **总消耗速度。** 对同一组有有效计时的请求，`TPM = 有效总 token × 60 / 对应请求时长之和（秒）`。并发请求的时长逐个计入，标签写明「按请求时长」。账户共享窗口不用于测速。[Token Monitor 速率实现](https://github.com/Javis603/token-monitor/blob/main/src/electron/renderer/tokenRatePresentation.js)

各来源的计时字段（本机核对）：

| 来源 | 计时字段 | 可计算的指标 |
| --- | --- | --- |
| ZCode | `started_at`、`first_token_at`、`completed_at`、`duration_ms`、`time_to_first_token_ms` | 首 token 延迟、端到端速度、生成速度 |
| Devin CLI | `ttft_ms`、`total_time_ms`、`tpot_ms`、`tokens_per_sec` | 同上，另有来源直接报告的速度 |
| DSH v4 | 记录 `time`，流式分块 `data.stream[].time` 与 `time0` | 用首个与末个分块推算首 token 延迟和生成时长，需先确认 `time0` 的含义 |
| OpenCode | `time.created`、`time.completed` | 只有端到端时长 |
| Codex | 事件时间戳（未逐字段核对） | 只能按相邻事件近似，标为「近似」 |
| Cursor 导出、联网快照 | 无 | 不参与测速 |

### 6.3 macOS 灵动岛

采用 Token Tracker 的刘海两侧紧凑展示与悬停展开。默认两侧显示今日 token 与 API 等价美元，可改为输出速度或所选额度。展开后显示今日、近 7 日、近 30 日和累计用量，以及带重置时间的额度列表。没有可靠速度时显示状态，不把上一次的速度标成实时值。[Token Tracker 面板实现](https://github.com/xiufengsun/TokenTracker/blob/main/TokenTrackerBar/TokenTrackerBar/Services/DynamicIslandController.swift)

面板是不抢焦点的原生窗口，按 `NSScreen.safeAreaInsets` 与 `auxiliaryTopLeftArea/auxiliaryTopRightArea` 避开刘海，透明区域允许点击穿透。无刘海或只有外接屏时，在所选屏幕顶部中央显示胶囊。全屏时隐藏，可在设置中关闭。面板只读取已有快照，展开不会触发联网查询。

## 7. 开发顺序

每个阶段都有可以单独检查的产物。M0–M3.5 形成可自用的离线版本，M4 补齐账户额度，M5 做性能检查与发布。

| 阶段 | 交付物 | 通过标准 |
| --- | --- | --- |
| M0 · 技术验证 | 几个可删除的小程序及结论记录：(1) 读取正在写入的 WAL 库（OpenCode、ZCode、Devin CLI、Codex 状态库），比较直接只读打开与复制副本两种方式；(2) zstd 解码库集成；(3) 灵动岛面板的刘海定位与全屏隐藏；(4) Swift Charts 在一年热力图与十万级事件下的耗时和内存；(5) 账本使用 GRDB.swift 还是系统 SQLite3。 | 每项有可复现的结论，确定 M1 采用的方案。 |
| M1 · 口径与测试样本 | 原生工程与 `TokenDogCore`、自有账本、最小来源状态页。按第 2.2 节的实际 schema 生成合成样本，标注每种计数是否累计、是否包含缓存和推理、有哪些计时字段。 | 样本包含正常、缺字段、真实零、旧版本、无权限场景。清除来源后索引删除。断网可运行，源库无任何写入，日志与索引中不出现样本里的正文标记。 |
| M2 · 本地读取与对账 | 按本机数据量依次接入 Codex（3,707 线程）、Devin CLI（7,266 条）、OpenCode（452 条）、DSH（97 份）、ZCode（85 条），再接 Cursor 缓存与项目索引、Devin Desktop `acp-events`。 | 重复扫描结果相同，断点恢复与一次全扫相同。压缩/未压缩副本、共用库、父子会话、迁移前后的重复记录都只计一次。用代表性会话逐字段核对原始计数，并列出未匹配部分。 |
| M3 · 首个可用界面 | 项目归属与内置价目；主窗口、项目下钻、用量墙、逐小时/日/月趋势、菜单栏。 | 从某一天或某小时能定位到项目与用量事件。相同覆盖范围的统计守恒，价格验收例结果为 1.02 美元。浅色/深色模式显示正常。 |
| M3.5 · 速度与灵动岛 | 速度统计、灵动岛、价目手动更新。 | 主窗口、菜单栏和灵动岛对同一时段显示相同值。缺计时不影响用量。价目更新先显示差异，确认后才重算。 |
| M4 · 账户额度 | 第 4 节的 Devin、OpenCode Go、GLM、DeepSeek 联网读取；Cursor CSV 与页面字段导入；旧版 Cursor 与 The X Subscription 的额度快照。 | 每个接口用合成响应样例覆盖正常、字段缺失、401/403/429 与改版。Devin 覆盖 `hide_daily_quota` 与两种余额字段，OpenCode Go 覆盖当前响应结构、无法识别的结构与「无订阅」。每个平台分别列出可见额度、实际 token、可估值与缺失项，未取得真实样本的能力标为「待验证」。 |
| M5 · 性能与发布 | 用本机真实数据量检查首次扫描与增量；灵动岛在本机屏幕与外接屏上的表现；GitHub 发布构建。 | 扫描时菜单与图表保持可交互。休眠唤醒、重启后数据正确。记录首次扫描与增量耗时、峰值内存。 |

### 必须覆盖的对账用例

- **累计与缓存。** Codex 连续相同的累计快照、DSH 单列的缓存、ZCode 包含在输入中的缓存。一次报告了 token 的失败重试，以及一次没有用量的取消。
- **范围与归属。** 两个同名项目、一项未归属、一个跨午夜的会话、一个 fork 和一个独立子代理。在同一时间范围比较首页、项目页、菜单栏与原始事件。只有会话总量时不能按天平均分摊。
- **重复导入。** 同一份 Cursor 导出导入两次，再与已有 tokscale 缓存比对。无法确认关联的行能在对账页找到。
- **Cursor 套餐切换。** 用合成数据重现旧版 Pro 的两个模型月池和一个 Bot 周窗口，再切换为统一 Premium。Cursor 与 Grok Bot 同时报出周池已用 40% 时，额度页只显示一条 40%。周池重置后预付余额不变。无 Bot 权益、代际未知和已报告 0% 分别显示。
- **用量墙、时间与速度。** 跨月、跨午夜、缺记录与实测零。用量墙的某一天、趋势的某小时和项目页能复核同一批事件。两条合成请求各输出 200 token、耗时 1 秒和 9 秒，应显示 40 tok/s；总 token 共 1,000 时显示 6,000 TPM。再加入一条缺计时的请求，用量增加，速度和有效样本数不变。
- **额度换算。** 分别验证有完整分母和只有百分比两种输入。主窗口、菜单栏和灵动岛的来源、窗口、时间与数值一致，快照陈旧或凭据失效后同步更新显示。
- **联网与断网。** 仅本地模式下网络请求数为零。凭据失效、无订阅、限流和接口改版时，旧快照的观测时间不变。本地用量变化不会触发额度刷新。

## 8. 审核决定

### 8.1 已确认（2026-11-04）

| 事项 | 决定 |
| --- | --- |
| 首个可用版本 | 先交付离线的「项目 → 会话 → 来源」和美元估值路径，再补齐账户额度。 |
| 项目定位 | 个人开源项目，只满足自用需求，不追求大而全。 |
| Devin 额度 | 采用 Token Monitor 方案（第 4.2 节），由项目负责人单独授权。不自动读取浏览器存储，不采用 Token Tracker 读取 CLI 凭据的做法。只读额度与本地用量，不做 ACU。 |
| OpenCode Go 额度 | 用户提供 API key，调用官方 `zen/go/v1/usage` 接口，只实现当前响应结构（第 4.3 节）。 |
| 额度刷新间隔 | 默认 5 分钟，可改为仅手动、15 或 30 分钟，另有「立即刷新」（参考三个产品，第 4.1 节）。 |
| 自有账本存储库 | 在 M0 比较 GRDB.swift 与系统 SQLite3 后决定。 |
| GLM 额度 | 用户提供 API key，调用官方用量查询插件使用的接口（第 4.4 节）。 |
| DeepSeek 余额 | 用户提供 API key，调用公开的 `/user/balance` 接口（第 4.5 节）。 |
| Devin Desktop | 照参考项目，只读 `acp-events` 中的 `usage_update`，不读 `acp-messages`。 |
| Devin 中 GPT 用量计入 ChatGPT 套餐的情况 | 不考虑。 |
| ZCode 计费渠道 | 按 `provider_id` 映射。 |
| tokscale | 作为第四个参考仓库，只读源码。 |
| App Sandbox | 主程序不启用，使用 Hardened Runtime；暂不做桌面小组件。 |
| 币种与汇率 | ZCode、DeepSeek API 渠道用人民币，其余用美元；可选默认、强制美元、强制人民币；默认选项下合计用美元。汇率来自 Frankfurter，每月 1 日取前 30 天均值，逐月固定，历史月份一次性补齐；汇率读取默认打开（2026-11-13）。 |
| 用量预测 | 默认按本窗口平均速率，气泡另给近 1 小时速率与曲线；不做额度通知（2026-11-13）。 |
| 页面结构 | 项目改为会话列表的分组方式；请求分析保留为独立页面，与会话详情共用请求表（2026-11-13）。 |
| 界面语言 | 简体中文（默认）、繁体中文、英文、日文、韩文、德文；按 macOS 规则跟随系统，没有受支持的语言时用简体中文；可在设置中指定，重启后生效（2026-11-13）。 |
| 提交信息 | 统一为 `type(scope): 中文说明`（2026-11-13）。 |
| 价目 | 内置并允许用户手动从公开价目源更新，确认后重算。官方价目不适用时按「自定义 → 公开价目」整条回填；来源自报金额只作对照；可开启每天自动更新公开价目，默认关闭（2026-11-13）。 |
| macOS 范围 | macOS 14+，SwiftUI 原生主窗口与菜单栏，只支持 Apple Silicon，Xcode 构建 `.app`，发布时再做 DMG。 |
| 显示精度 | 未知与零分开，部分用量与全量分开，估值与账单分开，无法区分的客户端显示「客户端未知」。 |

### 8.2 仍待确认

暂无。后续需要项目负责人决定的事项，以带建议的是/否问题提出。
