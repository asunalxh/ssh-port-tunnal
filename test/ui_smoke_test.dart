import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ssh_tunnal/app.dart';
import 'package:ssh_tunnal/core/autostart.dart';
import 'package:ssh_tunnal/data/store.dart';
import 'package:ssh_tunnal/models.dart';
import 'package:ssh_tunnal/state/controller.dart';
import 'package:ssh_tunnal/theme.dart';
import 'package:ssh_tunnal/ui/detail_page.dart';
import 'package:ssh_tunnal/ui/home_page.dart';

Future<AppController> buildController(List<SshProfile> profiles) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  if (profiles.isNotEmpty) {
    await prefs.setStringList(
      'profiles',
      profiles.map((p) => p.encode()).toList(),
    );
  }
  final controller = AppController(Store(prefs, const FlutterSecureStorage()));
  await controller.init();
  return controller;
}

Widget wrap(AppController controller, Widget child) {
  return ChangeNotifierProvider<AppController>.value(
    value: controller,
    child: MaterialApp(theme: AppTheme.dark(), home: child),
  );
}

void main() {
  setUpAll(() {
    // FakeAsync 环境下子进程调用不会完成，关闭系统自启探测。
    Autostart.systemProbe = false;
  });

  testWidgets('首页空状态渲染', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);

    await tester.pumpWidget(wrap(controller, const HomePage()));
    await tester.pumpAndSettle();

    expect(find.text('SSH Tunnal'), findsOneWidget);
    expect(find.text('还没有连接'), findsOneWidget);
    expect(find.text('新建连接'), findsWidgets);
  });

  testWidgets('连接卡片与详情页渲染', (tester) async {
    final controller = await buildController([
      SshProfile(
        id: '1',
        name: '家庭服务器',
        host: '10.0.0.2',
        username: 'root',
      )..rules.add(PortRule(remotePort: 8080)),
    ]);
    addTearDown(controller.dispose);

    await tester.pumpWidget(wrap(controller, const HomePage()));
    await tester.pumpAndSettle();

    expect(find.text('家庭服务器'), findsOneWidget);
    expect(find.text('root@10.0.0.2:22'), findsOneWidget);
    expect(find.text('新建连接'), findsWidgets);

    final session = controller.sessions.single;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: DetailPage(session: session, onEdit: () {}, onDelete: () {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('转发端口'), findsOneWidget);
    expect(find.text('连接后自动扫描端口'), findsOneWidget);
    expect(find.text('断开'), findsNothing);
    expect(find.text('连接'), findsOneWidget);
  });

  testWidgets('应用根组件可构建', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);

    await tester.pumpWidget(SshTunnalApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.byType(HomePage), findsOneWidget);
  });

  testWidgets('设置面板可展开', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);

    await tester.pumpWidget(wrap(controller, const HomePage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.settings_rounded));
    await tester.pumpAndSettle();

    expect(find.text('设置'), findsOneWidget);
    expect(find.text('开机自启动'), findsOneWidget);
    expect(find.text('自启动时无界面运行'), findsOneWidget);
  });
}
