# TokenDog

开源的 macOS 原生应用，用来查看 AI 编程工具的 token 用量、估算费用与订阅额度。读取 Codex、Claude Code、Cursor、Devin 等工具的本地记录，按项目、会话和模型汇总到本机 SQLite 账本，并在菜单栏实时显示各平台的额度进度和重置时间。

**[官网](https://tokendog.xinyang20.cn)** · **[下载 macOS 版（TokenDog.dmg）](https://github.com/xinyang20/TokenDog/releases/latest/download/TokenDog.dmg)** · **[发行记录](https://github.com/xinyang20/TokenDog/releases)**

> 适用于 Apple 芯片（Apple Silicon）Mac，需要 macOS 14 或更高版本。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="website/src/assets/shots/zh/dashboard-dark.webp">
  <source media="(prefers-color-scheme: light)" srcset="website/src/assets/shots/zh/dashboard-light.webp">
  <img alt="TokenDog 总览页" src="website/src/assets/shots/zh/dashboard-light.webp">
</picture>

## 核心功能

- **多工具用量汇总**：按日期、项目、工具和模型查看总 token、估算费用、活跃趋势与输出速度。
- **会话与逐条请求分析**：沿用各工具的会话标题，展开即可查看单次调用的输入、输出、推理、缓存读写、上下文占用、首 token 延迟与缓存命中率，并可对照原始计量字段。
- **按公开 API 单价估算费用**：根据调用当时的公开 API 单价折算 API 等价值，输入、输出、推理与缓存读写分开计算，也支持在设置中自定义模型单价。内置 OpenAI、Anthropic、Google Gemini、DeepSeek、智谱 GLM、Kimi、MiniMax、Xiaomi MiMo、腾讯混元、通义千问和 xAI Grok 官方公布的常规文本模型单价，厂商同时公布人民币和美元价时两种都收录，各厂商的核对日期可在「设置 → 模型价目」查看。
- **订阅额度与重置时间**：集中查看各平台已用比例、余额与下次重置时间，结合近期消耗速度预估用尽时间，并关联同时段的本地用量与历史周期。
- **菜单栏与灵动岛**：在菜单栏常驻查看今日或近 7 天用量、主力工具和关注的额度；也可开启屏幕顶部灵动岛，实时观察当前活动与输出速度。
- **分享卡片**：提供报刊、霓虹、终端、极简、账单五种样式与三种尺寸，导出前可单独隐藏费用或项目名。

## 支持的工具

首次启动时扫描各工具的本地记录，之后增量更新；订阅额度在「设置 → 联网额度」按需开启。

| 工具 | 本机用量 | 订阅额度 |
| --- | --- | --- |
| Codex | 会话日志 | 通过本机 `codex app-server` 读取 |
| Claude Code | 会话转录（含 Claude Desktop） | 复用本机 Claude Code 登录 |
| Cursor | tokscale 缓存或官方 CSV 导出 | 复用 Cursor 桌面端登录，或手动录入 |
| Devin CLI / Desktop | 本地用量记录 | 填写网页会话凭据 |
| Factory Droid | 会话记录 | 填写 API Key |
| OpenCode | 本地数据库 | OpenCode Go：填写 API Key |
| ZCode | 本地数据库 | GLM Coding Plan（国内版与 Z.ai）：填写 API Key |
| DeepSeek Harness | 会话日志 | DeepSeek API 余额：填写 API Key |
| Antigravity | CLI 与 IDE 会话数据库 | 通过本机 `agy` 读取额度与 Google AI 积分 |
| Gemini Apps | — | 填写网页会话 Cookie |

## 安装与使用

### 直接下载

1. 前往 [GitHub Releases](https://github.com/xinyang20/TokenDog/releases/latest) 下载最新版 `TokenDog.dmg`，打开后将 TokenDog 拖入「应用程序」。
2. 首次启动点击「开始扫描」导入本机记录；记录放在自定义目录时，可在「设置 → 数据来源」补充路径并重新扫描。
3. 如需查看订阅额度，在「设置 → 联网额度」开启所用平台，回到「额度」页点击「立即刷新」。菜单栏与灵动岛显示项可在「设置 → 菜单栏与灵动岛」调整。

### 用演示数据体验

可以使用内置合成数据启动独立实例预览完整界面，不影响你的真实账本：

```sh
open -n /Applications/TokenDog.app --args -TokenDogDemo
```

### 从源码构建

需要支持 Swift 6 的 Xcode：

```sh
git clone https://github.com/xinyang20/TokenDog.git
cd TokenDog
xcodebuild -project TokenDog.xcodeproj -scheme TokenDog -configuration Release -derivedDataPath build/Xcode build
open build/Xcode/Build/Products/Release/TokenDog.app
```

## 数据与隐私

- **本地存储**：没有服务器，不收集使用统计。汇总后的账本保存在本机的单个 SQLite 文件中。
- **只读记录**：对各工具的原始记录只读不写。对话正文不写入账本，只在打开会话详情时按需读取。
- **按需联网**：仅在刷新已开启的额度、获取汇率或更新模型价目时联网，均可在设置中关闭。
- **加密凭据**：API Key 和登录令牌加密保存在本机数据库中，仅发往对应官方域名，不写入日志或导出文件。

## 进阶配置

<details>
<summary>Google One、Antigravity 与 Gemini Apps 配置说明</summary>

在「设置 → 联网额度」分别启用 **Antigravity** 和 **Google AI credits**。TokenDog 使用本机已登录的 `agy`（1.1.11 或更高版本）读取模型组的额度窗口和账户积分余额。应用运行期间沿用全局刷新间隔，默认每 5 分钟一次。点击 Gemini Apps 行内的「Google One」，或从额度页的 Google AI credits 卡片进入，可以填写会员页显示的套餐、个人或家庭范围、续订日及价格。只有确认 `agy` 与当前档案属于同一账户时，才勾选将后续额度记录归入该档案。

**Gemini Apps** 有独立的连接入口。用户可以在本机安全输入框填写自己网页会话的 Cookie。TokenDog 将其加密保存在本机，仅向 `gemini.google.com` 发送固定的网页额度查询，显示该账户返回的五小时和每周用量。会话失效后请重新连接。该查询来自网页内部实现，字段可能随网页更新，可在同一账户的官方页面对照读数：[Gemini Apps 额度页](https://gemini.google.com/usage)。

要离线查看两个 `agy` 报告，可在终端导出 JSON，在「Google One · Google AI」选择实际查看时间后一次导入两个文件。关闭相应来源的自动读取后，额度卡显示导入的报告：

```sh
agy -p /usage --output-format json > antigravity-usage.json
agy -p /credits --output-format json > antigravity-credits.json
```

已有自定义 `agy` 状态栏的用户也可以选择由状态栏更新模型额度。在当前状态栏脚本读取标准输入的位置，可用以下片段将额度字段写到本机文件（示例依赖 `jq`，最后一行把相同输入交给原有状态栏命令，请换成自己的命令），随后在 TokenDog 的「选择状态栏导出」中选中生成的 `quota.json`：

```sh
input=$(cat)
(
  umask 077
  dir="$HOME/.config/tokendog"
  mkdir -p "$dir" || exit 1
  tmp=$(mktemp "$dir/quota.XXXXXX") || exit 1
  trap 'rm -f "$tmp"' EXIT
  printf '%s' "$input" | jq -ce 'select(.product == "antigravity" and (.quota | type) == "object") | {product, plan_tier, quota: (.quota | with_entries(.value |= {remaining_fraction, reset_time, disabled})), observed_at: (now | todateiso8601)}' > "$tmp" && mv "$tmp" "$dir/quota.json"
)
printf '%s' "$input" | /path/to/original-statusline
```

本机 token 记录可在「设置 → 数据来源」选择 Antigravity。支持已识别的 CLI 和 IDE 会话数据库；同一响应跨目录出现时只计一次，未能核对的思考 token 分项保留为空。

Antigravity 额度卡按所选模型组和周期显示同期本地 token 与 API 等价值。Gemini 组与 Argon 组分别统计，Other 组统计已识别的 Claude 和 GPT 模型。当前窗口可直接使用 `agy` 报告中的重置时间和周期，关联账户后已保存的窗口可用于查看历史同期用量。

Gemini 的 API 等价值使用 Google 公布的 Standard 单价，按请求日期匹配。通用模型按文本 token 估算，支持的语音合成和转录型号按各自的输入、输出 token 单价估算。`gemini-4-argon-trial` 与 `gemini-4-argon` 共用正式 API 价目，账本保留试用型号原名。Antigravity 记录的模型名带路由变体或推理强度后缀（如 `-tiered`、`-thinking`、`-low`、`-high`）且没有对应价目时，去掉末尾后缀按原厂官方价目估算，账本保留原名。Antigravity 不记录缓存写入，Claude 模型的缓存写入按 0 估算并在价格状态中注明。可在「设置 → 模型价目」点击来源核对单价：[Google Gemini API 官方定价](https://ai.google.dev/gemini-api/docs/pricing)。

</details>

## 技术栈

界面使用 Swift 6、SwiftUI、AppKit 和 Swift Charts。核心库 `TokenDogCore` 由 Swift Package Manager 管理，负责读取工具记录、汇总用量和计算估值。账本使用系统 SQLite，压缩日志由随包编译的 Zstandard 解码器读取。

## 许可证

TokenDog 采用 GNU 通用公共许可证第 3 版（`GPL-3.0-only`）。你可以使用、修改和分发 TokenDog；分发修改版时须按 GPLv3 授权整个修改版，分发应用程序时须按许可证规定向接收者提供对应的源代码。详见 [LICENSE](LICENSE)。

应用图标和菜单栏标记采用 MIT 许可证，未安装客户端时显示的来源标志取自 Simple Icons（CC0 1.0），随包提供的 Zstandard 解码器采用 BSD 三条款许可证。[图标许可](App/Main/AppIcon-LICENSE.txt) · [来源标志说明](App/Main/BrandMarks-NOTICE.txt) · [Zstandard 许可](Sources/CZstd/LICENSE)
