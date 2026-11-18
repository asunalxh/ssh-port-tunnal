# SSH Tunnal

跨平台 SSH 自动端口转发客户端（Windows / macOS / Linux / Android）。

登录被穿透端后，客户端会在**被穿透端本地**执行扫描命令找出所有监听端口，
再按规则把端口映射到本机 `127.0.0.1`，默认开启全部端口，可逐条调整。

## 为什么在服务端扫描

客户端通常无法直接连通服务端的绝大多数端口（防火墙 / 仅监听 127.0.0.1），
所以扫描动作必须发生在服务端本地。客户端只负责通过 SSH 通道执行命令、
解析结果并建立隧道。

## 工作原理

1. `SSHClient` 连接被穿透端（密码或私钥认证，主机指纹采用 TOFU 信任）。
2. 执行内置扫描命令：依次尝试
   `ss -Htlnp` → `ss -tlnp` → `ss -tln` → `netstat -tlnp` → `netstat -tln` →
   `netstat -an` → `lsof -nP -iTCP -sTCP:LISTEN`，取第一个能列出监听端口的工具；
   非 POSIX shell（Windows OpenSSH 默认 cmd）时退回 `netstat -ano`。
3. 解析出端口号 / 绑定地址 / 进程名，合并进配置里的端口规则。
4. 对每个启用的端口在本机绑定监听，有连接进来时就通过 SSH 打开一条
   到服务端 `绑定地址:端口` 的直连通道并双向转发。

```
  本机应用 ──▶ 127.0.0.1:PORT ──▶ [SSH 通道] ──▶ 被穿透端 127.0.0.1:PORT
```

SSH 客户端、端口转发和加解密全部运行在**后台 isolate**（`lib/core/ssh_engine.dart`），
主 isolate 只负责界面和接收状态/流量快照，因此大流量传输时界面不会被拖慢。

> 说明：这里实现的是本地转发（`ssh -L` 语义），效果是「本机可以直接访问被穿透端的服务」。
> 若确实需要 `ssh -R`（让服务端反向访问本机端口），改动点在
> `lib/core/ssh_engine.dart` 的 `_Tunnel._handle` 与 `_syncTunnels`。

## 目录结构

```
lib/
  main.dart                     入口：无 GUI 参数、窗口初始化
  app.dart                      MaterialApp + 托盘 / 窗口生命周期
  theme.dart                    深色 Material 3 主题
  models.dart                   配置、端口规则、凭据模型
  version.dart                  应用版本（构建时经 --dart-define 注入）
  data/store.dart               持久化（SharedPreferences + 本地凭据文件）
  core/
    remote_scanner.dart         扫描命令 + ss/netstat/lsof 输出解析
    ssh_session.dart            主 isolate 代理：下发命令、接收状态/流量快照
    ssh_engine.dart             后台 isolate：SSH 连接、扫描、隧道转发（不阻塞 UI）
    updater.dart                检查 GitHub Release / 下载并启动安装包
    autostart.dart              开机自启与平台判断
  state/controller.dart         应用级状态（配置列表、全局开关）
  ui/
    home_page.dart              连接列表
    detail_page.dart            单条连接的隧道详情
    settings_page.dart          设置（主题 / 启动 / 端口 / 更新）
    profile_sheet.dart          新建 / 编辑连接
    widgets.dart                动画组件（呼吸状态点、玻璃卡片、交错入场、渐变头像）
test/
  remote_scanner_test.dart      端口扫描解析单元测试
  ui_smoke_test.dart            首页 / 详情页 / 设置页 / 主题渲染测试
tool/
  build_windows.ps1             Windows 编译 + zip + Inno Setup 安装包
  installer.iss                 Inno Setup 安装包脚本
  build_macos.sh                macOS 编译 + 签名 + zip/dmg
  gen_icons.ps1                 各平台图标 / 托盘图标生成
assets/tray.png, tray.ico       托盘图标
```

## 界面约定

- **主题**：浅色 / 深色两套，默认跟随系统，可在设置页切换。
  颜色统一走 `AppPalette`（`ThemeExtension`），用 `context.palette` 取用，
  UI 里不写死色值。
- **中文字重**：全局只用 `w400` / `w700` 两档，并由 `AppTheme` 把 Material
  默认文字主题里的 `w500` / `w600` 一并归一。
  原因是 Windows 的微软雅黑、Linux 常见中文字体基本只有 Regular / Bold 两档，
  请求中间字重时拉丁字符用真实字重、中文回退到 Regular，同一行会出现
  「粗细不一致」；同时通过 `fontFamilyFallback` 指定各平台的中文字体。
  层级改用字号与颜色表达。

