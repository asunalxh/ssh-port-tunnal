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

> 说明：这里实现的是本地转发（`ssh -L` 语义），效果是「本机可以直接访问被穿透端的服务」。
> 若确实需要 `ssh -R`（让服务端反向访问本机端口），改动点在
> `lib/core/ssh_session.dart` 的 `TunnelRuntime._handle` 与 `_syncTunnels`。

## 目录结构

```
lib/
  main.dart                     入口：无 GUI 参数、窗口初始化
  app.dart                      MaterialApp + 托盘 / 窗口生命周期
  theme.dart                    深色 Material 3 主题
  models.dart                   配置、端口规则、凭据模型
  data/store.dart               持久化（SharedPreferences + 安全存储）
  core/
    remote_scanner.dart         扫描命令 + ss/netstat/lsof 输出解析
    ssh_session.dart            SSH 连接、扫描、隧道运行时、自动重连
    autostart.dart              开机自启与平台判断
  state/controller.dart         应用级状态（配置列表、全局开关）
  ui/
    home_page.dart              连接列表
    detail_page.dart            单条连接的隧道详情
    settings_page.dart          设置（独立页面：主题 / 启动 / 端口）
    profile_sheet.dart          新建 / 编辑连接
    widgets.dart                动画组件（呼吸状态点、玻璃卡片、交错入场、渐变头像）
test/
  remote_scanner_test.dart      端口扫描解析单元测试
  ui_smoke_test.dart            首页 / 详情页 / 设置页 / 主题渲染测试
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

- Linux 桌面：`libsecret-1-dev`（flutter_secure_storage 依赖）。
- Android：需要 JDK 17+（设置 `JAVA_HOME`）以及 Android SDK 的
  `cmdline-tools` 组件，`minSdkVersion >= 23`。

## 打包 Windows 程序

```powershell
# 1. 生成图标（已生成过，改图标时才需要；仅 Windows 可跑）
#    windows/runner/resources/app_icon.ico —— exe 与窗口图标
#    assets/tray.ico / tray.png            —— 托盘图标
#    macos/.../AppIcon.appiconset/*.png    —— macOS 应用图标
pwsh -File tool/gen_icons.ps1

# 2. 编译 release
.\flutter\bin\flutter.bat build windows --release

# 3. 组装分发目录并打 zip
$rel = "build\windows\x64\runner\Release"
$stage = "dist\ssh-tunnal-win-x64"
Remove-Item dist -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Copy-Item "$rel\*" $stage -Recurse -Force
Copy-Item README.md "$stage\README.md" -Force
Compress-Archive -Path $stage -DestinationPath "dist\ssh-tunnal-win-x64-v1.0.0.zip" -Force
```

产物约 12 MB（解压后约 29 MB），绿色免安装：解压后直接运行
`ssh-tunnal-win-x64\ssh_tunnal.exe`。整个目录必须一起分发，
`data\` 与各 `*_plugin.dll` 缺一不可。

需要开始菜单 / 卸载项时，可自行用 Inno Setup 或 NSIS 包一层，
把 `dist\ssh-tunnal-win-x64` 整个目录作为安装内容即可。

## 打包 macOS 程序

macOS 应用**必须在 macOS 上构建**（Flutter 不支持交叉编译），Windows / Linux 上
只能准备工程与资源。工程已就绪，在 Mac 上执行：

```bash
# 一次性：安装 Xcode 命令行工具
xcode-select --install

# 依赖（插件走 Swift Package Manager，不需要 CocoaPods）
./flutter/bin/flutter pub get

# 编译
./flutter/bin/flutter build macos --release

# 产物
# build/macos/Build/Products/Release/SSH Tunnal.app
```

分发前需要签名与公证（否则 Gatekeeper 会拦截）：

```bash
# 签名（替换成自己的证书名）
codesign --deep --force --options runtime \
  --sign "Developer ID Application: Your Name (TEAMID)" \
  "build/macos/Build/Products/Release/SSH Tunnal.app"

# 打包 dmg
hdiutil create -volname "SSH Tunnal" -srcfolder \
  "build/macos/Build/Products/Release/SSH Tunnal.app" \
  -ov -format UDZO dist/ssh-tunnal-macos-v1.0.0.dmg

