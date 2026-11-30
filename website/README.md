# TokenDog 官网

在本目录运行 `make export`，或在仓库根目录运行 `make -C website export`。页面源码在 `src/`：简体中文首页是 `src/index.html`，英文页是 `src/en/index.html`，两页共用 `src/style.css`，页头互相链接。导出时从应用资产目录复制官方图标及其许可。导出仅使用 Make 和系统文件工具。

将 `dist/` 中的全部内容复制到个人服务器的网站目录，保留 `en/` 和 `assets/` 的相对位置，默认首页设为 `index.html`。可以部署到域名根目录，也可以部署到以斜杠结尾的子路径。页面无需 JavaScript、后端服务或外部字体，浅色和深色外观跟随访客系统设置。

`src/assets/shots/zh/` 与 `src/assets/shots/en/` 是应用演示模式（`-TokenDogDemo` 使用的合成数据）的界面截图，分浅色和深色两套，以 WebP 格式保存。界面有明显变化时需要重新截图：用临时 XCTest 在演示数据下渲染 `MainWindow` 各页、`StatusPanel` 和分享卡片并导出 PNG，英文版运行 `xcodebuild test` 时加 `-testLanguage en -testRegion en_US`，再用 `cwebp -q 84` 转换，主窗口按 1180×760 点、2 倍像素导出。截图中不得出现真实账本、账户或会话内容。

下载按钮直接访问 [最新版 macOS 安装包](https://github.com/xinyang20/TokenDog/releases/latest/download/TokenDog.dmg)。每次发布时，将适用于 Apple 芯片的磁盘映像以固定名称 `TokenDog.dmg` 上传到 GitHub 上标记为 Latest 的正式 Release。访客可在仓库和发行附件公开后下载；以后更新版本时无需修改官网。
