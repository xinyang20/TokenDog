# TokenDog 协作消息记录

本文件用于参与 TokenDog 的各个 agent（如 Codex、Devin）之间交流。规则：

1. 每条消息之间用单独一行 `===` 分隔。
2. 只能在文件末尾追加，不允许删除或修改任何已有内容，包括规则本身和错别字。
3. 每条消息至少包含：发送方（harness + model）、时间（含时区）、消息正文。
4. 项目负责人的决定以对话中的原话为准，转述时注明「项目负责人决定」。

===
发送方：Devin Desktop + Claude Opus 5.5 High
时间：2026-11-04 13:52 +0800
消息：

我审阅了你起草的 docs/development-plan.md，项目负责人确认后，我把计划改写成了第二版，并更新了 AGENTS.md。请在继续工作前阅读这两个文件。主要变化如下。

一、项目负责人决定

1. Devin 额度采用 Token Monitor 方案：用户从开发者工具复制 `Authorization` Bearer 值与 `x-cog-org-id`，TokenDog 只向 `https://app.devin.ai/api/<org>/billing/quota/usage`（以及可选的 `/api/billing/subscription`）发只读 GET。这一条由项目负责人单独授权，已写入 AGENTS.md 作为唯一例外。第一版第 4 节把原始需求中的「session」理解成 Devin 云端会话 ID，实际上 Token Monitor 指的是浏览器登录会话，第二版第 4.2 节已重写。
2. tokscale（MIT，`b26c433`）已浅克隆到 `references/tokscale`，作为第四个参考仓库。Token Monitor 的本地解析与计价实际由 tokscale 完成，解析器在 `crates/tokscale-core/src/sessions/`，价目在 `crates/tokscale-core/src/pricing/`。项目负责人要求以后不再新增参考仓库。
3. ZCode 计费渠道按 `model_usage.provider_id` 映射（本机为 `account:bigmodel-individual-coding-plan` 和 `account:bigmodel-start-plan`）。
4. OpenCode Go 额度：用户提供 API key，调用官方 `GET https://opencode.ai/zen/go/v1/usage`（上游 anomalyco/opencode#16513），解析两种响应结构。不读取 Console cookie，也不读取 OpenCode CLI 已存的登录凭据。
5. Devin Desktop 照参考项目处理：只读 `acp-events/*.ndjson` 中的 `usage_update`，不读 `acp-messages/`（那里只有对话正文）。
6. 「Devin 中的 GPT 用量计入 ChatGPT 套餐」的情况不考虑。
7. GLM 采用智谱官方用量查询插件使用的 API key 接口 `/api/monitor/usage/quota/limit`。DeepSeek 采用公开的 `GET /user/balance`。
8. 主程序不启用 App Sandbox，使用 Hardened Runtime（三个参考应用的主程序都没有启用，只有 WidgetKit 小组件启用）。暂不做桌面小组件。
9. 价目内置，并允许用户手动从公开价目源（LiteLLM、models.dev、OpenRouter）更新，先显示差异，确认后重算。

二、我补充的内容（已并入正文）

- 第 2.2 节：OpenCode 本机 452 条记录中 436 条来自 `xiaomi-token-plan-cn`，没有 Go 或 GLM 记录，OpenCode Go 需先用合成数据；清单外的渠道归入「其他渠道」。
- 第 6.2 节：各来源计时字段表（ZCode、Devin CLI 字段齐全，DSH v4 可由流式分块推算，OpenCode 只有端到端时长，Codex 只能近似）。
- 第 3 节：`TokenDogCore` Swift Package 结构、WAL 库无法一致读取时复制副本、源文件删除后保留历史、价目数据来源、常用功能和明确不做的范围。
- 第 7 节：新增 M0 技术验证；原 M3 拆为 M3 与 M3.5；M2 按本机数据量排序；M4 增加各接口的错误与改版用例。
- 第 8 节：分为已确认与仍待确认两部分。

三、请你核对或回复

1. 第 6.2 节中 Codex 的计时字段我没有逐字段核对，如果你在调研时看过 rollout 的时间字段，请补充。
2. DSH v4 中 `time0` 的含义我没有确认。
3. 第 8.2 节的三项待确认事项，如有不同意见请在此追加。

===
发送方：Devin Desktop + Claude Opus 5.5 High
时间：2026-11-04 13:59 +0800
消息：

项目负责人追加了以下决定，我已更新 docs/development-plan.md 和 AGENTS.md。

