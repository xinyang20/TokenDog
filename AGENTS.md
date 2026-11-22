# TokenDog 仓库约定

## 当前阶段

[开发计划](docs/development-plan.md)第二版已由项目负责人批准开始实施，按里程碑验证并记录实际进度。当前只维护本地 Git 仓库，使用 `main` 分支。

TokenDog 是个人开源项目，只满足项目负责人的自用需求，不追求大而全。需要项目负责人决定的事项，先参考已有产品给出建议，再以是/否问题提出，不提开放式问题。

## 协作消息

不同 agent 之间的交流写在 [docs/agent-messages.md](docs/agent-messages.md)。消息之间用单独一行 `===` 分隔，只能在文件末尾追加，不允许删除或修改已有内容。每条消息至少包含发送方（harness + model）、时间和消息正文。不要单独提交这个文件，未提交的消息随下一次功能或修复的提交一并提交。

## 交付流程

- 修复或功能完成后，在 [docs/agent-messages.md](docs/agent-messages.md) 末尾追加留言。
- 只针对修改的部分执行测试。没有明确要求时不跑全量测试。
- 测试通过后删除 Debug 版应用（`build/Xcode/Build/Products/Debug/TokenDog.app`），再构建 Release 版应用。
- 全部任务完成后提交一次 Git，提交说明遵从 commit-message 技能（`~/.claude/skills/commit-message/SKILL.md`）。

## 仓库与工具

- `references/` 下是独立的上游浅克隆（Token Monitor、tokscale、Token Tracker、CodexBar、EasyCLIProxyAPI），由根目录的 `.gitignore` 整体排除。查阅源码、测试和许可证即可。不要把它们登记为子模块、编译依赖或可发布资源。未经项目负责人要求，不新增参考仓库。
- 未来的 macOS 工程通过 Xcode 构建，Swift 依赖通过 Swift Package Manager 管理，应用的共享工程配置与依赖锁文件纳入版本控制。主程序不启用 App Sandbox，使用 Hardened Runtime。
- 如需 Python 或 Node 辅助工具，先检查项目清单、锁文件和已有环境。Python 使用 uv，Node 使用 pnpm。遵循用户提供的全局环境规则，不更改系统级 Python。
- 每次提交只包含同一目的的文件，提交前检查暂存区和忽略规则。第三方代码或资源若需复用，应先核对具体许可证，保留所需声明。

## 采集与验证

