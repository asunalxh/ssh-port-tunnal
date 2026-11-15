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
}
