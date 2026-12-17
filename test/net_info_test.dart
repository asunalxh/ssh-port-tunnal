import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_tunnal/core/net_info.dart';

void main() {
  test('识别回环与局域网绑定地址', () {
    expect(isLoopbackBind(''), isTrue);
    expect(isLoopbackBind('127.0.0.1'), isTrue);
    expect(isLoopbackBind('127.0.0.5'), isTrue);
    expect(isLoopbackBind('localhost'), isTrue);
    expect(isLoopbackBind('::1'), isTrue);
    expect(isLoopbackBind('0.0.0.0'), isFalse);
    expect(isLoopbackBind('::'), isFalse);
    expect(isLoopbackBind('*'), isFalse);
    expect(isLoopbackBind('192.168.1.10'), isFalse);
  });

  test('局域网 IP 挑选优先物理网卡，避免 Docker/WSL 虚拟网桥抢占', () {
    final ip = pickBestLanIpv4(const [
      (name: 'docker0', ip: '172.17.0.1'),
      (name: 'vEthernet (WSL)', ip: '172.25.16.1'),
      (name: 'tailscale0', ip: '100.64.0.5'),
      (name: 'wlan0', ip: '192.168.1.88'),
    ]);
    expect(ip, '192.168.1.88');
  });

  test('仅有虚拟网卡时仍可正常兜底返回', () {
    final ip = pickBestLanIpv4(const [
      (name: 'docker0', ip: '172.17.0.1'),
      (name: 'lo', ip: '127.0.0.1'),
    ]);
    expect(ip, '172.17.0.1');
  });
}
