# SSH Tunnal

跨平台 SSH 自动端口转发客户端，支持 Windows / macOS / Linux / Android。

登录远端主机后自动扫描其监听端口并建立本地隧道（`ssh -L` 语义），无需手写繁琐的转发参数，开箱即用。

```
本机 / 局域网设备 ──▶ 本地端口 ──▶ [SSH 加密通道] ──▶ 远端监听端口
```

## 核心特性

- **自动扫描与智能过滤**：连接后自动识别远端监听端口（`ss` / `netstat` / `lsof`），默认跳过管理端口 `22` 与系统临时端口（`≥ 32768`），可按端口独立开关、备注、置顶或添加手动静态规则。
- **三栏桌面控制台**：左侧快速切换「节点工作台 / 全局隧道总览 / 全局诊断日志」，支持卡片与紧凑列表双视图、实时流量波形与延迟监控，以及应用内和系统托盘全场景右键快捷菜单。
- **迷你桌面悬浮窗**：可一键切换为置顶迷你悬浮条，支持 `85% / 100% / 115% / 130%` 缩放菜单、拖拽记位，以及快捷展开控制节点与复制/打开活动端口。
- **灵活的密钥存储**：SSH 密码与私钥支持 **系统密码管理**（Windows 凭据管理器 / macOS 钥匙串 / Linux 密钥环）与 **直接明文存储**（`secrets.json`）两种模式，切换时自动迁移现有凭据。
- **高性能与高可用**：SSH 连接、加解密与转发独立运行在后台 Isolate；优先协商 ChaCha20-Poly1305 / AES-CTR；具备控制面 + 数据面双层存活探测、睡眠唤醒恢复与指数退避重连。
- **实用效率工具**：支持一键导入 `~/.ssh/config`、快捷加载 `~/.ssh/` 私钥、保存前测试连接、允许局域网访问、定时自动扫描、配置 JSON 备份与应用内检查更新。

## 快速开始

需要 Flutter `3.44+`（仓库 CI 使用 `3.47.4`）：

```bash
flutter pub get
flutter analyze
flutter test
flutter run -d windows   # 或 macos / linux
```

桌面端支持无界面后台启动（开机自启按设置决定是否附带 `--headless`）：

```bash
ssh_tunnal --headless    # 后台运行，可从系统托盘唤醒
```

## 本地打包

```powershell
# Windows（生成绿色 zip 与 Inno Setup 安装包，输出至 dist/）
pwsh -File tool/build_windows.ps1
```

```bash
# macOS（需在 macOS 上执行，生成 zip 与 dmg，输出至 dist/）
bash tool/build_macos.sh
```

> macOS 未配置 Developer ID 时使用 ad-hoc 签名，首次打开可在「应用程序」右键选择「打开」，或执行 `xattr -dr com.apple.quarantine "/Applications/SSH Tunnal.app"`。

## 安全说明

- **主机指纹**：首次连接采用 TOFU 机制记住指纹，变更时弹窗确认；可在设置页管理或清除已信任主机。
- **凭据存储**：默认本地明文 `secrets.json`（免系统弹窗），可在设置页或编辑连接时一键切换为系统密码管理（自动迁移并清理旧数据）。
- **监听范围**：隧道默认仅监听 `127.0.0.1`；开启「允许局域网访问」后监听 `0.0.0.0`，建议仅在可信网络使用。

## 快捷键（桌面端）

| 快捷键 | 功能 |
| --- | --- |
| `Ctrl/Cmd + N` | 新建连接 |
| `Ctrl/Cmd + R` | 重新扫描当前节点端口 |
| `Ctrl/Cmd + Shift + M` | 切换悬浮窗模式 |
| `Ctrl/Cmd + ,` | 打开设置 |
