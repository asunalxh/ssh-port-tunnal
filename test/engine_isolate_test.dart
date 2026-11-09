import 'dart:async';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:ssh_tunnal/core/ssh_engine.dart';
import 'package:ssh_tunnal/models.dart';

void main() {
  test('后台引擎 isolate 能完成握手并响应 init', () async {
    final receive = ReceivePort();
    final isolate = await Isolate.spawn(
      sshEngineMain,
      <Object>[receive.sendPort],
    );

    SendPort? engine;
    final events = <Map<String, dynamic>>[];
    final gotInit = Completer<void>();
    final gotBeat = Completer<void>();

    receive.listen((dynamic message) {
      final map = (message as Map).cast<String, dynamic>();
      if (map['evt'] == 'ready') {
        engine = map['port'] as SendPort;
        engine!.send(<String, dynamic>{
          'cmd': 'init',
          'profile': SshProfile(
            id: 't',
            name: 'test',
            host: '127.0.0.1',
            username: 'u',
          ).toJson(),
          'defaultOffPorts': <int>[22],
          'idleTimeoutMinutes': 0,
        });
      } else {
        events.add(map);
        if (!gotInit.isCompleted && map['evt'] == 'tunnels') {
          gotInit.complete();
        }
        if (!gotBeat.isCompleted && map['evt'] == 'beat') {
          gotBeat.complete();
        }
      }
    });

    await gotInit.future.timeout(const Duration(seconds: 8));
    expect(engine, isNotNull);
    expect(events.any((e) => e['evt'] == 'tunnels'), isTrue);

    // 主 isolate 靠心跳判断引擎是否还活着，因此引擎必须持续发 beat。
    await gotBeat.future.timeout(const Duration(seconds: 4));
    expect(events.where((e) => e['evt'] == 'beat'), isNotEmpty);

    receive.close();
    isolate.kill(priority: Isolate.immediate);
  });
}
