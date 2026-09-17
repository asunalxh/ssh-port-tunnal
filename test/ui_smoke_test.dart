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
import 'package:ssh_tunnal/ui/settings_page.dart';
import 'package:window_manager/window_manager.dart';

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
    TestWidgetsFlutterBinding.ensureInitialized();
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

    // 空状态必须真正布局出来（宽高非零），且没有布局/渲染异常
    final emptyState = tester.getSize(find.text('还没有连接'));
    expect(emptyState.width, greaterThan(0));
    expect(emptyState.height, greaterThan(0));
    expect(tester.takeException(), isNull);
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
        theme: AppTheme.light(),
        home: DetailPage(session: session, onEdit: () {}, onDelete: () {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('转发端口'), findsOneWidget);
    expect(find.text('连接后自动扫描端口'), findsOneWidget);
    expect(find.text('断开'), findsNothing);
    expect(find.text('连接'), findsOneWidget);
  });

  testWidgets('应用根组件可构建（跟随系统）', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);

    await tester.pumpWidget(SshTunnalApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.byType(HomePage), findsOneWidget);
    expect(controller.themeMode, ThemeMode.system);
  });

  testWidgets('设置是独立页面，含主题与默认关闭端口', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);

    await tester.pumpWidget(wrap(controller, const HomePage()));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.settings_rounded));
    await tester.pumpAndSettle();

    // 独立页面而不是抽屉 / 底部弹层
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(Scaffold), findsOneWidget);

    expect(find.text('跟随系统'), findsOneWidget);
    expect(find.text('浅色'), findsOneWidget);
    expect(find.text('深色'), findsOneWidget);
    expect(find.text('默认关闭的端口'), findsOneWidget);
    expect(find.text('22'), findsOneWidget);
    expect(find.text('开机自启动'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('浅色主题下可正常渲染', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);
    await controller.setThemeMode(ThemeMode.light);

    await tester.pumpWidget(SshTunnalApp(controller: controller));
    await tester.pumpAndSettle();

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.light);
    expect(app.theme!.brightness, Brightness.light);
    expect(app.darkTheme!.brightness, Brightness.dark);
    expect(find.byType(HomePage), findsOneWidget);
    expect(find.text('还没有连接'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('主题模式与默认关闭端口会持久化', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);

    expect(controller.themeMode, ThemeMode.system);
    expect(controller.defaultOffPorts, {22});

    await controller.setThemeMode(ThemeMode.dark);
    await controller.setDefaultOffPorts({22, 3306});

    expect(controller.store.themeMode, ThemeMode.dark);
    expect(controller.store.defaultOffPorts, {22, 3306});
  });

  test('新端口默认关闭列表生效，已有规则不被覆盖', () {
    final profile = SshProfile(id: 'p', name: 'n', host: 'h', username: 'u');
    // 模拟 SshSession._mergePorts 的默认值计算
    const defaultOff = <int>{22};
    bool defaultEnabled(int port) =>
        profile.autoForward && !defaultOff.contains(port);

    expect(
      profile.ensureRule(8080, defaultEnabled: defaultEnabled(8080)).enabled,
      isTrue,
    );
    expect(
      profile.ensureRule(22, defaultEnabled: defaultEnabled(22)).enabled,
      isFalse,
    );

    // 用户手动开启后不会被默认值覆盖
    profile.ensureRule(22).enabled = true;
    expect(
      profile.ensureRule(22, defaultEnabled: defaultEnabled(22)).enabled,
      isTrue,
    );
  });

  test('窗口配置不得设置 backgroundColor', () {
    // 设了它会让 window_manager 在 Windows 上调用
    // SetWindowCompositionAttribute(ACCENT_ENABLE_GRADIENT)，
    // 标题栏被一并重绘，最小化 / 最大化 / 关闭按钮会消失。
    expect(kWindowOptions.backgroundColor, isNull);
    expect(kWindowOptions.titleBarStyle, TitleBarStyle.normal);
    // 默认窗口别太宽
    expect(kWindowOptions.size!.width, lessThanOrEqualTo(900));
    expect(kWindowOptions.minimumSize!.width, lessThanOrEqualTo(720));
  });
}
