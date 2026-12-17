import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_tunnal/core/ssh_config_parser.dart';

void main() {
  test('解析 ~/.ssh/config，忽略通配符并保留完整字段', () {
    const sample = '''
# 全局配置
Host *
  ServerAliveInterval 60

Host home-nas
  HostName 192.168.1.20
  Port 2222
  User admin
  IdentityFile ~/.ssh/id_ed25519

Host dev-box prod-box
  HostName 10.0.0.5 # 行尾注释
  User=ubuntu
''';
    final entries = parseSshConfigText(sample, fallbackUser: 'root');
    expect(entries.length, 3);

    expect(entries[0].alias, 'home-nas');
    expect(entries[0].hostName, '192.168.1.20');
    expect(entries[0].port, 2222);
    expect(entries[0].user, 'admin');
    expect(entries[0].identityFile, '~/.ssh/id_ed25519');

    expect(entries[1].alias, 'dev-box');
    expect(entries[1].hostName, '10.0.0.5');
    expect(entries[1].port, 22);
    expect(entries[1].user, 'ubuntu');

    expect(entries[2].alias, 'prod-box');
    expect(entries[2].hostName, '10.0.0.5');
  });
}
