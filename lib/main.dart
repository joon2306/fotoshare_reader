import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app/app_model.dart';
import 'data/native_platform.dart';
import 'data/recorder_monitor.dart';
import 'data/server_client.dart';
import 'data/settings_store.dart';
import 'data/video_cache.dart';
import 'ui/events_screen.dart';
import 'ui/setup_screen.dart';
import 'ui/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final support = await getApplicationSupportDirectory();
  final native = NativePlatform();
  ServerClient.setAppVersion(await native.appVersion());
  final app = AppModel(
    settings: SettingsStore(),
    native: native,
    cache: VideoCache(
      root: Directory(p.join(support.path, 'reader')),
      native: native,
    ),
    monitor: RecorderMonitor(),
  );
  await app.cache.load();
  runApp(FotoshareReaderApp(app: app));
  unawaited(app.start());
}

class FotoshareReaderApp extends StatelessWidget {
  const FotoshareReaderApp({super.key, required this.app});

  final AppModel app;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) => MaterialApp(
      // Drop nested gallery, player, and QR routes if the pairing is removed.
      key: ValueKey((app.state == LinkState.unpaired, app.booth.serverId)),
      title: 'Fotoshare Reader',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF1769AA),
        useMaterial3: true,
      ),
      // The recorder warning sits above every screen, including the pairing screen.
      builder: (context, child) => ListenableBuilder(
        listenable: app.monitor,
        builder: (context, _) {
          final warning = app.monitor.warning;
          return Column(
            children: [
              if (warning != null) RecorderBanner(text: warning),
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: warning != null,
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ],
          );
        },
      ),
      home: ListenableBuilder(
        listenable: app,
        builder: (context, _) => switch (app.state) {
          LinkState.starting => const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          ),
          LinkState.unpaired => SetupScreen(app: app),
          _ => EventsScreen(app: app),
        },
      ),
    ),
  );
}
