import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/autostart.dart';
import 'data/store.dart';
import 'state/controller.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  final headless = parseHeadlessFlag(args);

  final store = await Store.open();
  final controller = AppController(store);

  if (isDesktop) {
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(kWindowOptions, () async {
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
