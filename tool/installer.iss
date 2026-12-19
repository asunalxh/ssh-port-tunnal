; Inno Setup 脚本：把 build\windows\x64\runner\Release 打成 Windows 安装包。
; 由 tool/build_windows.ps1 或 CI 调用 ISCC 编译。
; 版本号通过 /DMyAppVersion=x.y.z 传入，缺省 0.0.0。

#define MyAppName "SSH Tunnal"
#define MyAppPublisher "asunalxh"
#define MyAppURL "https://github.com/asunalxh/ssh-port-tunnal"
#define MyAppExeName "ssh_tunnal.exe"

#ifndef MyAppVersion
  #define MyAppVersion "0.0.0"
#endif

[Setup]
; AppId 一经确定就不要改，否则会被当成另一个程序，无法覆盖升级。
AppId={{7C1B9E42-5A3D-4F86-9B2E-2D6A4C81E0F3}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppUpdatesURL={#MyAppURL}/releases
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=..\dist
OutputBaseFilename=ssh-tunnal-setup-win-x64-v{#MyAppVersion}
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
; 默认装到当前用户（无需管理员、不弹 UAC），也允许用户选择为所有用户安装。
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
; 安装/卸载时检测并关闭旧进程，由下方 [Run] 统一重启，避免 Restart Manager 重复拉起。
CloseApplications=yes
CloseApplicationsFilter=*.exe,*.dll
RestartApplications=no

[Languages]
; 只用 Inno Setup 内置的默认语言；ChineseSimplified.isl 并非官方内置，
; 引用了会导致编译失败。
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[Code]
procedure TerminateRunningApp();
var
  ResultCode: Integer;
  Attempts: Integer;
  KilledAny: Boolean;
begin
  // 旧版本应用启用了防关闭拦截（点击关闭缩小到托盘/悬浮窗），或以 --headless 在后台运行，
  // Windows Restart Manager 发送 WM_CLOSE 无法将其退出。
  // 这里在覆盖文件前主动强制结束全部旧进程并等待系统释放文件句柄。
  KilledAny := False;
  for Attempts := 1 to 10 do
  begin
    if not Exec(
      ExpandConstant('{sys}\taskkill.exe'),
      '/F /T /IM {#MyAppExeName}',
      '',
      SW_HIDE,
      ewWaitUntilTerminated,
      ResultCode
    ) then
      Break;

    // taskkill 返回非 0（通常 128）表示当前已没有正在运行的旧进程。
    if ResultCode <> 0 then
      Break;

    KilledAny := True;
    Sleep(300);
  end;
  if KilledAny then
    Sleep(200);
end;

function InitializeSetup(): Boolean;
begin
  if WizardSilent() then
    TerminateRunningApp();
  Result := True;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  // 用户在最终确认页点击「安装」后立即关闭旧进程，避免 Restart Manager 报无法关闭。
  if CurPageID = wpReady then
    TerminateRunningApp();
  Result := True;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  TerminateRunningApp();
  Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  TerminateRunningApp();
  Result := True;
end;