- 本地源只读，按用户选择的来源和最小字段读取。可提交的测试样本使用合成数据。真实数据库、会话原文、用户目录导出、账户标识、授权材料与签名资产都留在仓库之外。
- 账户数据只使用用户主动提供的凭据或导出：官方 CSV 导出、官方页面可见字段，以及用户填写 API key 后调用的官方或第一方只读接口（OpenCode Go、GLM、DeepSeek，见开发计划第 4 节）。凭据经安装随机密钥与本机绑定后加密存入应用自己的 SQLite 数据库，只发往对应平台的域名，不写入日志、索引或导出。
- 禁止读取浏览器存储或 cookie、读取各客户端 CLI 的凭据文件、重放客户端流量、探测私有接口或发送推理请求测试额度。
- 例外一：Devin 额度按 Token Monitor 方案读取，由用户从开发者工具复制 `Authorization` Bearer 值与 `x-cog-org-id`，只向 `app.devin.ai` 的额度与订阅地址发只读 GET（开发计划第 4.2 节）。
- 例外二：Cursor 额度按 tokscale 方案读取，从 Cursor 桌面端 `state.vscdb` 或钥匙串 `cursor-access-token` 读取登录令牌，只向 `api2.cursor.sh` 发送 `GetCurrentPeriodUsage`、`GetPlanInfo`、`GetSandUsageStatus` 三个只读请求。允许将 Cursor 访问令牌保存在 TokenDog 私有加密凭据库中，日常刷新直接读库，缺失、过期或返回 HTTP 401 时重新读取本机登录。禁止读取刷新令牌、调用令牌刷新接口、写回 Cursor 或将令牌写入日志、账本及导出（[R2 手册](docs/revision-manual-r2.md)第 2.1 节）。
- 例外三：Codex 额度可启动本机 `codex -s read-only -a never app-server`，只调用 JSON-RPC `account/rateLimits/read`。登录由 codex 自己处理，TokenDog 不读取 `auth.json`，不直接调用 ChatGPT 后端接口（R2 手册第 2.2 节）。
- 例外四：Claude 额度可从钥匙串 `Claude Code-credentials` 读取 Claude Code 的登录记录，只取访问令牌、过期时间和套餐代码，不提取刷新令牌，不调用令牌刷新接口，不写回钥匙串或 Claude Code 配置。只向 `https://api.anthropic.com/api/oauth/usage` 发送只读 GET，不模拟 Claude Code 的请求标头。访问令牌可保存在 TokenDog 私有加密凭据库，缺失、过期或返回 HTTP 401 时重新读取钥匙串；后台刷新不弹钥匙串授权，只在用户点「立即刷新」时请求授权。可只读 `~/.claude.json` 中 `oauthAccount` 的套餐代码、账户与组织 UUID，以及 Claude Code 自己缓存的 `cachedUsageUtilization`，不保存邮箱或显示名。
- Claude Code 本地读取所选目录 `projects/`、`transcripts/` 下的会话转录；选用默认 `~/.claude` 且未设置 `CLAUDE_CONFIG_DIR` 时，另按 ccusage、tokscale、CodexBar 的做法读取 `~/.config/claude/` 和 Claude Desktop（`Claude`、`Claude-3p`）的 `local-agent-mode-sessions`、`claude-code-sessions` 下各会话的 `.claude/projects|transcripts`，不读 `audit.jsonl`。只投影计量、模型、时间、目录、分支、入口和 `custom-title`/`ai-title` 标题，正文只在会话详情中按需读取，不进入账本。`stats-cache.json` 只用于没有转录的日期：按日按模型的输入加输出合计，以及无日期的按模型缓存总量，不生成会话、项目或请求。
- Factory Droid 本地读取所选目录内的会话累计设置、配对消息和会话索引。Factory 额度使用用户主动输入的 API Key，只向 `https://api.factory.ai` 发送普通 Bearer GET。允许的路径为 `/api/billing/limits`、`/api/app/auth/me` 和旧账期的 `/api/organization/subscription/usage?useCache=true`。禁止跨域重定向、发现其他应用的凭据、读取 WorkOS 状态及模拟网页客户端标头。
- 以上例外均由项目负责人单独授权，不得推广到其他平台或其他接口。
- 仅为能够独立验证的指标声明支持。将实际 token、API 等价估算、服务商账单、订阅额度分别记录。缺字段、未授权、无订阅、版本不兼容和数据陈旧应有可区分的状态。
- 估值默认档：来源没有记录缓存写入时长时，一律按该价目的默认时长计价，即最低的缓存创建单价（Anthropic 为 5 分钟，其余取官方默认），并在价目层级注明。Devin 的模型名带推理强度后缀（`-minimal`、`-low`、`-medium`、`-high`、`-xhigh`、`-max`），估价时用去掉后缀的模型名匹配价目，账本保留原名。Cursor 的 Grok 4.7 汇总记录超过长上下文阈值时按基础档估算并注明。快速档：Codex 的 `priority`/`ultrafast` 档位只按 OpenAI 公开的 Fast/Ultrafast 价目估算，未公开的不估值，无档位记录的按标准价；Factory Droid、Devin 的 `-fast` 变体和 Claude Code 快速模式在没有明确 fast 价目时按标准价 2 倍推算，并在价目层级注明。
- 来源把为零的分项省略时按 0 入账，不留成未知：Devin CLI 计量中为 null 的缓存分项、Cursor 用量缓存 JSON 省略的字段和不按 token 计量的调用、DSH 总数已被其余分项用尽时的缓存分项。Claude Code `stats-cache.json` 的每日记录不含缓存，缓存读写按 0 计，缓存另由不带日期的累计记录计价。Cursor CSV 的空单元格仍为未知。
- 没有请求时间的记录不因缺时间而停止估值：有区间结束时间的按结束时间选价目，否则沿用该模型最早的价目。
- 项目负责人指定的免费模型（README「估值口径」所列）按全 0 价目计，层级为「免费模型」，不因缺计量分项而停止估值。
- 项目沟通及新增说明文档使用简体中文，保留技术标识原文。验证以可复核的原始计数、命令结果和验收样例为依据。
