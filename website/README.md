# TokenDog 官网

在本目录运行 `make export`，或在仓库根目录运行 `make -C website export`。页面源码在 `src/`：简体中文首页是 `src/index.html`，英文页是 `src/en/index.html`，两页共用 `src/style.css` 和 `src/release.js`，页头互相链接。导出时先清空 `dist/`，从应用资产目录复制官方图标及其许可，最后删除 `.DS_Store`。导出仅使用 Make 和系统文件工具。

将 `dist/` 中的全部内容复制到个人服务器的网站目录，保留 `en/` 和 `assets/` 的相对位置，默认首页设为 `index.html`。正式地址是 https://tokendog.xinyang20.cn/ ，部署在域名根目录；两页 `<head>` 中的 canonical、hreflang 和 Open Graph 分享信息使用这个完整地址，更换域名或路径时需要同步修改。页面无需后端服务或外部字体。`release.js` 由访客浏览器向 GitHub API 读取最新 Release，在首屏显示版本号和发布日期，同一浏览器会话内只请求一次，读取失败时不显示，不影响其他内容。文字使用访客系统自带的衬线字体（macOS 上为 Iowan Old Style 与宋体），网站不分发字体文件。浅色和深色外观跟随访客系统设置。

`src/assets/shots/zh/` 与 `src/assets/shots/en/` 是应用演示模式（`-TokenDogDemo` 使用的合成数据）的界面截图，分浅色和深色两套，以 WebP 格式保存。界面有明显变化时需要重新截图：用临时 XCTest 在演示数据下渲染 `MainWindow` 各页、`StatusPanel` 和分享卡片并导出 PNG，英文版运行 `xcodebuild test` 时加 `-testLanguage en -testRegion en_US`，再用 `cwebp -q 84` 转换，主窗口按 1180×760 点、2 倍像素导出。截图中不得出现真实账本、账户或会话内容。

`src/assets/social/zh.jpg` 与 `src/assets/social/en.jpg` 是 1200×630 的分享图，从对应语言的 `dashboard-light.webp` 顶部按 1200:630 裁剪后缩放，JPEG 质量 85，截图更新后需一并重新生成。`src/assets/apple-touch-icon.png` 是 180×180 的不透明图标：以 `Design/AppIcon/TokenDog.svg` 为源，把底色改为铺满整个正方形，图形按 1024/876 放大，再用 AppKit 导出。它与应用图标同样使用 MIT 许可。

下载按钮使用固定的[最新版 macOS 安装包地址](https://github.com/xinyang20/TokenDog/releases/latest/download/TokenDog.dmg)。推送到 `main` 的提交中，只要标题完整匹配 `Release V主版本.次版本.修订号`（三个数字字段），GitHub Actions 就从该提交构建 Apple 芯片版应用，把 `TokenDog.dmg` 附加到对应的正式 Release。官网随 Latest 标记指向新版本。应用内的更新提醒读取同一 Release 附带的 `latest.json`，由 `release/updates.json` 生成，不经过官网。安装包目前未经 Apple 公证，两页的安装步骤和常见问题说明了首次打开被拦截时的处理办法，完成公证后应同步删除。
