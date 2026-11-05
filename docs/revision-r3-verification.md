# TokenDog R3 验收记录

基线为 `20651fc`。本轮调整桌面入口、应用外观与来源配色。负责人回报 R2 的旧凭据迁移、睡眠后刷新以及 X、Devin、Go、GLM、DeepSeek 的额度读取已通过。Cursor 旧式钥匙串备用路径在负责人的机器上没有复现条件，日常使用正常。

## 当前屏幕与几何

- 关闭「显示器具有单独的空间」时选 `NSScreen.screens` 首屏。开启时取前台进程最前方的普通窗口，将它和各屏的 Quartz 全局边界做交集，选重叠面积最大的屏。前台没有可定位窗口时取指针所在屏，再回退首屏。这里只用窗口所有者、层级及几何；这是对活动菜单栏屏幕的推断。[Apple NSScreen](https://developer.apple.com/documentation/appkit/nsscreen)
- 应用激活、窗口成为键窗口、活动空间、显示器配置和唤醒事件触发重选。多屏时另每秒核对一次同一前台应用内的焦点变化。只移动一个现有 NSPanel，移屏时收起，当前屏检测到全屏窗口时隐藏入口。绘制及点击穿透使用相同轮廓。
- 自动模式依据顶部安全区和左右辅助区域选择形状。药丸收起高 32 pt，中央相机间隙为 0。为避开左侧菜单和右侧状态项，药丸在菜单栏与顶部安全区下沿再留 6 pt，菜单栏自动隐藏时仍避开硬件刘海。贴合刘海采用黑底；药丸采用当前主题的卡片底色。强制刘海和强制药丸可在「设置 → 显示」中选择。
- 合成屏幕用例覆盖负坐标、跨屏窗口、关闭独立空间、屏幕移除、无焦点回退和三种形状。实体外接屏切换、拔插、合盖唤醒及实际全屏空间仍由负责人验收，尤其请检查同一应用两扇窗口之间使用键盘切换时，入口是否移到亮起菜单栏的屏幕。

## 主题与外观

「设置 → 显示」中，主题包和外观分别保存。首次启动使用默认包及浅色外观。手动浅色、深色通过 AppKit 应用外观作用于原生窗口和控件，跟随系统时解除应用外观覆盖。应用热切换使用同一个可观测主题设置；烟灰色、暖白色和橙色构成 Absolutely 的主色。浅色强调橙加深以满足文字对比。字体使用 macOS 系统字体。[Anthropic 官方配色参考](https://github.com/anthropics/skills/blob/main/skills/brand-guidelines/SKILL.md#colors)

| 语义色 | 默认浅色 | 默认深色 | Absolutely 浅色 | Absolutely 深色 |
| --- | --- | --- | --- | --- |
| 背景 | `#FFFFFF` | `#111720` | `#FAF9F5` | `#141413` |
| 卡片 | `#FFFFFF` | `#1C2532` | `#FFFEF9` | `#20201E` |
| 次级底色 | `#EDF2F8` | `#293545` | `#E8E6DC` | `#30302C` |
| 边线 | `#CED8E5` | `#404E60` | `#D6D2C6` | `#474640` |
| 正文 | `#152336` | `#EBF2FC` | `#141413` | `#FAF9F5` |
| 次要文字 | `#526276` | `#B5C2D2` | `#615D54` | `#B0AEA5` |
| 强调 | `#2458C6` | `#94B7FF` | `#98432D` | `#F5AA8F` |
| 选中 | `#E4EDFF` | `#273C61` | `#F4E2D9` | `#50362D` |
| 侧栏 | `#F4F7FB` | `#151E2A` | `#F3F1E9` | `#191918` |
| 正常 | `#266897` | `#92BEDC` | `#586D45` | `#B1C89E` |
| 警告 | `#965619` | `#F1B879` | `#8A521C` | `#EDB977` |
| 错误 | `#B33B4A` | `#FF92A1` | `#A03F42` | `#F59896` |
| 总览渐变起点 | `#122F63` | `#172B4E` | `#472D26` | `#372822` |
| 总览渐变终点 | `#215297` | `#284574` | `#774432` | `#57382C` |
| 总览高亮 | `#BAD7FF` | `#BAD7FF` | `#F6C2A8` | `#F6C2A8` |

## 来源色及对比度

固定 RGB 对如下，顺序为浅色／深色。OpenAI `#236EA8 / #79BEFF`，DeepSeek `#193765 / #6489C1`，Cursor `#191A1D / #F3F3F3`，Devin CLI 与 Desktop `#83858B / #C0C3C9`，GLM `#484C54 / #858994`，OpenCode `#7952A5 / #C3A1ED`。预留 Anthropic `#AD5329 / #F3A377`。趋势图、图例、来源分布及服务图标按来源查色，两个 Devin 入口共享厂商色，图例用名称区分。

以下数值来自宿主测试解析的实际颜色，按线性 sRGB 相对亮度计算。正文、次要文字和强调色取背景、卡片、侧栏、次级底色四种组合的最低值；来源色取背景和卡片的最低值。每个数值的单位均为比值（对 1）。

| 项目 | 默认浅色 | 默认深色 | Absolutely 浅色 | Absolutely 深色 |
| --- | ---: | ---: | ---: | ---: |
| 正文 | 14.07 | 11.03 | 14.73 | 12.58 |
| 次要 | 5.54 | 6.87 | 5.24 | 5.96 |
| 强调 | 5.68 | 6.20 | 5.28 | 6.96 |
| codex | 5.43 | 7.81 | 5.15 | 8.26 |
| dsh | 11.83 | 4.33 | 11.23 | 4.58 |
| devinCLI | 3.69 | 8.74 | 3.50 | 9.24 |
| devinDesktop | 3.69 | 8.74 | 3.50 | 9.24 |
| openCode | 5.89 | 7.09 | 5.59 | 7.49 |
| zcode | 8.62 | 4.41 | 8.18 | 4.67 |
| cursor | 17.40 | 13.92 | 16.52 | 14.71 |
| Anthropic | 5.19 | 7.59 | 4.93 | 8.02 |

## 演示截图

当前侧栏有四个入口，「会话与项目」内可以打开项目汇总。每组另截项目汇总，覆盖手册要求的五种工作区内容。用量趋势截图使用本机生成的合成记录，包含全部七种来源。以下链接指向本机验收目录。

**默认 · 浅色**
[总览](../build/verification/r3/default-light-dashboard.png) · [会话与项目](../build/verification/r3/default-light-sessions.png) · [项目汇总](../build/verification/r3/default-light-projects.png) · [模型](../build/verification/r3/default-light-models.png) · [额度](../build/verification/r3/default-light-quota.png) · [显示设置](../build/verification/r3/default-light-settings.png) · [菜单栏](../build/verification/r3/default-light-menu.png) · [药丸](../build/verification/r3/default-light-pill.png) · [七来源趋势](../build/verification/r3/default-light-trend.png)

**默认 · 深色**
[总览](../build/verification/r3/default-dark-dashboard.png) · [会话与项目](../build/verification/r3/default-dark-sessions.png) · [项目汇总](../build/verification/r3/default-dark-projects.png) · [模型](../build/verification/r3/default-dark-models.png) · [额度](../build/verification/r3/default-dark-quota.png) · [显示设置](../build/verification/r3/default-dark-settings.png) · [菜单栏](../build/verification/r3/default-dark-menu.png) · [药丸](../build/verification/r3/default-dark-pill.png) · [七来源趋势](../build/verification/r3/default-dark-trend.png)

**Absolutely · 浅色**
[总览](../build/verification/r3/absolutely-light-dashboard.png) · [会话与项目](../build/verification/r3/absolutely-light-sessions.png) · [项目汇总](../build/verification/r3/absolutely-light-projects.png) · [模型](../build/verification/r3/absolutely-light-models.png) · [额度](../build/verification/r3/absolutely-light-quota.png) · [显示设置](../build/verification/r3/absolutely-light-settings.png) · [菜单栏](../build/verification/r3/absolutely-light-menu.png) · [药丸](../build/verification/r3/absolutely-light-pill.png) · [七来源趋势](../build/verification/r3/absolutely-light-trend.png)

**Absolutely · 深色**
[总览](../build/verification/r3/absolutely-dark-dashboard.png) · [会话与项目](../build/verification/r3/absolutely-dark-sessions.png) · [项目汇总](../build/verification/r3/absolutely-dark-projects.png) · [模型](../build/verification/r3/absolutely-dark-models.png) · [额度](../build/verification/r3/absolutely-dark-quota.png) · [显示设置](../build/verification/r3/absolutely-dark-settings.png) · [菜单栏](../build/verification/r3/absolutely-dark-menu.png) · [药丸](../build/verification/r3/absolutely-dark-pill.png) · [七来源趋势](../build/verification/r3/absolutely-dark-trend.png)

## 提交与验收结果

| 修改 | 本地提交 |
| --- | --- |
| 厂商固定配色、徽标、来源映射测试及合成用量 | `4307516`、`cc9d4ed` |
| 活动屏幕选择、药丸几何、形状偏好、命中区域及合成多屏测试 | `7c705e3` |
| 主题包、手动外观、实时切换与截图矩阵 | `c9a4b82` |

最终通过 99 项 Swift Testing、1 项核心 XCTest 和 69 项 macOS 宿主 XCTest。Release 构建及严格签名验证通过。「显示」页的原生按钮点击测试覆盖深色、跟随系统、浅色与 Absolutely；另一个用例保持同一测试窗口开着，切换两套主题的浅、深模式，从实际位图取样对照同一显示器配置下的 sRGB 色块，并核对保存的设置值。[核心测试](../build/verification/r3/core.log) · [原生测试与对比度原始值](../build/verification/r3/native.log) · [Release 构建](../build/verification/r3/release.log)

此前会话树末次折叠断言在本轮已完成的四次完整宿主运行中均通过。曾出现的其他失败可以定位到截图识字将「共享」识为「共家」、将「速度」识为「逨度」，以及测试直接把经过显示器配置转换的截图通道值与源 RGB 比较。现已按原生页签几何点击并核对额度数值，颜色用同一截图中的标准色块对照。上述现象没有重现会话树的原断言失败，尚不能把其原因归为动画或主线程繁忙。
