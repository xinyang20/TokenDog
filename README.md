# TokenDog

TokenDog 是一个开源的 macOS 应用，用来查看 AI 编程工具的 token 用量和订阅额度。它把 Codex、Claude Code、Cursor、Factory Droid 等工具的本机使用记录汇总到 SQLite 账本，让你能看清一个项目用了哪些模型、哪次请求消耗最多，以及订阅额度何时重置。

## 快速开始

运行 TokenDog 需要配备 Apple 芯片的 Mac 和 macOS 14 或更高版本。从源码构建需要支持 Swift 6 的 Xcode。

```sh
git clone https://github.com/xinyang20/TokenDog.git
cd TokenDog
xcodebuild -project TokenDog.xcodeproj -scheme TokenDog -configuration Release -derivedDataPath build/Xcode build
open build/Xcode/Build/Products/Release/TokenDog.app
```

1. **导入用量。** 首次启动时点击「开始扫描」，TokenDog 会读取本机已有的工具记录。如果记录存放在自定义目录，可在「设置 → 数据来源」选择路径并重新扫描。
2. **查看用量。** 在「总览」按日期、项目或来源筛选用量，在「会话」或「请求分析」查看明细。「模型」页的 API 等价值按模型价目估算，实际收费以服务商账单为准。
3. **查看订阅额度（可选）。** 在「设置 → 联网额度」配置所用平台，再到「额度」点击「立即刷新」，查看平台返回的额度和重置时间。想在菜单栏查看这些指标，可在「设置 → 菜单栏与灵动岛」开启。

也可以用合成数据体验界面。在仓库根目录运行以下命令即可打开独立的演示实例。

```sh
open -n build/Xcode/Build/Products/Release/TokenDog.app --args -TokenDogDemo
```

## Google One、Antigravity 与 Gemini Apps

在「设置 → 联网额度」分别启用 **Antigravity** 和 **Google AI credits**。TokenDog 使用本机已登录的 agy（1.1.11 或更高版本）读取模型组的额度窗口和账户积分余额。应用运行期间沿用全局刷新间隔，默认每 5 分钟一次。点击 Gemini Apps 行内的「Google One」，或从额度页的 Google AI credits 卡片进入，可以填写会员页显示的套餐、个人或家庭范围、续订日及价格。只有确认 agy 与当前档案属于同一账户时，才勾选将后续额度记录归入该档案。

**Gemini Apps** 有独立的连接入口。用户可以在本机安全输入框填写自己网页会话的 Cookie。TokenDog 将其加密保存在本机，仅向 `gemini.google.com` 发送固定的网页额度查询，显示该账户返回的五小时和每周用量。会话失效后请重新连接。该查询来自网页内部实现，字段可能随网页更新。可在同一账户的官方页面对照读数。[Gemini Apps 额度页](https://gemini.google.com/usage)

要离线查看两个 agy 报告，可在终端导出 JSON，在「Google One · Google AI」选择实际查看时间后一次导入两个文件。关闭相应来源的自动读取后，额度卡显示导入的报告。

```sh
agy -p /usage --output-format json > antigravity-usage.json
agy -p /credits --output-format json > antigravity-credits.json
```

已有自定义 agy 状态栏的用户也可以选择由状态栏更新模型额度。在当前状态栏脚本读取标准输入的位置，可用以下片段将额度字段写到本机文件。示例依赖 `jq`。最后一行把相同输入交给原有状态栏命令，请换成自己的命令。随后在 TokenDog 的「选择状态栏导出」中选中生成的 `quota.json`。观测时间随交互式 CLI 使用更新。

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

本机 token 记录可在「设置 → 数据来源」选择 Antigravity。支持已识别的 CLI 和 IDE 会话数据库；同一响应跨目录出现时只计一次。未能核对的思考 token 分项保留为空。

Antigravity 额度卡按所选模型组和周期显示同期本地 token 与 API 等价值。Gemini 组与 Argon 组分别统计，Other 组统计已识别的 Claude 和 GPT 模型。当前窗口可直接使用 agy 报告中的重置时间和周期。关联账户后，已保存的窗口可用于查看历史同期用量。

Gemini 的 API 等价值使用 Google 公布的 Standard 单价，按请求日期匹配。通用模型按文本 token 估算，支持的语音合成和转录型号按各自的输入、输出 token 单价估算。项目指定 `gemini-4-argon-trial` 与 `gemini-4-argon` 共用正式 API 价目，账本保留试用型号原名。Antigravity 记录的模型名可能带路由变体或推理强度后缀（如 `-tiered`、`-thinking`、`-low`、`-high`），没有对应价目时去掉末尾后缀，按原厂官方价目估算，账本保留原名。Antigravity 不记录缓存写入，Claude 模型的缓存写入按 0 估算，价格状态注明「缓存写入未记录，按 0 估算」。可在「设置 → 模型价目」点击来源核对单价。[Google Gemini API 官方定价](https://ai.google.dev/gemini-api/docs/pricing)

## 技术栈

界面使用 Swift 6、SwiftUI、AppKit 和 Swift Charts。核心库 `TokenDogCore` 由 Swift Package Manager 管理，负责读取工具记录、汇总用量和计算估值。账本使用系统 SQLite，压缩日志由随包编译的 Zstandard 解码器读取。

## 许可证

TokenDog 采用 GNU 通用公共许可证第 3 版（`GPL-3.0-only`）。你可以使用、修改和分发 TokenDog。分发修改版时，须按 GPLv3 授权整个修改版。分发应用程序时，须按许可证规定向接收者提供对应的源代码。[许可证全文](LICENSE)

应用图标和菜单栏标记采用 MIT 许可证，随包提供的 Zstandard 解码器采用 BSD 三条款许可证。[图标许可](App/Main/AppIcon-LICENSE.txt) · [Zstandard 许可](Sources/CZstd/LICENSE)
