import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_controller.dart';
import 'logic/math_evaluator.dart';
import 'screens/calculator_screen.dart';
import 'services/audio_service.dart';
import 'services/settings_service.dart';
import 'services/song_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // All orientations allowed: portrait is the plain calculator, landscape
  // reveals the scientific row in calculator mode.
  await SystemChrome.setPreferredOrientations(DeviceOrientation.values);

  final settings = await SettingsService.load();
  final controller = AppController(
    settings: settings,
    repository: SongRepository(),
    audio: AudioService(),
    evaluator: MathEvaluator(degrees: settings.degrees),
  );
  await controller.initialize();

  runApp(RingoApp(controller: controller));
}

class RingoApp extends StatelessWidget {
  const RingoApp({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: controller.darkModeNotifier,
      builder: (context, darkMode, _) {
        return MaterialApp(
          title: 'Calculator',
          debugShowCheckedModeBanner: false,
          themeMode: darkMode ? ThemeMode.dark : ThemeMode.light,
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.light,
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.blueGrey),
            scaffoldBackgroundColor: Colors.white,
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.blueGrey,
              brightness: Brightness.dark,
            ),
          ),
          home: CalculatorScreen(controller: controller),
        );
      },
    );
  }
}
