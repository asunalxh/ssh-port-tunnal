import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// SSH 密码与私钥的存储方式。
enum SecretStorageMode {
  /// 使用操作系统自带密码管理器（Windows 凭据管理器 / macOS 钥匙串 / Linux 密钥环）。
  system,

  /// 直接以明文 JSON 存储在本地应用数据目录（`secrets.json`）。
  plaintext,
}

/// 操作系统原生密码管理器封装（零外部插件依赖）。
///
/// - **Windows**：调用系统 `advapi32.dll` 凭据管理器（Generic Credential），
///   超长私钥自动分片存储，秘密经 stdin 传入 PowerShell，不出现在命令行参数中。
/// - **macOS**：调用系统 `security`（钥匙串访问），通过 `-i` 标准输入写入。
/// - **Linux**：调用 Freedesktop Secret Service（`secret-tool`，支持 GNOME Keyring / KWallet）。
class SystemCredentialVault {
  /// 单元测试运行在 FakeAsync 环境中，子进程不会完成，测试时可关闭或注入内存桩。
  static bool systemProbe = true;

  /// 测试注入的内存桩（非 null 时完全走内存，不调用真实系统命令）。
  static Map<String, String>? mockStorage;

  static const String _service = 'com.asunalxh.sshTunnal';
  static const int _winChunkSize = 900; // UTF-16LE 900 chars = 1800 bytes < 2560 limit

  static String get platformBackendName {
    if (Platform.isWindows) return 'Windows 凭据管理器';
    if (Platform.isMacOS) return 'macOS 钥匙串（Keychain）';
    if (Platform.isLinux) return 'Linux 系统密钥环（secret-tool）';
    return '系统密码管理';
  }

