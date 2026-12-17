import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_tunnal/core/remote_scanner.dart';

void main() {
  group('parseListeningPorts', () {
    test('解析 Linux ss -Htlnp', () {
      final ports = parseListeningPorts(
        'LISTEN 0      128          0.0.0.0:22        0.0.0.0:*    users:(("sshd",pid=812,fd=3))\n'
        'LISTEN 0      511          0.0.0.0:80        0.0.0.0:*    users:(("nginx",pid=900,fd=6))\n'
        'LISTEN 0      4096       127.0.0.1:5432      0.0.0.0:*    users:(("postgres",pid=1010,fd=7))\n'
        'LISTEN 0      128             [::]:22           [::]:*    users:(("sshd",pid=812,fd=4))\n',
      );
      expect(ports.length, 3);
      expect(ports[0].port, 22);
      expect(ports[0].process, 'sshd');
      expect(ports[1].port, 80);
      expect(ports[2].port, 5432);
      expect(ports[2].connectHost, '127.0.0.1');
    });

    test('解析 Linux netstat -tlnp', () {
      final ports = parseListeningPorts(
        'Active Internet connections (only servers)\n'
        'Proto Recv-Q Send-Q Local Address           Foreign Address         State       PID/Program name\n'
        'tcp        0      0 0.0.0.0:22              0.0.0.0:*               LISTEN      812/sshd\n'
        'tcp        0      0 127.0.0.1:3306          0.0.0.0:*               LISTEN      1212/mysqld\n'
        'tcp6       0      0 :::8080                 :::*                    LISTEN      1300/java\n'
        'udp        0      0 0.0.0.0:68              0.0.0.0:*                           610/dhclient\n',
      );
      expect(ports.map((p) => p.port), [22, 3306, 8080]);
      expect(ports[1].process, 'mysqld');
      expect(ports[2].connectHost, '127.0.0.1');
    });

    test('解析 macOS netstat -an', () {
      final ports = parseListeningPorts(
        'Active Internet connections (including servers)\n'
        'Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)\n'
        'tcp4       0      0  127.0.0.1.631          *.*                    LISTEN\n'
        'tcp6       0      0  ::1.5000               *.*                    LISTEN\n'
        'tcp4       0      0  *.5900                 *.*                    LISTEN\n'
        'udp4       0      0  *.5353                 *.*\n',
      );
      expect(ports.map((p) => p.port), [631, 5000, 5900]);
      expect(ports[0].address, '127.0.0.1');
      expect(ports[2].connectHost, '127.0.0.1');
    });

    test('解析 lsof 输出', () {
      final ports = parseListeningPorts(
        'COMMAND   PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME\n'
        'node     1234 user   20u  IPv4 0x1234567890      0t0  TCP 127.0.0.1:3000 (LISTEN)\n'
        'sshd      812 root    3u  IPv4 0x9876543210      0t0  TCP *:22 (LISTEN)\n'
        'Python   2222 user    4u  IPv6 0xabc             0t0  TCP [::1]:8000 (LISTEN)\n',
      );
      expect(ports.map((p) => p.port), [22, 3000, 8000]);
      expect(ports[0].process, 'sshd');
      expect(ports[1].process, 'node');
      expect(ports[2].process, 'Python');
      expect(ports[2].address, '::1');
    });

    test('解析 Windows netstat -ano 并忽略 UDP', () {
      final ports = parseListeningPorts(
        'Active Connections\n'
        '\n'
        '  Proto  Local Address          Foreign Address        State           PID\n'
        '  TCP    0.0.0.0:135            0.0.0.0:0              LISTENING       1024\n'
        '  TCP    127.0.0.1:3306         0.0.0.0:0              LISTENING       5678\n'
        '  UDP    0.0.0.0:5353           *:*                                    1234\n',
      );
      expect(ports.map((p) => p.port), [135, 3306]);
    });

    test('忽略 unix socket 与空输出', () {
      final ports = parseListeningPorts(
        'unix  2      [ ACC ]     STREAM     LISTENING     12345    /run/systemd/private\n'
        'tcp   0      0 0.0.0.0:9000 0.0.0.0:* LISTEN 1/dockerd\n',
      );
      expect(ports.length, 1);
      expect(ports.single.port, 9000);
      expect(ports.single.process, 'dockerd');
      expect(parseListeningPorts(''), isEmpty);
    });

    test('忽略 IPv6 scope 后缀', () {
      final ports = parseListeningPorts(
        'LISTEN 0 4096 127.0.0.53%lo:53 0.0.0.0:*\n',
      );
      expect(ports.single.port, 53);
      expect(ports.single.address, '127.0.0.53%lo');
      expect(ports.single.connectHost, '127.0.0.53');
    });

    test('lsof 中带版本号的进程名（如 python3.11）不会被误解析为端口', () {
      final ports = parseListeningPorts(
        'COMMAND    PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME\n'
        'python3.11 999 user    5u  IPv4 0x1234567890      0t0  TCP 127.0.0.1:8000 (LISTEN)\n'
        'node20.1   888 user   12u  IPv6 0xabcdef          0t0  TCP [::1]:3000 (LISTEN)\n',
      );
      expect(ports.map((p) => p.port), [3000, 8000]);
      expect(ports[0].process, 'node20.1');
      expect(ports[1].process, 'python3.11');
    });

    test('IPv4-mapped IPv6 地址正确规范化为 IPv4', () {
      final ports = parseListeningPorts(
        'LISTEN 0 128 [::ffff:127.0.0.1]:8080 [::]:* users:(("java",pid=10,fd=5))\n'
        'LISTEN 0 128 [::ffff:0.0.0.0]:9090 [::]:* users:(("go",pid=11,fd=6))\n',
      );
      expect(ports.map((p) => p.port), [8080, 9090]);
      expect(ports[0].connectHost, '127.0.0.1');
      expect(ports[1].connectHost, '127.0.0.1');
    });
  });
}