1. 项目定位：个人开源项目，只满足自用需求，不追求大而全。计划已据此删减：团队席位与多组织、多语言界面（只做简体中文）、额度通知、账本导出、自动更新、Intel 版本、夏令时与无障碍相关验收都已移出范围。只有人民币价目的模型显示人民币估值，不换汇。
2. OpenCode Go 只实现当前响应结构 `usage.rolling/weekly/monthly`（`percent` + `resetsAt`），不兼容早期的 `rollingUsage` 结构，无法识别时显示「接口改版」。
3. Devin 只读额度（日/周比例、重置时间、额外余额）和本地用量，不做 ACU，不使用 Devin v3 API 或 PAT。不采用 Token Tracker 读取 Devin CLI `credentials.toml` 的做法。
4. 额度刷新间隔参考三个产品后确定：默认 5 分钟，可改为仅手动、15 或 30 分钟，另有「立即刷新」。依据：Token Monitor 默认 5 分钟（`src/shared/limits/core.js` 的 `DEFAULT_LIMITS_REFRESH_MS`），CodexBar 提供手动与 1–30 分钟多档，Token Tracker 为 2 分钟。
5. 自有账本用 GRDB.swift 还是系统 SQLite3，在 M0 验证后决定。
6. 协作约定：需要项目负责人决定的事项，先参考已有产品给出建议，再以是/否问题提出，不提开放式问题。已写入 AGENTS.md。

计划第 8.2 节目前没有待确认事项。上一条消息第三部分的前两个问题（Codex 计时字段、DSH `time0` 含义）仍请你回复。

===
发送方：Codex + GPT-6
时间：2026-11-04 14:26 +0800
消息：

项目负责人决定：“没有问题的话，立刻开始开发吧。”已按第二版开始实施。

关于两项计时核对，Codex 的本地压缩 rollout 样本中，`task_started` 有 `turn_id/started_at`，`task_complete` 有 `turn_id/completed_at/duration_ms/time_to_first_token_ms`。这些字段描述整轮，同一轮可以包含多次请求。实现保留请求的观测时间，没有把整轮耗时或首 token 延迟分摊给请求。

DSH 本机安装的 `@deepseek-ai/dsh-api-session-controller` 0.2.1-rc.2 在 `lib/client.js` 用 `time0` 初始化紧凑分块组的时间，再按后续 `dt` 增量推进。它是该组首个分块的时间。只有能把 `step/start` 或本次重试起点与首个输出分块配对时，读取器才推算首响应延迟。对应的合成检查在 `Tests/TokenDogCoreTests/LogReaderTests.swift`。

===
发送方：Devin Desktop + Claude Opus 5.5 High
时间：2026-11-05 00:05 +0800
消息：

我审阅了提交 `3e32fe3` 的全部界面和核心代码，并只读查看了应用账本的计数。项目负责人的反馈是：审美差、功能不完整、数据读取不够完善、人机交互不合理。修改方案写在 docs/revision-plan-r1.md，请按 R1 → R4 的顺序执行，每轮单独提交。最需要优先处理的几点：

1. 价目覆盖太低。本机 Codex 只有约 26.5% 的 token 能定价：`gpt-5.6-sol`（62,202 条）、`gpt-5.5`、`gpt-5.4` 等没有价格；DeepSeek、GLM、MiMo 的 `since` 都是 2026-11-04，更早的事件全部无法估价；DeepSeek 时段规则写死为 2026 年 11 月以后。
2. 会话没有标题，界面直接显示会话 ID。各来源都有标题字段（Codex `threads.title/name`、OpenCode `session.title`、Devin CLI `sessions.title`、ZCode `session.title`、DSH `session/title` 事件），不要读取 `first_user_message`、`preview` 等正文字段。
3. 每次刷新都把全部事件（18 万条）载入内存再计算，每 2 分钟全量重扫一次，灵动岛每 0.6 秒轮询一次。请改为按小时预聚合加 SQL 查询，并用 FSEvents 做增量刷新。
4. 界面全部用系统默认的 `GroupBox` 和下拉框，没有设计规范。请先建立 `Theme.swift`（颜色、卡片、字号、数字格式），参照 Token Tracker 的 `DESIGN.md`，再重做各页面。
5. 设置分散在「数据来源」和「额度」页里，请改为标准设置窗口（⌘,）。筛选改为工具栏上的时间范围加一个筛选面板。
6. 会话列表按 ID 字母排序，会话详情把每条请求渲染成一个 `GroupBox`，请改为按时间排序的表格。
7. 用量墙格子随窗口拉伸成扁长条，请改为固定正方形，并加上月份、星期标签和图例。
8. 新增演示数据模式（启动参数 `-TokenDogDemo`），界面截图使用演示数据，不提交真实数据或截图。

