import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/autostart.dart';
import 'core/single_instance.dart';
import 'data/store.dart';
import 'state/controller.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  final headless = parseHeadlessFlag(args);

  if (isDesktop) {
    await windowManager.ensureInitialized();
  }

  // 防止重复启动：已有实例时通知它显示窗口，然后本进程退出。
  final supportDir = await getApplicationSupportDirectory();
  final primary = await SingleInstance.acquire(
    lockFile: File(
      '${supportDir.path}${Platform.pathSeparator}instance.lock',
    ),
    onShow: () async {
      if (!isDesktop) return;
      await windowManager.show();
      await windowManager.focus();
    },
  );
  if (!primary) {
    await SingleInstance.dispose();
    exit(0);
  }

  final store = await Store.open();
  final controller = AppController(store);

  if (isDesktop) {
    await windowManager.waitUntilReadyToShow(kWindowOptions, () async {
      if (headless) {
        await windowManager.hide();
      } else {
        await windowManager.show();
        await windowManager.focus();
      }
    });
    if (headless) {
      // 无界面运行：暂停动画 ticker，减少后台占用。
      appActive.value = false;
    }
  }

  await controller.init();

  runApp(SshTunnalApp(controller: controller));
}
