# 代码来源与致谢

ABC下载 的解析和网盘功能建立在 MoyerZhang-Claude 及上游贡献者公开的源码上。感谢他们为链接解析、文件选择、账号管理和下载队列所做的工作。这里列出本次移植采用的具体版本，让读者可以直接对照代码。

## 直接移植的代码

| 项目 | 范围 |
| --- | --- |
| [MoyerZhang-Claude / LinkDownloader](https://github.com/MoyerZhang-Claude/link-downloader) | 桌面版 2.8.1 的 Python / PySide6 解析组件、站点登录、清晰度选择、字幕、任务和历史逻辑。移植内容见 [Parser/app](../Parser/app/)。 |
| [MoyerZhang-Claude / PanDL](https://github.com/MoyerZhang-Claude/cloud-drive-link-parsing) | 通过 LinkDownloader 的 [pan 目录](https://github.com/MoyerZhang-Claude/link-downloader/tree/55027f1f05deae12796dea7dd0111db15f23f673/pan) 引入的 Go 网盘引擎。保留了[上游对继承关系的说明](../Parser/pan/README.md)。 |

LinkDownloader 的基线提交为 [55027f1f05deae12796dea7dd0111db15f23f673](https://github.com/MoyerZhang-Claude/link-downloader/commit/55027f1f05deae12796dea7dd0111db15f23f673)。原项目 Copyright (C) 2026 MoyerZhang-Claude，采用 [GPL-3.0](../Parser/LICENSE)。[原始 README](../Parser/UPSTREAM.md) 记录上游的功能、开发致谢与使用说明，其中 Windows 和 Android 安装步骤适用于原项目。

## Mac 版本的工作

- 用 SwiftUI 和 AppKit 实现主窗口，在下载列表上方完成解析、选集和下载。通过本机进程管道与解析组件配合。
- 在 [Parser](../Parser/) 中适配 macOS 的启动入口、数据目录、网盘后台服务、账号保存、窗口布局和工具查找。[移植记录](../Parser/PORT.md)
- 用 WebKit 实现网页采集，提供 Chromium 和 Firefox 扩展以及本机消息程序。播放列表保留原始位置，网页下载优先采用作品标题。
- 加入本机队列、历史记录管理、文件整理、DMG 制作、更新清单校验和隔离测试。[构建与测试](BUILD.md)

主窗口的下载管理交互参考了 [HarborDrop 用户手册](https://vesslo.top/harbordrop/docs) 和 [1.4.25 发布说明](https://github.com/hjm79/harbordrop-release/releases/tag/v1.4.25)。早期网页媒体工作流也参考过 Downie 的使用方式。这两项属于产品设计参考。此仓库不含上述商业软件的安装包，也不代表上游官方发行。

## 工具与依赖

| 组件 | 用途与资料 |
| --- | --- |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) | 站点提取和媒体处理。[来源和许可](../Resources/Licenses/yt-dlp.txt) |
| [FFmpeg 与 FFprobe](https://ffmpeg.org/) | 分片合并、音视频封装与文件探测。[构建信息](../Resources/Licenses/ffmpeg-build.txt) |
| [PySide6 与 Qt](https://www.qt.io/qt-for-python) | 解析组件和账号对话框。[LGPL-3.0](../Resources/Licenses/LGPL-3.0.txt) |
| Python、Go 依赖与字体 | [依赖清单及许可](../Resources/Licenses/Parser-dependencies.txt) · [字体许可](../Resources/Licenses/Parser-fonts-OFL.txt) |

ABC下载 1.5.2 修改版按 [GPL-3.0](../LICENSE) 发布，不附带担保。上游版权、商标和各依赖的许可继续保留。源代码与安装包均可在 [v1.5.2 发布页](https://github.com/Pawaganti/ABC-Downloader/releases/tag/v1.5.2) 获取。原版 DMG 的第三方工具说明沿用了 1.4.0 的源码包名，本次提供的配套源码版本为 1.5.2。