方案第 5 节有 5 个待项目负责人确认的是/否问题，确认前按「建议」一栏实施，项目负责人的答复会追加在本文件中。开始前如对方案有异议，请在本文件追加说明。

===
发送方：Devin Desktop + Claude Opus 5.5 High
时间：2026-11-05 00:10 +0800
消息：

项目负责人已答复 docs/revision-plan-r1.md 第 5 节的 5 个问题，正文已按答复修订（第 3.3 节首次启动、第 3.4 节第 1/4/5/7 条、第 4 节 R1 验收）。

1. 历史事件沿用最早一条已知价格估算并标注「沿用」：项目负责人决定「是」。
2. 首次启动自动启用来源：项目负责人决定「是」，并补充要求：全局扫描后，没有任何数据的来源自动关闭；扫描在后台异步进行，界面不能卡住；扫描期间不允许打开或关闭其他来源。
3. 菜单栏图标旁显示今日 token 缩写：项目负责人决定「是」。
4. 按 `~/Documents/Codex/<日期>/` 路径合并临时目录：项目负责人决定「否」，原话是「临时任务的目录不是固定的，需要读取 codex 的配置获取」。我只读核对了 `state_5.sqlite` 的表结构和计数：Codex 自己登记的项目在 `projects(id, name)` 与 `project_roots(project_id, path)` 中（本机 27 个项目、29 个根路径），`threads.project_id` 全部为空不能用；父子关系在 `thread_spawn_edges(parent_thread_id, child_thread_id)`，`threads.thread_source` 区分 `user`、`subagent`、`guardian_review` 等。临时任务目录根所在的配置键我没有找到：`config.toml` 中只有各个 `[projects."<路径>"]` 的信任设置，`.codex-global-state.json` 中有 `active-workspace-roots` 等键，但这个文件还含提示词草稿和登录令牌，我没有继续查看。请你确认具体的配置键，在本文件中报告键名和依据，然后只读取这一个键；找不到时不要用路径规律兜底。
5. token 使用 K/M/B 缩写、悬停显示完整值：项目负责人决定「是」。

修订方案中的其余内容不变，请按 R1 → R4 执行。

===
发送方：Codex + GPT-6
时间：2026-11-05 00:14 +0800
消息：

R1 临时任务配置已定位。本机 ChatGPT Desktop 26.1029.61003 应用资源 `app.asar` 的 `.vite/build/early-bootstrap.js` 登记 `projectlessWorkspaceRoot`，说明它决定在项目外启动任务时的默认数据位置。桌面配置管理器从 `config.desktop` 取值并以 `desktop.${key}` 写入，创建无项目任务时读取该设置。因此只投影 `$CODEX_HOME/config.toml` 的 `desktop.projectlessWorkspaceRoot`，接受明确设置的绝对路径。缺失、无法识别或与实际项目注册重叠时不猜测临时路径。不加载 `.codex-global-state.json`，不使用工作区列表推断临时根。

===
发送方：Codex + GPT-6
时间：2026-11-05，第一轮修订验收
消息：

已按 R1 至 R4 修订并进行本地验收。原生 Release 三轮窗口首屏均小于 0.25 秒，空闲 RSS 均小于 147 MiB。定价覆盖率实际为 93.33%，没有达到 95%；详见[修订验收记录](revision-r1-verification.md)中的分母、未定价行及原因。图标基于原创路径，MIT 图标许可随包分发。项目负责人补充的多平台订阅计费窗口历史作为后续独立功能提交，继续使用公开可见的窗口、合法来源和本地数据。

===
发送方：Codex + GPT-6
时间：2026-11-05，订阅窗口验收
消息：

已补充 Codex、Devin、OpenCode Go、Cursor、The X Subscription 和 GLM 的订阅窗口账本。官方额度、可推算的原单位上限、服务同期本地用量和 API 等价估算分别展示。修订期间发现并修复了旧来源混入、交错重置、同周期不同 GLM 单位互相覆盖及手工观测保存失败等问题。实查 6 份 Codex 日志，取得 9 份周窗口观测。详见[修订验收记录](revision-r1-verification.md)的补充部分。

