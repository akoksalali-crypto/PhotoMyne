import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/scanned_photo.dart';
import '../network/api_client.dart';

class AppSettingsState {
  final String serverUrl;
  final ThemeMode themeMode;
  final BackendHealthInfo? lastHealth;
  final bool isTestingConnection;
  final String faceModel;
  final String upscaleModel;
  final String colorizeModel;

  const AppSettingsState({
    this.serverUrl = PhotoMyneApiService.defaultBaseUrl,
    this.themeMode = ThemeMode.system,
    this.lastHealth,
    this.isTestingConnection = false,
    this.faceModel = 'gpen_bfr_1024',
    this.upscaleModel = 'clear_reality_x4',
    this.colorizeModel = 'ddcolor_artistic',
  });

  AppSettingsState copyWith({
    String? serverUrl,
    ThemeMode? themeMode,
    BackendHealthInfo? lastHealth,
    bool? isTestingConnection,
    String? faceModel,
    String? upscaleModel,
    String? colorizeModel,
  }) {
    return AppSettingsState(
      serverUrl: serverUrl ?? this.serverUrl,
      themeMode: themeMode ?? this.themeMode,
      lastHealth: lastHealth ?? this.lastHealth,
      isTestingConnection: isTestingConnection ?? this.isTestingConnection,
      faceModel: faceModel ?? this.faceModel,
      upscaleModel: upscaleModel ?? this.upscaleModel,
      colorizeModel: colorizeModel ?? this.colorizeModel,
    );
  }
}

class SettingsNotifier extends StateNotifier<AppSettingsState> {
  static const _keyServerUrl = 'photomyne_server_url';
  static const _keyThemeMode = 'photomyne_theme_mode';
  static const _keyPortMigrated = 'photomyne_port_migrated_8742';
  static const _keyFaceModel = 'photomyne_face_model';
  static const _keyUpscaleModel = 'photomyne_upscale_model';
  static const _keyColorizeModel = 'photomyne_colorize_model';

  final PhotoMyneApiService _apiService;

  SettingsNotifier(this._apiService) : super(const AppSettingsState()) {
    _loadPersisted();
  }

  Future<void> _loadPersisted() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      var savedUrl = prefs.getString(_keyServerUrl);
      final savedTheme = prefs.getString(_keyThemeMode);

      if (prefs.getBool(_keyPortMigrated) != true) {
        final trimmed = savedUrl?.trim();
        if (trimmed == 'http://127.0.0.1:8000') {
          savedUrl = PhotoMyneApiService.defaultBaseUrl;
          await prefs.setString(_keyServerUrl, savedUrl);
        } else if (trimmed == 'http://10.0.2.2:8000') {
          savedUrl = PhotoMyneApiService.androidEmulatorBaseUrl;
          await prefs.setString(_keyServerUrl, savedUrl);
        }
        await prefs.setBool(_keyPortMigrated, true);
      }

      final url = (savedUrl != null && savedUrl.trim().isNotEmpty)
          ? savedUrl.trim()
          : PhotoMyneApiService.defaultBaseUrl;
      _apiService.updateBaseUrl(url);

      final theme = switch (savedTheme) {
        'dark' => ThemeMode.dark,
        'light' => ThemeMode.light,
        _ => ThemeMode.system,
      };
      final savedFace = prefs.getString(_keyFaceModel);
      final savedUpscale = prefs.getString(_keyUpscaleModel);
      final savedColorize = prefs.getString(_keyColorizeModel);
      state = state.copyWith(
        serverUrl: url,
        themeMode: theme,
        faceModel: (savedFace != null && savedFace.isNotEmpty)
            ? savedFace
            : 'gpen_bfr_1024',
        upscaleModel: (savedUpscale != null && savedUpscale.isNotEmpty)
            ? savedUpscale
            : 'clear_reality_x4',
        colorizeModel: (savedColorize != null && savedColorize.isNotEmpty)
            ? savedColorize
            : 'ddcolor_artistic',
      );
    } catch (_) {
      // SharedPreferences may be unavailable in pure widget tests
    }
  }

  Future<void> setServerUrl(String url) async {
    final clean =
        url.trim().isEmpty ? PhotoMyneApiService.defaultBaseUrl : url.trim();
    _apiService.updateBaseUrl(clean);
    state = state.copyWith(serverUrl: clean);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyServerUrl, clean);
    } catch (_) {}
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    state = state.copyWith(themeMode: mode);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyThemeMode, mode.name);
    } catch (_) {}
  }

  Future<void> setModelPreferences({
    String? faceModel,
    String? upscaleModel,
    String? colorizeModel,
  }) async {
    final nextFace = faceModel ?? state.faceModel;
    final nextUpscale = upscaleModel ?? state.upscaleModel;
    final nextColorize = colorizeModel ?? state.colorizeModel;
    state = state.copyWith(
      faceModel: nextFace,
      upscaleModel: nextUpscale,
      colorizeModel: nextColorize,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyFaceModel, nextFace);
      await prefs.setString(_keyUpscaleModel, nextUpscale);
      await prefs.setString(_keyColorizeModel, nextColorize);
    } catch (_) {}
  }

  Future<BackendHealthInfo> testConnection() async {
    state = state.copyWith(isTestingConnection: true);
    final info = await _apiService.testConnection();
    state = state.copyWith(lastHealth: info, isTestingConnection: false);
    return info;
  }
}

