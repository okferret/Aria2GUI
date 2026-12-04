# Aria2GUI

aria2 的 macOS 图形界面。原生 WKWebView 外壳 + 本地 web 前端，内嵌 aria2 引擎，开箱即用。

## 功能

- 管理 HTTP(S)、FTP、Magnet 和 BitTorrent 下载，支持批量暂停、继续和清理任务。
- 可启动本机 aria2，也可在设置中连接已有的 JSON-RPC 服务。
- 本地下载会话定期保存，正常退出时会等待应用启动的 aria2 进程结束。
- 下载完成通知带提示音；点击通知会切回应用并定位到对应任务。
- 深色模式跟随系统，界面不依赖 CDN，离线可用。

## 安装和运行

- 需要 macOS 12 或更新版本，支持 Apple Silicon 与 Intel。
- 应用内嵌 aria2 1.37.0（arm64 + x86_64 通用二进制），无需另外安装 aria2 或 Homebrew。应用优先使用内嵌引擎；若应用包内的引擎缺失，会回退到 Homebrew、MacPorts 或 `/usr/local/bin` 下已安装的 aria2。
- 已有 aria2 服务时，可以在「设置」中填写 JSON-RPC 地址（支持 `http://user:pass@host:port/jsonrpc` 形式的基本认证）。默认地址是 `http://localhost:6800/jsonrpc`。同端口只应运行一个 aria2 实例。应用启动的 RPC 只监听本机，不开启跨域；外部浏览器扩展如需访问，应单独配置服务和认证。
- 应用内对 RPC 的请求由原生层代理转发，因此连接远程 aria2 服务不受浏览器跨域限制，对端也无需开启 `--rpc-allow-origin-all`。
- 会话文件存放在用户资料库的「Application Support → Aria2GUI」里。若需恢复旧队列，先退出相关应用，备份新旧会话，再把旧版位于 `/Users/Shared` 的 `aria2.session` 手动复制到该目录。不会覆盖旧会话，也不会自动从共享目录读取。

### 数据目录

```
~/Library/Application Support/Aria2GUI/
├── aria2.conf      # 引擎配置，首次启动生成
└── aria2.session   # 未完成的下载队列，每 10 秒保存
```

### aria2 配置文件

首次启动时，应用会把 [`Aria2GUI/aria2.conf`](Aria2GUI/aria2.conf) 模板写入上述目录。

之后该文件完全由你掌控，升级应用不会覆盖它。菜单栏「Aria2GUI → 打开配置文件…」会打开内置编辑器（保存、重新载入、在 Finder 中显示），改完需重启应用生效；删除它会在下次启动时重新生成默认配置。

可在此调整下载目录（`dir`）、连接数（`split`、`max-connection-per-server`）、速度限制、BT 相关选项、用户代理、日志级别等。RPC 端口、会话文件路径等由应用在命令行强制指定，写在配置文件里不会生效——命令行参数优先级高于配置文件。

### 设置界面

「设置」里的 aria2 全局设置分成五组，改动会同时应用到运行中的进程并写回 `aria2.conf`，重启后依然生效：

| 分组 | 可配置项 |
|---|---|
| 下载与保存 | 下载目录、同时任务数、文件预分配、磁盘缓存；断点续传、完整性校验、同名重命名、允许覆盖 |
| 连接 | 分块数、单服务器连接数、最小分块大小、重试次数、重试间隔、读取超时 |
| 速度限制 | 整体与单任务的上下行限速（`0` 为不限，可写 `5M`） |
| BitTorrent | 监听端口、做种分享率、做种时间、单种子最大节点数；DHT、本地节点发现、跟随种子 |
| 网络与外观 | 用户代理、日志级别、禁用 IPv6 |

保存时若配置文件写入失败，界面会明确提示「已应用到当前会话，但写入配置文件失败」，不会假装成功。

除 aria2 全局设置外，设置弹窗还包含三项应用自身偏好：JSON-RPC 地址（含连接历史）、自动刷新间隔（1/3/5/10 秒或禁用，默认 3 秒）、完成通知开关（默认关闭）。

### 快捷键

| 快捷键 | 功能 |
|---|---|
| `⌘,` | 打开设置 |
| `⌘Q` | 退出 |

其余为系统标准编辑快捷键（`⌘Z` 撤销、`⌘X/⌘C/⌘V` 剪切复制粘贴、`⌘A` 全选）。

## 从源码构建

