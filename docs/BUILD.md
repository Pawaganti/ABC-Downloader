# 从源码构建 ABC下载 1.5.2

[返回首页](../README.md) · [代码来源与致谢](ACKNOWLEDGEMENTS.md)


ABC下载是面向 Apple Silicon、macOS 14 及以上的中文下载管理器。主窗口采用 SwiftUI 与 AppKit，链接解析组件基于 [LinkDownloader 2.8.1](https://github.com/MoyerZhang-Claude/link-downloader/tree/55027f1f05deae12796dea7dd0111db15f23f673) 桌面版，使用 PySide6 与 Go。Mac 移植记录和上游许可见 Parser/PORT.md 和 Parser/LICENSE。媒体工具、解析组件、网盘引擎与浏览器扩展随应用一起安装。

## 运行与构建

日常使用只需运行「ABC下载.app」。从源码构建需要带 macOS 26 SDK 的 Command Line Tools 或 Xcode、arm64 Python 3.12 和 Go 1.27（本版使用 1.27.5）。在解压后的项目目录执行以下命令。

```sh
python3.12 -m venv .venv
source .venv/bin/activate
python -m pip install -r Parser/requirements.txt
./Packaging/parser.sh
./build.sh
```

解析组件构建脚本会生成 Vendor/ABCParser.app、Vendor/pan-engine 和 Vendor/ABCSeal。更改 Parser 或 Seal 后请重新运行此脚本，再运行 ./build.sh。首次构建会下载 Go 和 Python 依赖及固定版本的 yt-dlp、ffmpeg 和 ffprobe。后三者会与 Tools.sha256 核对。已有本版应用时，可将包内 Contents/Helpers 中的这三个工具和三个解析组件原样复制进 Vendor，再直接运行 ./build.sh。构建产物为 build/ABC下载.app，使用本机签名。

## 代码结构

| 路径 | 用途 |
| --- | --- |
| Sources/main.swift、Window.swift | AppKit 启动、窗口、菜单栏、下载列表和详情 |
| Sources/Dialogs.swift、Settings.swift | 新建、定时、网页采集、分类和自动化设置 |
| Sources/Store.swift、Models.swift | 状态机、调度、带宽、持久化、暂停恢复、下载请求解析 |
| Sources/BrowserCapture.swift、RenderedMedia.swift、WebFileTransfer.swift | 内置网页、站内登录、页面媒体检测和 WebKit 文件下载 |
| Sources/CaptureSignals.swift、PlayerEvents.swift | 新片场登录框检测、单次恢复和播放器事件监听 |
| Sources/HTTPTransfer.swift | HTTP Range 分段、重试、校验标识和检查点 |
| Sources/StreamTransfer.swift、WebStream.swift | HLS 清单、流选择、分片、AVFoundation 和 FFmpeg 封装 |
| Sources/PageTransfer.swift | 独立 yt-dlp 子进程、媒体进度解析和停止 |
| Sources/Integration.swift、PageScanner.swift | 钥匙串、浏览器注册、文件整理、脚本和站点采集 |
| Bridge/main.swift、Sources/QuickHandoff.swift、Extension | 本机消息进程、Chromium 和 Firefox 扩展 |
| Parser/abc.py、Parser/app | 解析界面、清晰度、字幕、下载队列与历史 |
| Parser/pan、Seal/main.swift | 网盘引擎、钥匙串与加密存储 |
| Packaging | 构建解析组件、安装说明、许可清单与 DMG |
| Resources/Licenses | 第三方工具版本、源代码链接及许可文件 |

## 验证

编译后在项目目录运行以下命令。测试用本地夹具和临时目录，除构建脚本获取依赖外，无需第三方媒体网站。测试驱动使用 Python 3，扩展检查使用 Node 18 或以上。终端中运行的引擎测试不要求安装浏览器扩展。

```sh
python3 Tests/Parser/account_panel.py
python3 Tests/Parser/smoke.py
python3 Tests/Parser/download.py
bash Tests/Parser/drive.sh
"build/ABC下载.app/Contents/Helpers/ABCParser.app/Contents/MacOS/ABCParser" --check-components
python3 Tests/HTTP/test_http.py
python3 Tests/HTTP/test_scanner.py
bash Tests/Capture/run.sh
bash Tests/SignIn/run.sh
python3 Tests/Recovery/test_recovery.py
python3 Tests/PlayerEvents/test_player.py
python3 Tests/RenderedMedia/test_rendered.py
python3 Tests/RenderedMedia/test_work_player.py
python3 Tests/WebFile/run.py
TOOL_DIR="$PWD/build/ABC下载.app/Contents/Helpers" python3 Tests/WebHLS/run.py
python3 Tests/HLS/run.py
python3 Tests/Store/run.py
TOOL_DIR="$PWD/build/ABC下载.app/Contents/Helpers" python3 Tests/Media/run.py
node Tests/Extension/test_extension.cjs
swift Tests/Extension/ResultsLayout.swift
bash Tests/QuickHandoff/run.sh
bash Tests/Setup/run.sh
TOOL_DIR="$PWD/build/ABC下载.app/Contents/Helpers" python3 Tests/BrowserLaunch/run.py
codesign --verify --deep --strict "build/ABC下载.app"
```

网盘 Go 测试请通过 Tests/Parser/drive.sh 执行。这个脚本在每个测试程序旁边放置临时编译的 ABCSeal，使用一次性测试密钥运行实际加解密逻辑。默认测试不读取系统钥匙串，不使用真实账号。

BrowserLaunch 需要已登录的 macOS 图形会话。该测试用模拟的 WebExtension 消息入口连接单独编译的本机程序，通过系统将请求交给临时测试应用。它检查冷启动和运行时发送的六份 MP4 和 HLS 样本，核对原始字节、解码帧与音轨。测试不操作 Chrome，也不改动正式应用的队列。

自动恢复测试使用两个本地端口和编译时生成的测试副本，缩短等待时间，并模拟窗口可见、处于前台。发布版本只允许新片场主站作品路径及其指定的 HTTPS 登录框触发自动刷新。测试不会接触用户的实际登录。

浏览器安装和权限说明见 Extension/README.md。Firefox 版从 Chromium 源文件生成，改动 Chromium 后执行 node Tests/Extension/firefox.cjs。

## 数据约定

主窗口的下载历史和配置存放在 ~/Library/Application Support/TideFetch。解析组件在其 Parser 子文件夹独立管理任务和历史。主窗口的 Parts 只有未完成部分和待落盘文件。每个任务拥有一个 UUID 目录。续传依赖服务器的 Range 支持与可验证的文件版本。单任务分段数和同时下载文件数是两个设置。下载信息可能包含带签名的地址，不应将本地队列直接公开。

采集窗口使用本应用的 WebKit 网站数据存储，用户直接在网站登录。检测脚本在独立的 JavaScript 环境中读取媒体元素和资源地址。采集窗口的 HLS 任务通过 WebKit 取得未加密清单和分片，再将本地文件交给 FFmpeg 封装并验证。跨域播放器媒体优先使用字节范围，需登录的文件使用 WebKit 会话。网站来源只发送域名、协议和非默认端口，不导出浏览器 Cookie。

本机连接支持 ping、add 和 quick。普通 add 链接需要确认。工具栏点击后会打开独立的扩展解析页，按原标签页编号读取结果，刷新时保留原网页关联。新片场作品页若未找到合适的媒体，可通过限定站点与作品编号的 page=1 请求打开主窗口中的播放器页面。新旧入口都需要用户在结果中选择媒体。点单条媒体时，quick 传入单个 HTTP(S) 网址、可选的来源站点和媒体类型，单个媒体还可携带最多 512 字节的 UTF-8 标题。应用独立决定文件后缀，本机程序将请求保存在应用私有目录，向应用发送一个 90 秒内仅可消费一次的随机编号。网页传入的查询参数不能开启免确认模式。下载路径只按本机设置决定，一键任务不执行用户脚本、不安装软件、不附带浏览器 Cookie 或已保存的基本认证。使用隔离本机数据目录的视觉检查编译选项为 CHECK_UI，不会编入正常的应用包。

## 制作安装包

执行 `./build.sh` 生成应用。在构建环境中执行 `python -m pip install dmgbuild`，确保 dmgbuild 位于 PATH。运行 `bash Packaging/make-dmg.sh build` 即可生成带背景、应用程序入口、安装说明和两套浏览器扩展的 DMG。应用内置的媒体工具以 Tools.sha256 为准。发布包为本地签名，没有 Apple 公证。

## 1.4.0 回归与更新

- 用 Node 运行 Tests/Extension/test_extension.cjs。两个浏览器包共用逻辑，改动 Chromium 后运行 node Tests/Extension/firefox.cjs 生成 Firefox 包。
- TOOL_DIR 指向项目 Vendor 目录时，python3 Tests/BrowserLaunch/run.py 在临时目录生成 13 个 4K 和 7 个 1080p 测试任务，逐项核对落盘字节、标题、清晰度和队列。python3 Tests/Store/run.py 同时验证旧记录的保护和独立的解析视图。
- 后台解析服务写入独立的本地 library-v1.json 显示缓存，主窗口在内存合并最近的解析记录与任务。主窗口不向原生队列导入解析记录，不复制登录信息。任务暂停与恢复通过当前会话处理，移除记录由所属引擎按选中 ID 执行。运行 python3 Tests/Parser/library.py 检查这些行为。
- bash Tests/Release/run.sh 测试快捷键注册和离线更新校验。应用使用 Resources/update.pub 验证 update.json 内签名，再校验同目录下对应版本 DMG 的长度与 SHA-256。清单可从本地选择，或按需指定 HTTPS 地址。应用不自动关闭或替换正在运行的实例。
- 打包者可用 swiftc Sources/Updates.swift Packaging/SignRelease.swift -o /tmp/abc-sign 构建签名工具。此源码包只提供公钥。独立发行时请使用自己的项目副本，在新项目移除原发行公钥后，以 umask 077 运行 /tmp/abc-sign 私钥路径 init . 生成新密钥对。私钥路径应在项目和发布目录之外。构建应用及 DMG 后，运行 /tmp/abc-sign 私钥路径 1.5.2 构建目录。只发布 DMG 和生成的 update.json。更换密钥后，原发行版不会认可新的更新清单。

## 1.5.2 账号登录

点击解析栏的「账号登录」直接进入网站和网盘管理，右侧箭头保留 YouTube 快捷操作。登录状态通过应用内管道同步。使用 python3 Tests/Parser/account_panel.py 检查窗口尺寸、主题、关闭与重开、登录状态和按键可见性。

## 1.5.1 主界面与选集

Sources/Inline.swift 通过父子进程管道连接 Parser/app/abc_inline.py。日常解析、登录状态、选集、清晰度和下载列表在同一主页面中操作。Parser/app/series.py 在筛选和并发下载前确定集号与目录。下载库按来源、文件类型、搜索范围或选中项清理历史记录，解析组件按 ID 和快照校验，确认前后新增的记录不参与清理。

在项目的 Python 环境运行 Tests/Parser/series.py、Tests/Parser/forget.py 和 Tests/Parser/inline.py，覆盖编号与同名、保存登录状态、分区清理和本地媒体端到端操作。inline.py 后面可以追加编译后的 ABCParser 可执行文件路径。

## 单主窗口

SwiftUI 的主窗口持有链接输入栏、解析结果和下载队列。网页采集在原窗口上切换，保留解析任务。Finder 和历史版本直接唤起 ABCParser.app 时转交 ABC下载，只有 --inline 后台模式接收主应用的解析命令。账号设置、网盘文件树等按需使用独立对话框。运行 Tests/Parser/single_window.py 检查旧快捷方式、任务控制、记录和设置入口。
