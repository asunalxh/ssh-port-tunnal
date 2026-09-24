// SSH 认证诊断工具：复现 App 的登录方式，打印认证协商过程。
//
// 用法（在项目根目录）：
//   dart run tool/ssh_probe.dart <host> <port> <user>
// 随后按提示从标准输入粘贴密码（不回显、不进入 shell 历史）。
//
// 说明：这里故意与 lib/core/ssh_session.dart 保持一致的认证配置
// （password + keyboard-interactive），便于定位到底是「服务器没开 password
// 方法」还是「密码本身不对」。
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';

Future<void> main(List<String> args) async {
  if (args.length < 3) {
    stderr.writeln('用法: dart run tool/ssh_probe.dart <host> <port> <user>');
    exit(2);
  }
  final host = args[0];
  final port = int.parse(args[1]);
  final user = args[2];

  stdout.write('密码（直接粘贴后回车，不回显）: ');
  final password = await _readSecret();

  stdout.writeln('--- 连接 $user@$host:$port ---');
  final socket = await SSHSocket.connect(
    host,
    port,
    timeout: const Duration(seconds: 15),
  );

  final client = SSHClient(
    socket,
    username: user,
    onPasswordRequest: () {
      stdout.writeln('[auth] 服务器请求 password，回填已输入密码');
      return password;
    },
    onUserInfoRequest: (request) {
      stdout.writeln(
        '[auth] 服务器请求 keyboard-interactive '
        'name="${request.name}" instruction="${request.instruction}"',
      );
      for (final p in request.prompts) {
        stdout.writeln('[auth]   prompt="${p.promptText}" echo=${p.echo}');
      }
      return request.prompts.map((_) => password).toList();
    },
    onVerifyHostKey: (type, fingerprint) {
      stdout.writeln('[hostkey] $type ${utf8.decode(fingerprint)}');
      return true;
    },
    printDebug: (message) => stdout.writeln('[debug] $message'),
    handshakeTimeout: const Duration(seconds: 15),
    authTimeout: const Duration(seconds: 20),
  );

  try {
    await client.authenticated;
    stdout.writeln('>>> 认证成功');
    await client.close();
    exit(0);
  } catch (e) {
    stdout.writeln('>>> 认证失败: $e');
    await client.close();
    exit(1);
  }
}

Future<String> _readSecret() async {
  final stdin0 = stdin;
  if (!stdin0.hasTerminal) {
    return (await stdin0.transform(utf8.decoder).join()).trim();
  }
  final old = stdin0.echoMode;
  stdin0.echoMode = false;
  try {
    final line = await stdin0.transform(utf8.decoder).transform(const LineSplitter()).first;
    return line;
  } finally {
    stdin0.echoMode = old;
    stdout.writeln();
  }
}