class AlbumGalleryNotifier extends StateNotifier<List<DetectedPhoto>> {
  static const _keyGallery = 'photomyne_album_gallery';

  AlbumGalleryNotifier() : super(const []) {
    _load();
  }

  Future<File?> _getGalleryFile() async {
    if (kIsWeb) return null;
    final docsDir = await getApplicationDocumentsDirectory();
    final dataDir = Directory(p.join(docsDir.path, 'PhotoMyneData'));
    if (!dataDir.existsSync()) {
      dataDir.createSync(recursive: true);
    }
    return File(p.join(dataDir.path, 'gallery.json'));
  }

  Future<void> _load() async {
    try {
      final file = await _getGalleryFile();
      if (file != null && file.existsSync()) {
        final raw = await file.readAsString();
        if (raw.isNotEmpty) {
          state = DetectedPhoto.decodeList(raw);
          return;
        }
      }

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyGallery);
      if (raw != null && raw.isNotEmpty) {
        state = DetectedPhoto.decodeList(raw);
        if (file != null) {
          await _writeAtomic(file, raw);
        }
      }
    } catch (_) {}
  }

  Future<void> _writeAtomic(File file, String payload) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    if (file.existsSync()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }

  Future<void> _save() async {
    try {
      final encoded = DetectedPhoto.encodeList(state);
      final file = await _getGalleryFile();
      if (file != null) {
        await _writeAtomic(file, encoded);
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyGallery, encoded);
    } catch (_) {}
  }

  Future<void> restorePhotos(List<DetectedPhoto> photos) async {
    if (photos.isEmpty) return;
    await addOrUpdatePhotos(photos);
  }

  Future<void> addOrUpdatePhotos(List<DetectedPhoto> incoming) async {
    final map = {for (final p in state) p.id: p};
    for (final item in incoming) {
      map[item.id] = item;
    }
    final list = map.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    state = list;
    await _save();
  }

  Future<void> updateSinglePhoto(DetectedPhoto updated) async {
    await addOrUpdatePhotos([updated]);
  }

  Future<void> removePhoto(String id) async {
    state = state.where((p) => p.id != id).toList();
    await _save();
  }

  Future<void> removePhotos(Set<String> ids) async {
    if (ids.isEmpty) return;
    state = state.where((p) => !ids.contains(p.id)).toList();
    await _save();
  }

  Future<void> renameAlbum(Set<String> ids, String newAlbumName) async {
    final clean = newAlbumName.trim();
    if (ids.isEmpty || clean.isEmpty) return;
    state = state
        .map((p) => ids.contains(p.id) ? p.copyWith(albumName: clean) : p)
        .toList();
    await _save();
  }

  Future<void> clearAll() async {
    state = const [];
    await _save();
  }
}

final apiServiceProvider = Provider<PhotoMyneApiService>((ref) {
  return PhotoMyneApiService();
});

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, AppSettingsState>((ref) {
  final api = ref.watch(apiServiceProvider);
  return SettingsNotifier(api);
});

final albumGalleryProvider =
    StateNotifierProvider<AlbumGalleryNotifier, List<DetectedPhoto>>((ref) {
  return AlbumGalleryNotifier();
});

final activeScanSessionProvider = StateProvider<ScanSession?>((ref) => null);

class ModelDownloadNotifier extends StateNotifier<ModelsDownloadState> {
  final PhotoMyneApiService _apiService;
  Timer? _pollTimer;
  bool _isFetching = false;

  ModelDownloadNotifier(this._apiService)
      : super(const ModelsDownloadState.initial()) {
    _scheduleNext(const Duration(milliseconds: 600));
  }

  void _scheduleNext(Duration delay) {
    _pollTimer?.cancel();
    if (!mounted) return;
    _pollTimer = Timer(delay, () {
      if (mounted) {
        unawaited(refresh());
      }
    });
  }

  Duration _nextIntervalFor(ModelsDownloadState s) {
    if (s.isDownloading) {
      return const Duration(seconds: 1);
    }
    if (!s.reachable || s.hasMissingRequired) {
      return const Duration(seconds: 8);
    }
    return const Duration(seconds: 20);
  }

  Future<void> refresh() async {
    if (_isFetching || !mounted) return;
    _isFetching = true;
    try {
      final next = await _apiService.getModelsStatus();
      if (!mounted) return;
      state = next;
      _scheduleNext(_nextIntervalFor(next));
    } finally {
      _isFetching = false;
    }
  }

  Future<void> startDownload({
    List<String>? models,
    bool force = false,
  }) async {
    try {
      await _apiService.triggerModelsDownload(models: models, force: force);
    } finally {
      await refresh();
    }
  }

  Future<void> cancelDownload() async {
    try {
      await _apiService.cancelModelsDownload();
    } finally {
      await refresh();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }
}

final modelDownloadProvider =
    StateNotifierProvider<ModelDownloadNotifier, ModelsDownloadState>((ref) {
  final api = ref.watch(apiServiceProvider);
  return ModelDownloadNotifier(api);
});
