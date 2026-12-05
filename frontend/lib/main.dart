import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/providers/app_providers.dart';
import 'core/services/local_backend_manager.dart';
import 'core/theme/app_theme.dart';
import 'features/gallery/presentation/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: PhotoMyneApp()));
}

class PhotoMyneApp extends ConsumerStatefulWidget {
  const PhotoMyneApp({super.key});

  @override
  ConsumerState<PhotoMyneApp> createState() => _PhotoMyneAppState();
}

class _PhotoMyneAppState extends ConsumerState<PhotoMyneApp> {
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        LocalBackendManager.instance.stop();
        return AppExitResponse.exit;
      },
    );
    unawaited(
      LocalBackendManager.instance.ensureRunning(
        serverUrl: ref.read(settingsProvider).serverUrl,
      ),
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    LocalBackendManager.instance.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settingsState = ref.watch(settingsProvider);

    return MaterialApp(
      title: 'PhotoMyne AI Scanner',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme(),
      darkTheme: AppTheme.darkTheme(),
      themeMode: settingsState.themeMode,
      home: const HomeScreen(),
    );
  }
}
