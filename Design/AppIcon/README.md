# TokenDog 图标

浅色猎犬侧脸佩戴一条带三格用量刻度的项圈。应用图标的曲线、配色和刻度均在本项目中绘制，矢量源为 [TokenDog.svg](TokenDog.svg)。菜单栏使用独立绘制的单色犬形路径，见 [MenuPanel.swift](../../App/Main/MenuPanel.swift)。这两处图形仅使用几何路径和颜色，无外部图片、字体、商标或上游图标素材。

图标、单色标记及导出的 PNG 使用 MIT 许可，可用于商业分发。复制或分发时保留随附的版权与许可声明。许可文件随 macOS 应用一起打包。[图标许可](../../App/Main/AppIcon-LICENSE.txt)

修改 SVG 后，在仓库根目录执行以下命令即可使用系统 AppKit 重新导出。Xcode 由资产目录中的 10 个尺寸与缩放配置生成应用图标。

```sh
swift Design/AppIcon/render.swift Design/AppIcon/TokenDog.svg App/Main/Assets.xcassets/AppIcon.appiconset
```
