# TokenDog 官网

在本目录运行 `make export`，或在仓库根目录运行 `make -C website export`。页面源码在 `src/`，导出时从应用资产目录复制官方图标及其许可。导出仅使用 Make 和系统文件工具。

将 `dist/` 中的全部内容复制到个人服务器的网站目录，保留 `assets/` 的相对位置，默认首页设为 `index.html`。可以部署到域名根目录，也可以部署到以斜杠结尾的子路径。页面无需 JavaScript、后端服务或外部字体。

下载按钮直接访问 [最新版 macOS 安装包](https://github.com/xinyang20/TokenDog/releases/latest/download/TokenDog.dmg)。每次发布时，将适用于 Apple 芯片的磁盘映像以固定名称 `TokenDog.dmg` 上传到 GitHub 上标记为 Latest 的正式 Release。访客可在仓库和发行附件公开后下载；以后更新版本时无需修改官网。