## 快速开始

Flutter SDK 已解压在 `./flutter`，直接用该路径下的可执行文件即可
（建议把 `flutter/bin` 加进 PATH，并移出项目目录以免被一起打包/索引）：

```powershell
.\flutter\bin\flutter.bat pub get
.\flutter\bin\flutter.bat analyze
.\flutter\bin\flutter.bat test
.\flutter\bin\flutter.bat run -d windows
```

构建产物：

```powershell
.\flutter\bin\flutter.bat build windows --release
.\flutter\bin\flutter.bat build macos   --release
.\flutter\bin\flutter.bat build linux   --release
.\flutter\bin\flutter.bat build apk     --release
```

### Windows 环境要求

带插件的项目在 Windows 上需要符号链接权限，否则会报
`Building with plugins requires symlink support`。二选一：

1. **推荐**：开启开发者模式（设置 → 系统 → 开发者选项），或
2. 以管理员身份运行终端，或
3. 无管理员权限时，把插件目录预先建成 junction（Flutter 检测到已存在就跳过创建）：
   ```powershell
   $deps = Get-Content .flutter-plugins-dependencies -Raw | ConvertFrom-Json
   foreach ($plat in 'windows','linux') {
     $root = "$plat\flutter\ephemeral\.plugin_symlinks"
     if (-not (Test-Path "$plat\flutter")) { continue }
     New-Item -ItemType Directory -Force -Path $root | Out-Null
     foreach ($p in $deps.plugins.$plat) {
       $link = Join-Path $root $p.name
       if (-not (Test-Path -LiteralPath $link)) {
         New-Item -ItemType Junction -Path $link -Target $p.path.TrimEnd('\') | Out-Null
       }
     }
   }
   ```
   注意：此后不要再执行 `flutter pub get`（它会以 `force` 重建并清空 junction）。

### 其他平台要求

- Android：需要 JDK 17+（设置 `JAVA_HOME`）以及 Android SDK 的
  `cmdline-tools` 组件，`minSdkVersion >= 23`。

## 打包 Windows 程序

推荐直接用脚本：它会编译、打绿色 zip，并在安装了 Inno Setup 时生成安装包。

```powershell
# 生成图标（改动图标时才需要）
pwsh -File tool/gen_icons.ps1

# 编译 + 打 zip + 生成安装包（版本号取 pubspec.yaml，可 -Version 覆盖）
pwsh -File tool\build_windows.ps1
```

产物（`dist\`）：

- `ssh-tunnal-win-x64-v<版本>.zip` —— 绿色免安装包，解压后运行
  `ssh-tunnal-win-x64\ssh_tunnal.exe`
- `ssh-tunnal-setup-win-x64-v<版本>.exe` —— Inno Setup 安装包（开始菜单 /
  桌面快捷方式 / 卸载项），默认装到当前用户目录，无需管理员权限

> 安装包需要 Inno Setup：未安装时脚本会跳过安装包步骤。
> 下载：https://jrsoftware.org/isdl.php（CI 上用 `choco install innosetup`）。
> 编译脚本在 `tool/installer.iss`。

手工等价步骤：

```powershell
.\flutter\bin\flutter.bat build windows --release --dart-define=APP_VERSION=1.8.7
# 绿色目录 + zip 见 tool\build_windows.ps1
# 安装包：ISCC.exe /DMyAppVersion=1.8.7 tool\installer.iss
```

绿色包解压后约 29 MB，整个目录必须一起分发，`data\` 与各 `*_plugin.dll`
缺一不可。

## 应用内检查更新

设置页「更新」区块可以：
- 「检查更新」：读取 GitHub Release 最新版本并和当前版本比较；
- 「下载并安装」：把对应平台的安装包（Windows `.exe` / macOS `.dmg`）下载到
  临时目录后拉起安装。

仓库为私有时，匿名 API 会返回 404，需要在同区块「设置 Token」里填一个具备
repo 读取权限的 GitHub Token；公开仓库可留空。

## 打包 macOS 程序

macOS 应用**必须在 macOS 上构建**（Flutter 不支持交叉编译），Windows / Linux 上
只能准备工程与资源。工程已就绪，在 Mac 上执行：

```bash
# 一次性：安装 Xcode 命令行工具
xcode-select --install