  /// 检测当前平台是否支持系统密码管理器。
  static Future<bool> isAvailable() async {
    if (mockStorage != null) return true;
    if (!systemProbe) return false;
    if (Platform.isWindows || Platform.isMacOS) return true;
    if (Platform.isLinux) {
      try {
        final res = await Process.run('which', const ['secret-tool'])
            .timeout(const Duration(seconds: 3));
        return res.exitCode == 0;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  static Future<String?> read(String account) async {
    if (mockStorage != null) return mockStorage![account];
    if (!systemProbe) return null;
    if (Platform.isMacOS) return _readMac(account);
    if (Platform.isLinux) return _readLinux(account);
    if (Platform.isWindows) return _readWindows(account);
    return null;
  }

  static Future<void> write(String account, String secret) async {
    if (mockStorage != null) {
      mockStorage![account] = secret;
      return;
    }
    if (!systemProbe) {
      throw StateError('系统密码管理器在当前环境不可用');
    }
    if (Platform.isMacOS) {
      await _writeMac(account, secret);
      return;
    }
    if (Platform.isLinux) {
      await _writeLinux(account, secret);
      return;
    }
    if (Platform.isWindows) {
      await _writeWindows(account, secret);
      return;
    }
    throw UnsupportedError('当前平台不支持系统密码管理器');
  }

  static Future<void> delete(String account) async {
    if (mockStorage != null) {
      mockStorage!.remove(account);
      return;
    }
    if (!systemProbe) return;
    if (Platform.isMacOS) {
      await _deleteMac(account);
    } else if (Platform.isLinux) {
      await _deleteLinux(account);
    } else if (Platform.isWindows) {
      await _deleteWindows(account);
    }
  }

  // ------------------------------------------------------------------ macOS

  static Future<String?> _readMac(String account) async {
    final res = await Process.run(
      'security',
      ['find-generic-password', '-s', _service, '-a', account, '-w'],
    ).timeout(const Duration(seconds: 15));
    if (res.exitCode != 0) return null;
    final raw = (res.stdout as String).trim();
    if (raw.isEmpty) return null;
    try {
      return utf8.decode(base64Decode(raw));
    } catch (_) {
      return raw;
    }
  }

  static Future<void> _writeMac(String account, String secret) async {
    // 编码为纯 ASCII Base64，避免多行 PEM 私钥在 security 交互模式中被截断。
    final encoded = base64Encode(utf8.encode(secret));
    final proc = await Process.start('security', const ['-i']);
    proc.stdin.writeln(
      'add-generic-password -U -s $_service -a "$account" -w "$encoded"',
    );
    await proc.stdin.close();
    final err = await proc.stderr.transform(utf8.decoder).join();
    final code = await proc.exitCode.timeout(const Duration(seconds: 15));
    if (code != 0) {
      throw StateError('写入 macOS 钥匙串失败：${err.trim()}');
    }
  }

  static Future<void> _deleteMac(String account) async {
    await Process.run(
      'security',
      ['delete-generic-password', '-s', _service, '-a', account],
    ).timeout(const Duration(seconds: 10)).catchError(
          (_) => ProcessResult(0, 0, '', ''),
        );
  }

  // ------------------------------------------------------------------ Linux

  static Future<String?> _readLinux(String account) async {
    final res = await Process.run(
      'secret-tool',
      ['lookup', 'service', _service, 'account', account],
    ).timeout(const Duration(seconds: 10));
    if (res.exitCode != 0) return null;
    final out = res.stdout as String;
    return out.isEmpty ? null : out;
  }

  static Future<void> _writeLinux(String account, String secret) async {
    final proc = await Process.start(
      'secret-tool',
      [
        'store',
        '--label=SSH Tunnal ($account)',
        'service',
        _service,
        'account',
        account,
      ],
    );
    proc.stdin.write(secret);
    await proc.stdin.close();
    final err = await proc.stderr.transform(utf8.decoder).join();
    final code = await proc.exitCode.timeout(const Duration(seconds: 15));
    if (code != 0) {
      throw StateError(
        '写入 Linux 系统密钥环失败（请确认已安装 libsecret-tools / secret-tool）：${err.trim()}',
      );
    }
  }

  static Future<void> _deleteLinux(String account) async {
    await Process.run(
      'secret-tool',
      ['clear', 'service', _service, 'account', account],
    ).timeout(const Duration(seconds: 10)).catchError(
          (_) => ProcessResult(0, 0, '', ''),
        );
  }

  // ---------------------------------------------------------------- Windows

  static String _winTarget(String account, int chunk) =>
      'SSH_Tunnal/$account#$chunk';

  static const String _winCredTypeDef = r'''
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class SshTunnalCred {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct CREDENTIAL {
    public uint Flags;
    public uint Type;
    public string TargetName;
    public string Comment;
    public long LastWritten;
    public uint CredentialBlobSize;
    public IntPtr CredentialBlob;
    public uint Persist;
    public uint AttributeCount;
    public IntPtr Attributes;
    public string TargetAlias;
    public string UserName;
  }

  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  public static extern bool CredWriteW([In] ref CREDENTIAL cred, [In] uint flags);

  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  public static extern bool CredReadW(string target, uint type, uint flags, out IntPtr credPtr);

  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  public static extern bool CredDeleteW(string target, uint type, uint flags);

  [DllImport("advapi32.dll", SetLastError = false)]
  public static extern void CredFree(IntPtr buffer);

  public static void Write(string target, string user, string secret) {
    byte[] bytes = Encoding.UTF8.GetBytes(secret);
    IntPtr blob = Marshal.AllocCoTaskMem(bytes.Length);
    try {
      Marshal.Copy(bytes, 0, blob, bytes.Length);
      CREDENTIAL cred = new CREDENTIAL {
        Type = 1,
        TargetName = target,
        UserName = user,
        CredentialBlobSize = (uint)bytes.Length,
        CredentialBlob = blob,
        Persist = 2
      };
      if (!CredWriteW(ref cred, 0)) {
        throw new Exception("CredWriteW failed: " + Marshal.GetLastWin32Error());
      }
    } finally {
      Marshal.FreeCoTaskMem(blob);
    }
  }

  public static string Read(string target) {
    IntPtr ptr;
    if (!CredReadW(target, 1, 0, out ptr)) return null;
    try {
      CREDENTIAL cred = (CREDENTIAL)Marshal.PtrToStructure(ptr, typeof(CREDENTIAL));
      if (cred.CredentialBlobSize == 0 || cred.CredentialBlob == IntPtr.Zero) return "";
      byte[] bytes = new byte[cred.CredentialBlobSize];
      Marshal.Copy(cred.CredentialBlob, bytes, 0, (int)cred.CredentialBlobSize);
      return Encoding.UTF8.GetString(bytes);
    } finally {
      CredFree(ptr);
    }
  }

  public static void Delete(string target) {
    CredDeleteW(target, 1, 0);
  }
}
"@
''';

  static Future<String?> _readWindows(String account) async {
    final buf = StringBuffer();
    for (var i = 0; i < 32; i++) {
      final target = _winTarget(account, i);
      final script = '$_winCredTypeDef\n'
          '\$v = [SshTunnalCred]::Read("${_psEscape(target)}"); '
          'if (\$null -ne \$v) { [Console]::Write(\$v) } else { exit 3 }';
      final res = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-Command', script],
      ).timeout(const Duration(seconds: 12));
      if (res.exitCode != 0) break;
      buf.write(res.stdout as String);
    }
    final raw = buf.toString();
    return raw.isEmpty ? null : raw;
  }

  static Future<void> _writeWindows(String account, String secret) async {
    await _deleteWindows(account);
    final chunks = <String>[];
    for (var i = 0; i < secret.length; i += _winChunkSize) {
      final end = (i + _winChunkSize < secret.length)
          ? i + _winChunkSize
          : secret.length;
      chunks.add(secret.substring(i, end));
    }
    if (chunks.isEmpty) chunks.add('');

    for (var i = 0; i < chunks.length; i++) {
      final target = _winTarget(account, i);
      final script = '$_winCredTypeDef\n'
          '\$s = [Console]::In.ReadToEnd(); '
          '[SshTunnalCred]::Write("${_psEscape(target)}", "${_psEscape(account)}", \$s)';
      final proc = await Process.start(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-Command', script],
      );
      proc.stdin.write(chunks[i]);
      await proc.stdin.close();
      final err = await proc.stderr.transform(utf8.decoder).join();
      final code = await proc.exitCode.timeout(const Duration(seconds: 15));
      if (code != 0) {
        throw StateError('写入 Windows 凭据管理器失败：${err.trim()}');
      }
    }
  }

  static Future<void> _deleteWindows(String account) async {
    final targets = List<String>.generate(
      16,
      (i) => '"${_psEscape(_winTarget(account, i))}"',
    ).join(',');
    final script = '$_winCredTypeDef\n'
        'foreach (\$t in @($targets)) { [SshTunnalCred]::Delete(\$t) }';
    await Process.run(
      'powershell',
      ['-NoProfile', '-NonInteractive', '-Command', script],
    ).timeout(const Duration(seconds: 12)).catchError(
          (_) => ProcessResult(0, 0, '', ''),
        );
  }

  static String _psEscape(String value) =>
      value.replaceAll('`', '``').replaceAll('"', '`"').replaceAll(r'$', r'`$');
}
