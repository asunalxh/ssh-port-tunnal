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
    // 引擎启动与 init 都会推送结构化日志供 UI 日志面板展示。
    expect(events.where((e) => e['evt'] == 'log'), isNotEmpty);

    // 验证手动规则添加
    final gotManual = Completer<Map<String, dynamic>>();
    engine!.send(<String, dynamic>{
      'cmd': 'addManualRule',
      'port': 5432,
      'remoteHost': '192.168.1.50',
      'localPort': 15432,
      'alias': '主库',
    });
    // 等待下一次 tunnels 快照到达
    final deadline = DateTime.now().add(const Duration(seconds: 4));
    while (DateTime.now().isBefore(deadline)) {
      final matched = events.where((e) {
        if (e['evt'] != 'tunnels') return false;
        final list = e['tunnels'] as List<dynamic>? ?? const [];
        return list.any((t) => (t as Map)['remotePort'] == 5432);
      });
      if (matched.isNotEmpty) {
        gotManual.complete(matched.last);
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(gotManual.isCompleted, isTrue);
    final tunnels = (await gotManual.future)['tunnels'] as List<dynamic>;
    final item = (tunnels.firstWhere(
      (t) => (t as Map)['remotePort'] == 5432,
    ) as Map);
    expect(item['remoteHost'], '192.168.1.50');
    expect(item['localPort'], 15432);
    expect(item['alias'], '主库');
    expect(item['manual'], isTrue);

    receive.close();
    isolate.kill(priority: Isolate.immediate);
  });
}