# 依赖（插件走 Swift Package Manager，不需要 CocoaPods）
# 下文用 flutter 表示已在 PATH 中的 Flutter；若用仓库内 SDK，
# 换成 ./flutter/bin/flutter 即可。
flutter pub get

# 编译 + 签名 + 打包 zip/dmg（脚本会自动取 pubspec 版本号）
bash tool/build_macos.sh
# 也可指定版本： bash tool/build_macos.sh 1.8.7
```

脚本产出（`dist/`）：

- `ssh-tunnal-macos-arm64-v<版本>.zip` —— 直接压缩的 `.app`
- `ssh-tunnal-macos-arm64-v<版本>.dmg` —— 标准安装镜像：左侧 app、右侧
  `Applications` 快捷方式，并附带「安装说明.txt」，拖进去即完成安装

**安装到 Mac**：打开 dmg，把「SSH Tunnal」拖到「Applications」。
未配置 Developer ID 时脚本用 ad-hoc 签名，直接双击会被 Gatekeeper 拦截，
按镜像内「安装说明.txt」操作即可：

1. 在「应用程序」里右键点 SSH Tunnal → 「打开」→ 再点「打开」；
2. 若提示「已损坏/无法验证开发者」，执行
   `xattr -dr com.apple.quarantine "/Applications/SSH Tunnal.app"` 后重开。

签名与公证（脚本已内置，按需通过环境变量开启）：

```bash
# 正式签名 + 公证（替换成自己的证书名与 notarytool profile）
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="my-notary-profile" \
bash tool/build_macos.sh 1.8.7

# 只做 ad-hoc（本机可用）：不带环境变量运行即可
bash tool/build_macos.sh
```

> 对外分发建议走 Developer ID + 公证；否则每台机器都要手动放行。
> notarytool profile 用 `xcrun notarytool store-credentials` 创建。

macOS 相关配置：

- `macos/Runner/Configs/AppInfo.xcconfig` —— `PRODUCT_NAME = SSH Tunnal`、
  `PRODUCT_BUNDLE_IDENTIFIER = com.asunalxh.sshTunnal`，按需修改。
  改 bundle id 会让已有的偏好设置目录失效。
- `macos/Runner/Release.entitlements` / `DebugProfile.entitlements` —— 已开启
  `network.client`（SSH 出站）与 `network.server`（本地监听隧道端口）。
  **这两项缺一个应用就完全不可用**：前者建不了 SSH 连接，后者绑不了本地端口。
- 部署目标 `MACOSX_DEPLOYMENT_TARGET = 12.0`。
- 应用图标已替换为项目图标（`tool/gen_icons.ps1` 生成）。
- 凭据**不使用系统钥匙串**：密码 / 私钥写在 App 数据目录的 `secrets.json`
  （见 `lib/data/store.dart`）。这样避免了 macOS 上因 ad-hoc 签名每次重编都
  弹「xxx 想访问钥匙串」的问题。文件只做了一层轻量混淆（非加密），
  安全性依赖沙盒容器的目录权限；若日后改用 Developer ID 正式签名，
  可换回钥匙串存储以提升安全性。

## 无 GUI 运行

桌面端支持 `--headless`：

```bash
ssh_tunnal --headless      # 只建立隧道，不显示窗口
ssh_tunnal                 # 正常 GUI
```

托盘菜单：`显示主界面`、`节点`（子菜单，每个连接一个复选项，勾选=已连接，
点击即单独连接/断开该节点）、`全部连接`、`全部断开`、`退出`。菜单会随连接
状态自动刷新；点击菜单外部会正常收起。

桌面端为**单实例**运行：用进程级独占文件锁判断（进程退出/崩溃自动释放，
不占用端口），重复启动会把已有窗口唤到前台。
在「设置」中可开启：

- **开机自启动**：直接使用系统原生机制，无需额外插件——
  Windows 写 `HKCU\...\CurrentVersion\Run` 注册表项；
  macOS 写 `~/Library/LaunchAgents/com.example.ssh_tunnal.plist` 并 `launchctl bootstrap`；
  Linux 写 `~/.config/autostart/ssh-tunnal.desktop`。
  三者都会自动带上 `--headless`。
- **自启动时无界面运行**：后台建立隧道，可从托盘唤醒。
- **关闭窗口时最小化到托盘**：仅桌面端生效。

## Android 说明

Android 上「无 GUI 运行」需要前台服务，当前工程默认没有，
需手动补充（否则进程会被系统回收）：

`android/app/src/main/AndroidManifest.xml`：

```xml
<receiver android:name=".BootReceiver" android:exported="true">
  <intent-filter>
    <action android:name="android.intent.action.BOOT_COMPLETED" />
  </intent-filter>