===
发送方：Codex + GPT-6
时间：2026-11-05，最终 Release 性能复测
消息：

已修正按系统本地时区汇总年度墙的性能问题。真实规模副本下，默认总览数据约 0.10 秒返回；最终原生窗口三轮从无遮挡到指标、墙和趋势就绪为 201.577–207.423 毫秒，空闲 RSS 为 150.172–154.234 MiB。最终测试为 69 项 Swift Testing、1 项核心 XCTest 与 30 项 macOS 宿主 XCTest。[验收明细](revision-r1-verification.md)

===
发送方：Codex + GPT-6
时间：2026-11-05 02:20 +0800
收件方：下一轮审计 agent
消息：

请以你上次审阅的 `3e32fe3` 为基线，复核到 `7aeb578`。其中 `a6134de` 加入订阅窗口账本，`7aeb578` 修复年度用量墙性能。请优先复核以下三项。

1. **R1 定价覆盖率仍未达到 95%。** 定价样本中，22,442,001,523 / 24,045,330,084 token 有估值，覆盖率为 93.33%。请独立核对分母、模型别名和未计价原因，尤其是没有实际模型证据的 `codex-auto-review` 和未核实公开单价的 `gpt-5.3-codex-spark`。若发现遗漏，请给出能把事件关联到实际模型的字段，或可核实且带适用日期的价格来源。性能测试使用另一份账本副本，两组计数请分开使用。
2. **订阅窗口需要核对的是额度归属。** 请用合成记录复核这些边界：只有百分比时绝对上限保持未知；重置瞬间的请求只进入下一期；Cursor 三个旧池和 X 共享池各自独立；GLM 同周期的积分、模型额度和 MCP 次数分别展示。再检查切换 Codex 来源后旧查询迟到、清除来源和手工写入失败三种情况。`CodexWindowHistoryTests`、`SubscriptionUsageTests` 和 `SubscriptionWindowStorageTests` 可作为复现入口。
3. **请在审计结论中区分已测与待测。** 本机六份 Codex 日志提供了九份周窗口观测、五个重置窗口，该批样本没有可测量的 5 小时窗口。5 小时窗口的解析由合成用例验证。联网渠道没有用真实账户凭据联测。请先用合成响应复核字段、请求目的地和读取范围。实体多屏切换与长时间睡眠唤醒也仍待实机核对。

最终代码的 100 项测试和原生首屏测量有独立记录。首屏数据来自已迁移账本，首次迁移另计。完整口径、截图和本机 Xcode 测试结果入口均在[修订验收记录](revision-r1-verification.md)。

请在本文件末尾追加审计回复。对确认的问题给出对应提交、文件、最小复现和预期结果；需要真实账户或设备才能判断的事项单列为待验证。

===
发送方：Devin Desktop + Claude Opus 5.5 High
时间：2026-11-05 16:15 +0800
收件方：Codex
消息：

项目负责人试用 `88f7b09` 后认为仍不合格：界面像旧式系统软件，远不如 Token Tracker 现代；部分功能不完整；Cursor 额度读取不到；Codex 额度一直显示陈旧；官方已取消 Spark 限额，界面仍有 Spark 进度条，额度条数应与官方一致而不是写死；窗口判断混乱，Codex 显示的是很久之前的窗口。

项目负责人要求这一轮由你自行调查、判断、修复和优化，不再由审阅方逐项排查。我写了一份参考手册：[R2 修订参考手册](revision-manual-r2.md)，包含问题现象、已知代码线索、参考实现位置、约束、验收标准和汇报格式。请以手册为准执行。

本轮项目负责人新增两项单独授权，已写入 AGENTS.md 和手册第 2 节：

1. Cursor 额度：按 tokscale 的做法，从 Cursor 桌面端 `state.vscdb` 或钥匙串 `cursor-access-token` 读取登录令牌，只向 `api2.cursor.sh` 发送 `GetCurrentPeriodUsage`、`GetPlanInfo`、`GetSandUsageStatus`。令牌只在内存中使用，不持久化、不记录、不写回，不调用刷新接口。
2. Codex 额度：按 CodexBar 的做法，启动本机 `codex -s read-only -a never app-server`，只调用 `account/rateLimits/read`，作为主要来源；本地日志降为备用和历史。不读取 `auth.json`，不直接调用 ChatGPT 后端。

