import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ssh_tunnal/app.dart';
import 'package:ssh_tunnal/core/autostart.dart';
import 'package:ssh_tunnal/core/port_mapping.dart';
import 'package:ssh_tunnal/core/ssh_session.dart';
import 'package:ssh_tunnal/core/window_shape.dart';
import 'package:ssh_tunnal/data/credential_vault.dart';
import 'package:ssh_tunnal/data/store.dart';
import 'package:ssh_tunnal/models.dart';
import 'package:ssh_tunnal/state/controller.dart';
import 'package:ssh_tunnal/theme.dart';
import 'package:ssh_tunnal/ui/context_menu.dart';
import 'package:ssh_tunnal/ui/detail_page.dart';
import 'package:ssh_tunnal/ui/floating_widget.dart';
import 'package:ssh_tunnal/ui/home_page.dart';
import 'package:ssh_tunnal/ui/logs_sheet.dart';
import 'package:ssh_tunnal/ui/port_mapping_dialog.dart';
import 'package:ssh_tunnal/ui/profile_sheet.dart';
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
  final controller = AppController(Store(prefs, null, <String, dynamic>{}));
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
    // FakeAsync 环境下子进程调用不会完成，关闭系统自启与系统密码库探测。
    Autostart.systemProbe = false;
    SystemCredentialVault.systemProbe = false;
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
    expect(find.text('默认关闭临时端口（≥ 32768）'), findsOneWidget);
    expect(find.text('系统密码管理'), findsOneWidget);
    expect(find.text('直接明文存储'), findsOneWidget);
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

  testWidgets('宽屏桌面自动切换主从分栏工作台', (tester) async {
    tester.view.physicalSize = const Size(1024, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = await buildController([
      SshProfile(
        id: 'desk-1',
        name: '研发机',
        host: '10.0.1.9',
        username: 'dev',
      ),
    ]);
    addTearDown(controller.dispose);

    await tester.pumpWidget(wrap(controller, const HomePage()));
    await tester.pumpAndSettle();

    expect(find.byType(DetailPane), findsOneWidget);
    expect(find.text('转发端口'), findsOneWidget);
    expect(find.text('SSH Tunnal'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('PortRule 扩展字段与配置 JSON 导入导出完整往返', () {
    final original = SshProfile(
      id: 'p1',
      name: '生产机',
      host: '10.1.2.3',
      port: 2222,
      username: 'ops',
      autoScanIntervalSeconds: 60,
      rules: [
        PortRule(
          remotePort: 5432,
          localPort: 15432,
          remoteHost: '192.168.10.8',
          alias: '主数据库',
          pinned: true,
          manual: true,
        ),
      ],
    );

    final copied = original.copy();
    expect(copied.autoScanIntervalSeconds, 60);
    expect(copied.rules.single.remoteHost, '192.168.10.8');
    expect(copied.rules.single.alias, '主数据库');
    expect(copied.rules.single.pinned, isTrue);
    expect(copied.rules.single.manual, isTrue);

    final exported = Store.exportProfilesJson([original]);
    final imported = Store.parseImportedProfilesJson(exported);
    expect(imported.length, 1);
    expect(imported.single.name, '生产机');
    expect(imported.single.autoScanIntervalSeconds, 60);
    expect(imported.single.rules.single.alias, '主数据库');
    expect(imported.single.rules.single.manual, isTrue);
  });

  testWidgets('Known Hosts 列表与移除持久化生效', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);

    await controller.store.trustHost('10.0.0.1', 22, 'SHA256:abc123');
    expect(controller.listKnownHosts().length, 1);
    expect(controller.listKnownHosts().single.hostPort, '10.0.0.1:22');

    await controller.forgetKnownHost('10.0.0.1:22');
    expect(controller.listKnownHosts(), isEmpty);
  });

  testWidgets('新建连接表单与诊断日志弹窗可正常渲染', (tester) async {
    final controller = await buildController([
      SshProfile(
        id: 'log-1',
        name: '测试节点',
        host: '10.0.0.8',
        username: 'root',
      ),
    ]);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: ProfileSheet(onSave: (_, __) async {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('新建连接'), findsOneWidget);
    expect(find.text('测试连接'), findsOneWidget);
    expect(find.text('定时自动扫描新端口'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: LogsSheet(session: controller.sessions.single),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('诊断日志 · 测试节点'), findsOneWidget);
    expect(find.text('暂无匹配的日志记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('圆形悬浮球速度展示、展开菜单、缩放切换与完整面板无溢出渲染', (tester) async {
    expect(formatOrbSpeed(0), '0B');
    expect(formatOrbSpeed(512), '512B');
    expect(formatOrbSpeed(1536), '1.5K');
    expect(formatOrbSpeed(128 * 1024), '128K');
    expect(formatOrbSpeed((1.5 * 1024 * 1024).round()), '1.5M');

    final controller = await buildController([
      SshProfile(
        id: 'flt-1',
        name: '云主机',
        host: '10.0.0.5',
        username: 'ops',
        rules: [PortRule(remotePort: 8080, manual: true, alias: 'API')],
      ),
    ]);
    addTearDown(controller.dispose);

    // 1. 圆形悬浮球 85% 缩放（未连接态）
    await controller.setFloatingScale(0.85);
    tester.view.physicalSize =
        floatingWindowSizeFor(FloatingPanelMode.compact, 0.85);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    FloatingPanelMode? lastMode;
    await tester.pumpWidget(
      wrap(
        controller,
        FloatingOverlayView(
          onRestoreMain: () {},
          onModeChanged: (m) => lastMode = m,
          onHideToTray: () {},
          onExit: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('0 B/s'), findsOneWidget);
    expect(find.text('0/1'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 2. 在线态实时速度展示
    final session = controller.sessions.single;
    session
      ..state = LinkState.online
      ..bytesDownPerSec = (1.5 * 1024 * 1024).round()
      ..bytesUpPerSec = 128 * 1024;
    session.tunnels.single.active = true;
    session.traffic.value++;
    controller.notifyListeners();
    await tester.pump();
    expect(find.text('↓1.5M'), findsOneWidget);
    expect(find.text('↑128K'), findsOneWidget);
    expect(find.text('1口'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 3. 单击圆形球展开菜单并切换 115% 缩放
    await tester.tap(find.text('↓1.5M'));
    tester.view.physicalSize =
        floatingWindowSizeFor(FloatingPanelMode.menu, 0.85);
    await tester.pumpAndSettle();
    expect(lastMode, FloatingPanelMode.menu);
    expect(find.text('悬浮窗缩放'), findsOneWidget);
    await tester.tap(find.text('115%'));
    tester.view.physicalSize =
        floatingWindowSizeFor(FloatingPanelMode.menu, 1.15);
    await tester.pumpAndSettle();
    expect(controller.floatingScale, closeTo(1.15, 0.001));
    expect(tester.takeException(), isNull);

    // 4. 从展开菜单进入节点与活动端口完整面板
    await tester.tap(find.text('展开节点与活动端口面板'));
    tester.view.physicalSize =
        floatingWindowSizeFor(FloatingPanelMode.expanded, 1.15);
    await tester.pumpAndSettle();
    expect(lastMode, FloatingPanelMode.expanded);
    expect(find.text('云主机'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows 最小窗口宽度限制下缩小悬浮球不裁切、不溢出', (tester) async {
    final controller = await buildController(const []);
    addTearDown(controller.dispose);
    await controller.setFloatingScale(0.85);

    // 模拟 Windows SM_CXMINTRACK 把 70x70 窗口强制拉宽为 136x70 的场景
    tester.view.physicalSize = const Size(136, 70);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      wrap(
        controller,
        FloatingOverlayView(
          onRestoreMain: () {},
          onModeChanged: (_) {},
          onHideToTray: () {},
          onExit: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('0 B/s'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('悬浮窗展开位置判定：靠右向左展开、靠底向上展开且支持多显示器', () {
    const primary = Rect.fromLTWH(0, 0, 1920, 1040);
    const secondary = Rect.fromLTWH(1920, 0, 2560, 1400);

    // 1. 屏幕左上角：正常向右下展开
    final topLeft = clampFloatingRect(
      anchorRect: const Rect.fromLTWH(40, 40, 82, 82),
      targetSize: const Size(256, 316),
      workArea: primary,
    );
    expect(topLeft.left, 40);
    expect(topLeft.top, 40);
    expect(topLeft.right, lessThanOrEqualTo(primary.right - 8));
    expect(topLeft.bottom, lessThanOrEqualTo(primary.bottom - 8));

    // 2. 屏幕右下角（贴近右边与任务栏）：应向左上展开，绝不出界
    final bottomRight = clampFloatingRect(
      anchorRect: const Rect.fromLTWH(1820, 940, 82, 82),
      targetSize: const Size(308, 384),
      workArea: primary,
    );
    expect(bottomRight.right, lessThanOrEqualTo(primary.right - 8));
    expect(bottomRight.bottom, lessThanOrEqualTo(primary.bottom - 8));
    expect(bottomRight.left, greaterThanOrEqualTo(primary.left + 8));
    expect(bottomRight.top, greaterThanOrEqualTo(primary.top + 8));
    // 右边缘应对齐锚点右侧（1902）而不是被推到屏幕外
    expect(bottomRight.right, closeTo(1902, 0.5));
    expect(bottomRight.bottom, closeTo(1022, 0.5));

    // 3. 锚点略微超出左/上边界时，自动拉回安全边距内
    final outTopLeft = clampFloatingRect(
      anchorRect: const Rect.fromLTWH(-20, -10, 82, 82),
      targetSize: const Size(256, 316),
      workArea: primary,
    );
    expect(outTopLeft.left, primary.left + 8);
    expect(outTopLeft.top, primary.top + 8);

    // 4. 多显示器选择：位于副屏上的圆球应匹配副屏工作区
    final picked = pickWorkAreaForPoint(
      const Offset(4400, 1300),
      const [primary, secondary],
    );
    expect(picked, secondary);

    final secBottomRight = clampFloatingRect(
      anchorRect: const Rect.fromLTWH(4380, 1300, 82, 82),
      targetSize: const Size(308, 384),
      workArea: picked,
    );
    expect(secBottomRight.left, greaterThanOrEqualTo(secondary.left + 8));
    expect(secBottomRight.right, lessThanOrEqualTo(secondary.right - 8));
    expect(secBottomRight.bottom, lessThanOrEqualTo(secondary.bottom - 8));
  });

  testWidgets('桌面三栏工作台可切换全局隧道总览与全局日志', (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = await buildController([
      SshProfile(
        id: 'n1',
        name: '开发机',
        host: '192.168.1.9',
        username: 'dev',
        rules: [PortRule(remotePort: 3000, manual: true, alias: '前端')],
      ),
    ]);
    addTearDown(controller.dispose);

    await tester.pumpWidget(wrap(controller, const HomePage()));
    await tester.pumpAndSettle();

    // 切到全局隧道总览
    await tester.tap(find.byTooltip('全局隧道总览'));
    await tester.pumpAndSettle();
    expect(find.text('全局隧道总览'), findsOneWidget);
    expect(find.text('前端'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 切到全局日志中心
    await tester.tap(find.byIcon(Icons.terminal_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('全局诊断日志'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('scanning 阶段保持 isOnline 为 true，避免 Header 闪烁；SSH 命令与关闭行为持久化正常',
      () async {
    final controller = await buildController([
      SshProfile(
        id: 's1',
        name: 'prod',
        host: '10.0.0.10',
        port: 2222,
        username: 'admin',
      ),
    ]);
    addTearDown(controller.dispose);

    final session = controller.sessions.single;
    session.state = LinkState.scanning;
    expect(session.isOnline, isTrue);
    expect(session.isScanning, isTrue);

    expect(buildSshCommand(session.profile), 'ssh -p 2222 admin@10.0.0.10');

    await controller.setCloseBehavior(CloseWindowBehavior.floating);
    expect(controller.closeBehavior, CloseWindowBehavior.floating);
    expect(controller.store.closeBehavior, 'floating');
  });

  test('临时端口默认识别与关闭开关持久化生效', () async {
    expect(isEphemeralPort(8080), isFalse);
    expect(isEphemeralPort(32767), isFalse);
    expect(isEphemeralPort(32768), isTrue);
    expect(isEphemeralPort(54321), isTrue);

    final controller = await buildController(const []);
    addTearDown(controller.dispose);
    expect(controller.skipEphemeralPorts, isTrue);

    await controller.setSkipEphemeralPorts(false);
    expect(controller.skipEphemeralPorts, isFalse);
    expect(controller.store.skipEphemeralPorts, isFalse);
  });

  test('SSH 密钥在明文存储与系统密码管理间无损迁移', () async {
    final mockVault = <String, String>{};
    SystemCredentialVault.mockStorage = mockVault;
    addTearDown(() => SystemCredentialVault.mockStorage = null);

    final controller = await buildController(const []);
    addTearDown(controller.dispose);

    final profile = SshProfile(
      id: 'sec-1',
      name: '密钥节点',
      host: '10.0.0.99',
      username: 'root',
      authMode: AuthMode.key,
    );
    const secrets = SshSecrets(
      privateKey: '-----BEGIN OPENSSH PRIVATE KEY-----\nTEST\n-----END OPENSSH PRIVATE KEY-----',
      passphrase: 'pass',
    );
    await controller.saveProfile(profile, secrets);

    // 默认明文模式
    expect(controller.secretStorageMode, SecretStorageMode.plaintext);
    expect(mockVault, isEmpty);
    final loadedPlain = await controller.secretsFor('sec-1');
    expect(loadedPlain.privateKey, secrets.privateKey);
    expect(loadedPlain.passphrase, 'pass');

    // 迁移到系统密码管理
    await controller.setSecretStorageMode(SecretStorageMode.system);
    expect(controller.secretStorageMode, SecretStorageMode.system);
    expect(mockVault.containsKey('sec-1'), isTrue);
    final loadedSys = await controller.secretsFor('sec-1');
    expect(loadedSys.privateKey, secrets.privateKey);
    expect(loadedSys.passphrase, 'pass');

    // 迁回明文存储并清理系统密码库
    await controller.setSecretStorageMode(SecretStorageMode.plaintext);
    expect(controller.secretStorageMode, SecretStorageMode.plaintext);
    expect(mockVault, isEmpty);
    final loadedBack = await controller.secretsFor('sec-1');
    expect(loadedBack.privateKey, secrets.privateKey);
  });

  test('端口映射横线表达式解析与跨节点本地端口冲突检测', () async {
    final p1 = parseQuickPortMapping('8080');
    expect(p1, isNotNull);
    expect(p1!.remoteHost, '127.0.0.1');
    expect(p1.remotePort, 8080);
    expect(p1.localPort, isNull);

    final p2 = parseQuickPortMapping('3306-13306 MySQL 主库');
    expect(p2, isNotNull);
    expect(p2!.remotePort, 3306);
    expect(p2.localPort, 13306);
    expect(p2.alias, 'MySQL 主库');

    // 远端主机本身带横线时也能精确识别
    final p3 = parseQuickPortMapping('db-prod.internal:5432-15432 PG');
    expect(p3, isNotNull);
    expect(p3!.remoteHost, 'db-prod.internal');
    expect(p3.remotePort, 5432);
    expect(p3.localPort, 15432);
    expect(p3.alias, 'PG');

    // 横线两侧有空格及全角横线
    final p4 = parseQuickPortMapping('80 - 8080 Web');
    expect(p4, isNotNull);
    expect(p4!.remotePort, 80);
    expect(p4.localPort, 8080);
    expect(p4.alias, 'Web');

    final p5 = parseQuickPortMapping('6379－16379');
    expect(p5, isNotNull);
    expect(p5!.remotePort, 6379);
    expect(p5.localPort, 16379);

    // 向下兼容冒号与箭头写法
    final p6 = parseQuickPortMapping('10.0.0.5:5432:15432');
    expect(p6, isNotNull);
    expect(p6!.remoteHost, '10.0.0.5');
    expect(p6.remotePort, 5432);
    expect(p6.localPort, 15432);

    expect(parseQuickPortMapping('not-a-port'), isNull);
    expect(parseQuickPortMapping('70000-80'), isNull);

    final controller = await buildController([
      SshProfile(
        id: 'n-a',
        name: '节点A',
        host: '10.0.0.1',
        username: 'root',
        rules: [
          PortRule(remotePort: 3306, localPort: 13306, manual: true),
        ],
      ),
      SshProfile(
        id: 'n-b',
        name: '节点B',
        host: '10.0.0.2',
        username: 'root',
      ),
    ]);
    addTearDown(controller.dispose);

    final conflict = findLocalPortConflict(
      controller.sessions,
      localPort: 13306,
      excludeSessionId: 'n-b',
      excludeRemotePort: 3306,
    );
    expect(conflict, isNotNull);
    expect(conflict!.sessionName, '节点A');

    // 排除自身后不应报冲突
    final selfCheck = findLocalPortConflict(
      controller.sessions,
      localPort: 13306,
      excludeSessionId: 'n-a',
      excludeRemotePort: 3306,
    );
    expect(selfCheck, isNull);

    final used = collectUsedLocalPorts(controller.sessions);
    final suggested = suggestAvailableLocalPort(13306, used);
    expect(suggested, isNot(13306));
    expect(used.contains(suggested), isFalse);
  });

  testWidgets('详情页内联添加端口与单端口自定义本地映射弹窗完整交互', (tester) async {
    tester.view.physicalSize = const Size(1100, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = await buildController([
      SshProfile(
        id: 'map-1',
        name: '业务机',
        host: '10.0.0.20',
        username: 'ops',
      ),
    ]);
    addTearDown(controller.dispose);

    await tester.pumpWidget(wrap(controller, const HomePage()));
    await tester.pumpAndSettle();

    // 1. 展开详情页「添加端口」内联条并输入横线表达式添加 3306-13306 MySQL
    await tester.tap(find.text('添加端口'));
    await tester.pumpAndSettle();
    expect(find.byType(QuickAddMappingBar), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, '远端端口 / 表达式'),
      '3306-13306 MySQL',
    );
    await tester.tap(find.widgetWithText(FilledButton, '添加'));
    await tester.pumpAndSettle();

    final session = controller.sessions.single;
    expect(session.tunnels.length, 1);
    expect(session.tunnels.single.remotePort, 3306);
    expect(session.tunnels.single.desiredLocalPort, 13306);
    expect(session.tunnels.single.hasCustomLocalPort, isTrue);
    expect(session.tunnels.single.alias, 'MySQL');
    expect(find.text('自定义 :13306'), findsOneWidget);

    // 2. 点击端口卡片上的「自定义本地端口」图标按钮修改本地端口为 23306
    final swapInTile = find.descendant(
      of: find.byType(TunnelTile),
      matching: find.byIcon(Icons.swap_horiz_rounded),
    );
    await tester.tap(swapInTile);
    await tester.pumpAndSettle();
    expect(find.text('自定义本地端口 · :3306'), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '23306',
    );
    await tester.tap(find.text('应用映射'));
    await tester.pumpAndSettle();

    expect(session.tunnels.single.desiredLocalPort, 23306);
    expect(session.profile.ruleFor(3306)?.localPort, 23306);
    expect(find.text('自定义 :23306'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('悬浮窗展开面板内置迷你快速添加自定义映射无溢出', (tester) async {
    final controller = await buildController([
      SshProfile(
        id: 'flt-add',
        name: '云节点',
        host: '10.0.0.88',
        username: 'root',
      ),
    ]);
    addTearDown(controller.dispose);

    tester.view.physicalSize =
        floatingWindowSizeFor(FloatingPanelMode.compact, 1.0);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      wrap(
        controller,
        FloatingOverlayView(
          onRestoreMain: () {},
          onModeChanged: (_) {},
          onHideToTray: () {},
          onExit: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 展开菜单 -> 完整面板
    await tester.tap(find.text('0 B/s'));
    tester.view.physicalSize =
        floatingWindowSizeFor(FloatingPanelMode.menu, 1.0);
    await tester.pumpAndSettle();

    await tester.tap(find.text('展开节点与活动端口面板'));
    tester.view.physicalSize =
        floatingWindowSizeFor(FloatingPanelMode.expanded, 1.0);
    await tester.pumpAndSettle();

    // 打开迷你添加端口条并添加 6379-16379 Redis
    await tester.tap(find.byIcon(Icons.add_link_rounded));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '6379-16379 Redis');
    await tester.tap(find.byIcon(Icons.check_rounded));
    await tester.pumpAndSettle();

    final rule = controller.sessions.single.profile.ruleFor(6379);
    expect(rule, isNotNull);
    expect(rule!.localPort, 16379);
    expect(rule.alias, 'Redis');
    expect(tester.takeException(), isNull);
  });
}