</receiver>
<service
  android:name=".TunnelService"
  android:foregroundServiceType="dataSync"
  android:exported="false" />
```

```xml
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC" />
<uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />
<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
```

`BootReceiver` 收到开机广播后启动 `TunnelService`，`TunnelService` 内通过
MethodChannel 调用 Dart 侧的 `main(['--headless'])` 完成隧道建立。
在此之前，Android 端可使用 GUI 手动连接（应用退到后台时隧道会随进程一起结束）。

## 使用说明

- 新建连接后点开关或卡片进入详情页连接；连接成功后自动扫描。
- 详情页每个端口都可以单独开关；点地址可复制当前可用的地址（默认
  `127.0.0.1:端口`，开启局域网访问后为 `本机IP:端口`），
  长按可修改本地监听端口（本地端口被占用时会自动改用空闲端口）。
- 端口卡片会按窗口宽度自适应多列排布；点卡片上的 ↗ 按钮可用系统浏览器
  直接打开 `http://127.0.0.1:端口`。
- 「重新扫描」随时刷新端口列表，已消失的端口会自动下线。
- 默认仅监听 `127.0.0.1`；在连接编辑页打开「允许局域网访问」后会监听
  `0.0.0.0`，同一局域网设备可用「本机IP:端口」访问。开启后需在系统防火墙
  放行本程序，请仅在可信网络使用（会把这些端口暴露给局域网）。
- 断线后按 2s / 3s / 5s / 8s / 13s / 21s 指数退避自动重连。

## 设置

设置是独立页面（右上角齿轮进入），不是抽屉：

- **外观**：主题选择 跟随系统 / 浅色 / 深色。
- **启动**：开机自启动、自启动时无界面运行、关闭窗口时最小化到托盘。
- **端口**：**默认关闭的端口**，默认 `22`。扫描到这些端口时不会自动开启转发，
  避免把 SSH 管理口本身也映射出来，也省掉本地 22 端口冲突。
  只影响**之后新发现**的端口，已经存在的手动开关不会被覆盖；
  可用「恢复默认（22）」一键还原。
- **连接**：全部连接 / 全部断开。
- **空闲断开**：所有转发端口连续没有任何数据达到设定时长后，自动断开 SSH
  连接且不再自动重连（需要手动再连）。可选 关闭 / 5 / 10 / 30 / 60 / 120 分钟，
  默认关闭。

## 安全

- 密码 / 私钥 / 私钥口令写在 App 数据目录的 `secrets.json`，**不使用系统
  钥匙串**。文件仅做轻量混淆（非加密），请依赖操作系统的账户权限保护它。
- 首次连接采用 TOFU：记住主机指纹，指纹变化时拒绝并弹窗确认。
- 除主动修改外，隧道默认只绑定本机回环地址；只有在连接编辑页打开
  「允许局域网访问」后才会监听所有网卡。

## 已知限制

- 需要在服务端具备执行 `ss`/`netstat`/`lsof` 的权限；非 root 时进程名可能为空。
- SSH 加解密由纯 Dart 实现。客户端优先协商 ChaCha20-Poly1305，其次 AES-CTR；
  若服务端只支持 AES-GCM，受库中 GCM 实现限制，吞吐会明显下降。
- Android 开机自启与后台常驻需要按上方补充原生代码。
- 暂不支持跳板机 / ProxyJump、SOCKS 代理与 `-R` 反向转发。

## 本地验证状态

| 项目 | 结果 |
| --- | --- |
| `flutter analyze` | No issues found |
| `flutter test` | 14 passed（扫描解析 7 + UI / 主题 / 端口默认值 7） |
| `build windows --debug` / `--release` | 均成功 |
| 无 GUI 启动（`--headless`） | 进程稳定运行 |
| GUI 启动（release） | 进程稳定运行 |
| 开机自启注册表写入 / 查询 / 删除 | 通过（路径含空格时引号正确保留） |
| Android 构建 | 未验证：本机缺 JDK 与 `cmdline-tools` |