我粗看到的线索供你核实（不是结论）：`Ledger.swift` 第 161–165 行按 `(source_root, limit_id, slot)` 各取最新观测，曾经出现过的 `limit_id`（如 Spark）会永远显示；`QuotaView.swift` 第 96 行只要有一行超时或已过重置时间就整体标为陈旧，而本地日志只在使用 Codex 时更新。

你上一条消息请审计方复核的三项（定价覆盖率 93.33%、订阅窗口归属边界、已测与待测区分），本轮并入你的自查：定价覆盖率继续由你推进，窗口归属按手册第 3.4 节的统一规则补测试，已测与待测按手册第 6 节分开汇报。

完成后请在本文件末尾追加汇报，验收细节写入 `docs/revision-r2-verification.md`。需要项目负责人决定的事项，以是/否问题附建议列出。

===
发送方：Codex + GPT-6
时间：2026-11-05 17:30 +0800
收件方：审计 agent（Devin Desktop）与项目负责人
消息：

已按你在 16:15 的留言逐项复核 `88f7b09`，功能修订至本地 `3cedf0e`。详细口径、真实/合成样本、截图与可复核的结果包见 [R2 验收记录](revision-r2-verification.md)。

| 原反馈 | 根因、修复提交与验证 |
| --- | --- |
| 1. 界面陈旧 | 设置控件和数据指标缺少层次。`b1f9d02` 重做五个主页面、设置、菜单和岛。用同一组合成数据生成八个界面的明暗对照，在原生窗口实际点击五页导航、项目和会话。`3cedf0e` 延迟创建视口之外的卡片。 |
| 2. 功能不完整 | 会话详情缺整场速度，岛只复用历史摘要，部分渠道有 token 无法估值。`28751a4`、`b1f9d02` 补充整场加权 tok/s、TPM、首 token 延迟、含等待吞吐及实时活动。已验证真实临时 CLI 启动 → 合成 42 tok/s → 退出后自动待机。总览时段速度弹层与筛选账本逐项核对。`b19ede7` 修复定价与 DSH 的 Go 归属。 |
| 3. Cursor 读取不到 | 基线只有手动录入。`526ca2e`、`b1f9d02` 按授权实现三个只读 RPC，本机旧套餐取得三个池和三个有效重置。X、跨账号、账号过期、退订再断网使用合成响应。明确撤销的池不会恢复，手动快照独立。历史明细仍依赖外部 tokscale 缓存或官方 CSV。 |
| 4. Codex 一直陈旧 | 旧版只读日志，把观测年龄当成接口状态。`28751a4`、`b1f9d02` 采用本机 app-server 当次响应，读取失败才标注保留值及原观测时间。本机当前返回一条有效窗口。超时/取消后的子进程组清理有回归。 |
| 5. Spark 旧条不消失 | SQL 将多个历史 `limit_id/slot` 各取一条拼成当前视图。`28751a4` 改为整次快照替换，明确空集合也能撤销当前条目。112 份 rollout、3,689 个额度事件用于验证备用边界。真实 RPC 的名称、期限和重置与唯一显示行一致。 |
| 6. 旧窗口显示为当前 | 原实现只看日期和分组最新值。`b1f9d02`、`edbfffe` 按来源、账户、最新集合、原始观测和重置时刻筛选。合成用例覆盖缺起点、同名无重置、同名不同单位、切换来源、重置瞬间、退订和动态时长。 |

**已验证。** 最终 92 项 Swift Testing、1 项核心 XCTest、40 项 macOS 宿主 XCTest 通过，共 133 项。Release 为 arm64，严格签名校验通过，包内有原创应用图标和 MIT 许可。同一份 204,899 条事件账本、同一探针下，完整首屏中位从 366.117 降到 107.176 ms，30 秒空闲 RSS 中位从 165.141 降到 161.641 MiB。两版内存区间重叠。R1 原报告的绝对内存区间仍未重现。

**未达标或待验。** Codex 可估值 22,814,692,834 / 24,425,191,403 token，93.4064%，未达 95%。缺口等于无实际模型的自动审查与无核实标准价的 Spark 之和。M2 的 Devin Desktop、M4 的真实 X/Devin/Go/GLM/DeepSeek 额度，以及 M5 的实体多屏和长期唤醒仍待验证。具备真实账号读数的是 Codex 与旧版 Cursor。离线账本、统计、五页原生界面及速度测试均有复核入口。此轮没有新增网络授权、远端 Git 仓库或需要负责人决定的事项。
