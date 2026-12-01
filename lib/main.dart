import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'ble/robot_link.dart';
import 'control/drive_engine.dart';
import 'core/settings.dart';
import 'ui/drive_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

  final settings = DriveSettings();
  await settings.load();
  final engine = DriveEngine(link: RobotLink(), settings: settings);

  runApp(BotApp(engine: engine));
}

class BotApp extends StatelessWidget {
  const BotApp({super.key, required this.engine});
  final DriveEngine engine;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Bot',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: DriveScreen(engine: engine),
    );
  }
}
