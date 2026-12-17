import 'dart:io';

/// 桌面平台（支持系统级自启动与托盘）。
bool get isDesktop =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// 是否以「无 GUI」模式启动（仅后台转发，不显示窗口）。
bool parseHeadlessFlag(List<String> args) =>
    args.contains('--headless') || args.contains('-H');

/// 开机自启动。
///
/// 直接用系统原生机制实现，不引入额外插件：
/// * Windows  —— `HKCU\...\CurrentVersion\Run` 注册表项
/// * macOS    —— `~/Library/LaunchAgents/*.plist` + `launchctl bootstrap`
/// * Linux    —— `~/.config/autostart/*.desktop`
///
/// 当 [headless] 为 true 时自动带上 `--headless`，实现无界面后台运行。
/// Android 需要在原生层实现前台服务，见 README。
class Autostart {
  /// 是否允许探测 / 改动系统自启项。
  ///
  /// 单元测试运行在 FakeAsync 环境中，子进程调用永远不会完成，因此在测试里关闭。
  static bool systemProbe = true;

  static const String _appName = 'SSH Tunnal';
  static const String _label = 'com.example.ssh_tunnal';

  static String get _home =>
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';

  static String get _executable => Platform.resolvedExecutable;

  static String get _linuxDesktopPath =>
      '$_home/.config/autostart/ssh-tunnal.desktop';

  static String get _macPlistPath =>
      '$_home/Library/LaunchAgents/$_label.plist';

  static const String _windowsRunKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';

  static Future<bool> isEnabled() async {
    if (!systemProbe || !isDesktop) return false;
    try {
      if (Platform.isWindows) {
        final result = await Process.run(
          'reg',
          ['query', _windowsRunKey, '/v', _appName],
        );
        return result.exitCode == 0;
      }
      if (Platform.isMacOS) return File(_macPlistPath).existsSync();
      return File(_linuxDesktopPath).existsSync();
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setEnabled(bool value, {bool headless = true}) async {
    if (!systemProbe || !isDesktop) return false;
    try {
      if (Platform.isWindows) await _setWindows(value, headless: headless);
      if (Platform.isMacOS) await _setMac(value, headless: headless);
      if (Platform.isLinux) await _setLinux(value, headless: headless);
    } catch (_) {
      return false;
    }
    return isEnabled();
  }

  // -------------------------------------------------------------- Windows

  static Future<void> _setWindows(bool value, {required bool headless}) async {
    if (value) {
      final cmd = headless ? '"$_executable" --headless' : '"$_executable"';
      await Process.run('reg', [
        'add',
        _windowsRunKey,
        '/v',
        _appName,
        '/t',
        'REG_SZ',
        '/d',
        cmd,
        '/f',
      ]);
    } else {
      await Process.run('reg', [
        'delete',
        _windowsRunKey,
        '/v',
        _appName,
        '/f',
      ]);
    }
  }

  // ---------------------------------------------------------------- Linux

  static Future<void> _setLinux(bool value, {required bool headless}) async {
    final file = File(_linuxDesktopPath);
    if (!value) {
      if (file.existsSync()) await file.delete();
      return;
    }
    await file.parent.create(recursive: true);
    final execLine =
        headless ? 'Exec="$_executable" --headless' : 'Exec="$_executable"';
    await file.writeAsString(
      '[Desktop Entry]\n'
      'Type=Application\n'
      'Name=$_appName\n'
      'Comment=SSH 自动端口转发\n'
      '$execLine\n'
      'Terminal=false\n'
      'X-GNOME-Autostart-enabled=true\n',
    );
  }

  // ----------------------------------------------------------------- macOS

  static Future<void> _setMac(bool value, {required bool headless}) async {
    final file = File(_macPlistPath);
    final uid = Process.runSync('id', ['-u']).stdout.toString().trim();
    if (!value) {
      if (uid.isNotEmpty) {
        await Process.run('launchctl', ['bootout', 'gui/$uid', _macPlistPath]);
      }
      if (file.existsSync()) await file.delete();
      return;
    }
    if (uid.isNotEmpty && file.existsSync()) {
      // 更新参数前先卸载旧项，避免 bootstrap 返回已加载错误。
      await Process.run('launchctl', ['bootout', 'gui/$uid', _macPlistPath]);
    }
    await file.parent.create(recursive: true);
    final headlessArg = headless ? '    <string>--headless</string>\n' : '';
    await file.writeAsString(
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
      '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
      '<plist version="1.0">\n'
      '<dict>\n'
      '  <key>Label</key><string>$_label</string>\n'
      '  <key>ProgramArguments</key>\n'
      '  <array>\n'
      '    <string>$_executable</string>\n'
      '$headlessArg'
      '  </array>\n'
      '  <key>RunAtLoad</key><true/>\n'
      '</dict>\n'
      '</plist>\n',
    );
    if (uid.isNotEmpty) {
      await Process.run('launchctl', ['bootstrap', 'gui/$uid', _macPlistPath]);
    }
  }
}
