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

  if (isDesktop) {
    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(1000, 700),
      minimumSize: Size(820, 600),
      center: true,
      title: 'SSH Tunnal',
      backgroundColor: AppColors.bg,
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

  final store = await Store.open();
  final controller = AppController(store);
  await controller.init();

  runApp(SshTunnalApp(controller: controller));
}
