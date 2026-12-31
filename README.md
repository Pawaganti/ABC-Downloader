<div align="center">
  <img src="Extension/Chromium/icon128.png" width="88" height="88" alt="ABC下载 彩虹下载箭头">
  <h1>ABC下载</h1>
  <p>在 Mac 上粘贴链接、选择清晰度，在同一个窗口管理下载。</p>
  <p><strong>macOS 14 及以上 · Apple Silicon · 简体中文</strong></p>
  <p>
    <a href="https://github.com/Pawaganti/ABC-Downloader/releases/download/v1.5.2/ABC-Downloader-1.5.2-AppleSilicon.dmg"><strong>下载 1.5.2 安装包</strong></a> ·
    <a href="https://github.com/Pawaganti/ABC-Downloader/releases/tag/v1.5.2">版本说明与源码</a> ·
    <a href="使用说明.md">使用手册</a> ·
    <a href="Extension/README.md">安装浏览器扩展</a> ·
    <a href="docs/BUILD.md">从源码构建</a>
  </p>
</div>

> **开源致谢**　ABC下载 的桌面解析组件移植自 [MoyerZhang-Claude 的 LinkDownloader（链接解析下载器）](https://github.com/MoyerZhang-Claude/link-downloader)，基于 [2.8.1 的原始提交](https://github.com/MoyerZhang-Claude/link-downloader/tree/55027f1f05deae12796dea7dd0111db15f23f673)。感谢原作者和贡献者开放源码。ABC下载 是独立维护的 macOS 移植项目。[查看代码来源和修改范围](docs/ACKNOWLEDGEMENTS.md)

## 开始使用

1. 下载上方的 **DMG**，打开后将「ABC下载」拖进「应用程序」。升级前请等下载和合并结束，再退出旧版。
2. 在「应用程序」中启动，按 **⌘L** 粘贴链接，按回车解析。选好视频、清晰度或剧集，点「下载所选」。
3. 要从浏览器发送视频，点左下角的拼图，选择「准备浏览器扩展」。安装后刷新视频页，点击扩展图标，在结果中点想保存的视频。有些网页需要先播放几秒。

本版使用本机签名，未经 Apple 公证。请核对下载来源和[文件校验值](https://github.com/Pawaganti/ABC-Downloader/releases/tag/v1.5.2)。无需另装命令行工具，浏览器扩展按需安装。

## 可以做什么

| 使用场景 | 操作与结果 |
| --- | --- |
| 单条视频或文件 | 在主窗口解析并选清晰度，文件直链也可用 ⌘N 新建下载。 |
| 播放列表 | 用合集名建文件夹，按原列表位置编号。只选第 2、5 集时仍保留「第02集」「第05集」。 |
| 网页媒体 | 内置网页采集和扩展可识别媒体。支持的未加密 HLS 分片可合并为 MP4。 |
| 网盘分享 | 粘贴分享内容，按需登录，再从文件树勾选目标。 |
| 整理记录 | 可按来源、类别或选中项清空已结束的记录，并保留本地文件。 |

## 1.5.2 的账号入口

点「解析」右侧的蓝色头像钥匙图标，进入「账号登录」。页面随窗口缩放。主窗口与账号页同步 YouTube 的检查结果，临时无法验证时显示「待确认」。网页采集、解析组件和外部浏览器分别管理登录状态。

<details open>
<summary>查看账号页（使用演示数据）</summary>

![账号登录页显示未登录、已登录和已失效状态，右侧排列登录和退出按钮](docs/accounts.png)
</details>

<details>
<summary>深色外观</summary>

![深色模式下的账号登录页](docs/accounts-dark.png)
</details>

## 兼容性与反馈

- 提供 Chromium 和 Firefox 扩展。Firefox 采用临时加载方式，重启后需重新加载。本版没有 Safari 扩展。
- 可用画质、登录方式和下载权限由各站点决定。请仅保存有权下载的内容。内置 HLS 采集不支持加密流。
- [反馈问题](https://github.com/Pawaganti/ABC-Downloader/issues)时请写明系统版本、应用版本和复现步骤。请勿公开账号、Cookie、带签名的链接或下载队列。

## 源码、参考与许可

- **桌面解析和网盘引擎**来自 [LinkDownloader](https://github.com/MoyerZhang-Claude/link-downloader) 与同一作者的 [PanDL](https://github.com/MoyerZhang-Claude/cloud-drive-link-parsing)。保留[上游原文](Parser/UPSTREAM.md)、[原许可证](Parser/LICENSE)和[移植记录](Parser/PORT.md)。
- **Mac 端**使用 SwiftUI、AppKit 和 WebKit，提供单主窗口、队列管理、浏览器连接与安装包。主窗口交互参考了 [HarborDrop 公开手册](https://vesslo.top/harbordrop/docs)。[详细分工](docs/ACKNOWLEDGEMENTS.md)
- **媒体工具**包括 [yt-dlp](https://github.com/yt-dlp/yt-dlp) 和 [FFmpeg / FFprobe](https://ffmpeg.org/)。[工具版本与来源](Resources/Licenses/README.txt) · [第三方许可文件](Resources/Licenses/)

原项目版权归属为 Copyright (C) 2026 MoyerZhang-Claude。此修改版按 [GNU GPL 第 3 版](LICENSE) 发布，不附带担保。第三方组件保留各自的版权与许可证。
