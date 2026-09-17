import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/autostart.dart';
import 'data/store.dart';
import 'state/controller.dart';
import 'theme.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  final headless = parseHeadlessFlag(args);

  // 先读出设置，让原生窗口底色与最终主题一致，避免启动时闪一下异色。
  final store = await Store.open();
  final controller = AppController(store);

  if (isDesktop) {
    await windowManager.ensureInitialized();
    final brightness = switch (store.themeMode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
    };
    final background = brightness == Brightness.dark
        ? AppPalette.dark.bg
        : AppPalette.light.bg;

    final options = WindowOptions(
      size: const Size(1000, 700),
      minimumSize: const Size(820, 600),
      center: true,
      title: 'SSH Tunnal',
      backgroundColor: background,
      titleBarStyle: TitleBarStyle.normal,
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      if (headless) {
        await windowManager.hide();
      } else {
        await windowManager.show();
        await windowManager.focus();
      }
    });
  }

  await controller.init();

  runApp(SshTunnalApp(controller: controller));
}