# 公证
xcrun notarytool submit dist/ssh-tunnal-macos-v1.0.0.dmg \
  --apple-id <your@apple.id> --team-id <TEAMID> --password <app-specific-pw> --wait
xcrun stapler staple dist/ssh-tunnal-macos-v1.0.0.dmg
```

macOS 相关配置：

- `macos/Runner/Configs/AppInfo.xcconfig` —— `PRODUCT_NAME = SSH Tunnal`、
  `PRODUCT_BUNDLE_IDENTIFIER = com.asunalxh.sshTunnal`，按需修改。
  改 bundle id 会让已有的钥匙串条目与偏好设置失效。
- `macos/Runner/Release.entitlements` / `DebugProfile.entitlements` —— 已开启
  `network.client`（SSH 出站）与 `network.server`（本地监听隧道端口）。
  **这两项缺一个应用就完全不可用**：前者建不了 SSH 连接，后者绑不了本地端口。
- 部署目标 `MACOSX_DEPLOYMENT_TARGET = 12.0`。
- 应用图标已替换为项目图标（`tool/gen_icons.ps1` 生成）。

## GitHub Actions 自动打包

`.github/workflows/build.yml`，四个 job：

| job | runner | 作用 |
| --- | --- | --- |
| `check` | ubuntu-latest | `flutter analyze` + `flutter test`，失败则后面全部不跑 |
| `windows` | windows-latest | 构建并打包 `ssh-tunnal-win-x64-<日期>.zip` |
| `macos` | macos-latest | 构建、ad-hoc 签名，产出 `.zip` 与 `.dmg` |
| `release` | ubuntu-latest | 仅在推送 `v*` tag 时运行，把产物挂到 GitHub Release |

触发方式：推送到 `main`、向 `main` 提 PR、在 Actions 页手动 `workflow_dispatch`，
或推送 tag：

```bash
git tag v1.0.0 && git push origin v1.0.0
```

产物在对应 run 页面的 Artifacts 里下载（`v*` tag 则直接出现在 Release 里）。

需要注意的点：

- Flutter 版本通过 `env.FLUTTER_VERSION` 固定（当前 `3.47.4`），升级时同步改。
- Windows 带插件构建需要符号链接权限，workflow 里已加一步开启开发者模式；
  runner 通常本身就是管理员，因此该步失败也不阻塞。
- **macOS 产物只有 ad-hoc 签名**，用户首次打开需要右键「打开」，或执行
  `xattr -dr com.apple.quarantine "SSH Tunnal.app"`。要做正式分发，
  需要配置 Developer ID 证书与公证（见上一节），并把证书放进
  Repository secrets。
- `macos-latest` 是 arm64 机器，产物为 arm64。若要支持 Intel Mac，
  需在 `ARCHS="arm64 x86_64"` 下用 `xcodebuild` 做 universal 构建，
  或另加一个 `macos-13`（x86_64）的 matrix 条目。
- 打 macOS 包用的 `ditto` 不能换成普通 `zip`，否则会丢掉
  `.app` 内的符号链接与可执行权限。

## 无 GUI 运行

桌面端支持 `--headless`：

```bash
ssh_tunnal --headless      # 只建立隧道，不显示窗口
ssh_tunnal                 # 正常 GUI
```

托盘菜单提供「显示主界面 / 连接全部 / 断开全部 / 退出」。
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
- 详情页每个端口都可以单独开关；点地址可复制 `127.0.0.1:端口`，
  长按可修改本地监听端口（本地端口被占用时会自动改用空闲端口）。
- 「重新扫描」随时刷新端口列表，已消失的端口会自动下线。
- 默认仅监听 `127.0.0.1`；需要局域网访问可在「高级设置」里改绑 `0.0.0.0`
  （注意安全风险）。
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

## 安全

- 密码 / 私钥 / 私钥口令存于系统安全存储（Keychain / Keystore / libsecret），
  不写入普通配置文件。
- 首次连接采用 TOFU：记住主机指纹，指纹变化时直接拒绝连接。
- 除主动修改外，隧道默认只绑定本机回环地址。

## 已知限制

- 需要在服务端具备执行 `ss`/`netstat`/`lsof` 的权限；非 root 时进程名可能为空。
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