在 Xcode 中打开 [Aria2GUI.xcodeproj](Aria2GUI.xcodeproj/project.pbxproj)，选择 Aria2GUI 运行；也可在项目根目录执行：

```sh
xcodebuild -project Aria2GUI.xcodeproj -target Aria2GUI -configuration Release SYMROOT="$PWD/build" build
open build/Release/Aria2GUI.app
```

不需要 CocoaPods，也不需要安装 Node.js。jQuery 3.7.1、Bootstrap 5.3.8 和 Bootstrap Icons 1.13.1 已随源码提供；桌面界面不依赖 CDN 或 AppCache。

### 技术栈

| 层 | 实现 |
|---|---|
| 外壳 | AppKit + WKWebView，`WKScriptMessageHandlerWithReply` 做 JS↔原生桥接 |
| 通知 | `UNUserNotificationCenter` |
| 引擎管理 | `NSTask` 启动/终止内嵌 aria2 |
| RPC 转发 | `NSURLSession`，绕过 `file://` 页面的 CORS 限制 |
| 界面 | jQuery 3.7.1 + Bootstrap 5.3.8 + Mustache 模板 |

项目早期基于 [MacGap](https://github.com/MacGapProject) 的 WebView 桥接层，现已替换为原生 WKWebView 实现，`MacGap/` 目录已重命名为 `Aria2GUI/`。

### 内嵌的 aria2

[`Vendor/aria2/aria2c`](Vendor/aria2/aria2c) 由 [aria2 1.37.0 官方源码](https://github.com/aria2/aria2/releases/tag/release-1.37.0) 构建，包含 arm64 和 x86_64 两个架构，只依赖 macOS 系统库。来源、校验值和许可证信息见 [`Vendor/aria2/VERSION.txt`](Vendor/aria2/VERSION.txt) 与 [`Vendor/aria2/COPYING`](Vendor/aria2/COPYING)。

重新生成该二进制：

```sh
curl -fLO https://github.com/aria2/aria2/releases/download/release-1.37.0/aria2-1.37.0.tar.xz
tar -xf aria2-1.37.0.tar.xz
sdk=$(xcrun --sdk macosx --show-sdk-path)
for arch in arm64 x86_64; do
  mkdir -p "build/aria2-vendor/$arch"
  (cd "build/aria2-vendor/$arch" && \
    MACOSX_DEPLOYMENT_TARGET=12.0 CC="xcrun clang -arch $arch" CXX="xcrun clang++ -arch $arch" \
    CXXFLAGS='-O2 -std=c++17' LIBXML2_CFLAGS="-I$sdk/usr/include/libxml2" LIBXML2_LIBS=-lxml2 \
    "$OLDPWD/aria2-1.37.0/configure" --host="$arch-apple-darwin" --with-appletls --with-libxml2 \
    --without-openssl --without-gnutls --without-libgcrypt --without-libnettle --without-libgmp \
    --without-sqlite3 --without-libssh2 --without-libcares --disable-nls && make -j4)
done
mkdir -p Vendor/aria2
lipo -create build/aria2-vendor/{arm64,x86_64}/src/aria2c -output Vendor/aria2/aria2c
```

## 常见问题

**界面显示「本地 aria2 已退出（状态 N）」**
多半是端口 6800 被占用。退出应用后执行 `lsof -ti :6800` 查看占用进程；若为残留的 aria2c，`pkill -f aria2c` 清理后重启应用。需要注意旧版残留进程会一直占着端口，导致新版引擎起不来、界面连的却是旧实例。

**改了配置文件但没生效**
配置只在启动时读取。请在菜单栏选择「退出」，确认 6800 端口空闲后再启动，而不是只关闭窗口。

**需要重置为默认配置**
删除 `~/Library/Application Support/Aria2GUI/aria2.conf`，下次启动会从应用包内的模板重新生成。会话文件 `aria2.session` 可单独保留。

[历史版本下载](https://github.com/yangshun1029/aria2gui/releases)

## With special thanks to:

- [Aria2](http://aria2.sourceforge.net/)
- [YAAW](https://github.com/binux/yaaw)
- [MacGap](https://github.com/MacGapProject)

## Contributors:

[Nick](https://github.com/yangshun1029)

## License

![GPLv3](https://www.gnu.org/graphics/gplv3-127x51.png)

Aria2GUI is licensed under [GNU General Public License](https://www.gnu.org/licenses/gpl.html) Version 3 or later.
