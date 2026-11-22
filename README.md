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

## 技术栈

界面使用 Swift 6、SwiftUI、AppKit 和 Swift Charts。核心库 `TokenDogCore` 由 Swift Package Manager 管理，负责读取工具记录、汇总用量和计算估值。账本使用系统 SQLite，压缩日志由随包编译的 Zstandard 解码器读取。
