import 'dart:convert';
import 'dart:ui' show Offset;

class RestoreOptions {
  final bool autoColor;
  final bool faceRestore;
  final bool colorize;
  final bool upscale;
  final int upscaleFactor;
  final bool scratchRepair;
  final bool denoiseDeblur;
  final bool glareRemove;
  final bool defadeRestore;
  final bool motionDeblur;
  final String faceModel;
  final String upscaleModel;
  final String colorizeModel;

  const RestoreOptions({
    this.autoColor = false,
    this.faceRestore = false,
    this.colorize = false,
    this.upscale = false,
    this.upscaleFactor = 2,
    this.scratchRepair = false,
    this.denoiseDeblur = false,
    this.glareRemove = false,
    this.defadeRestore = false,
    this.motionDeblur = false,
    this.faceModel = 'gpen_bfr_1024',
    this.upscaleModel = 'clear_reality_x4',
    this.colorizeModel = 'ddcolor_artistic',
  });

  bool get hasAnyOperation =>
      autoColor ||
      faceRestore ||
      colorize ||
      upscale ||
      scratchRepair ||
      denoiseDeblur ||
      glareRemove ||
      defadeRestore ||
      motionDeblur;

  RestoreOptions copyWith({
    bool? autoColor,
    bool? faceRestore,
    bool? colorize,
    bool? upscale,
    int? upscaleFactor,
    bool? scratchRepair,
    bool? denoiseDeblur,
    bool? glareRemove,
    bool? defadeRestore,
    bool? motionDeblur,
    String? faceModel,
    String? upscaleModel,
    String? colorizeModel,
  }) {
    return RestoreOptions(
      autoColor: autoColor ?? this.autoColor,
      faceRestore: faceRestore ?? this.faceRestore,
      colorize: colorize ?? this.colorize,
      upscale: upscale ?? this.upscale,
      upscaleFactor: upscaleFactor ?? this.upscaleFactor,
      scratchRepair: scratchRepair ?? this.scratchRepair,
      denoiseDeblur: denoiseDeblur ?? this.denoiseDeblur,
      glareRemove: glareRemove ?? this.glareRemove,
      defadeRestore: defadeRestore ?? this.defadeRestore,
      motionDeblur: motionDeblur ?? this.motionDeblur,
      faceModel: faceModel ?? this.faceModel,
      upscaleModel: upscaleModel ?? this.upscaleModel,
      colorizeModel: colorizeModel ?? this.colorizeModel,
    );
  }
}

class DetectedPhoto {
  final String id;
  final int index;
  final String scanId;
  final String originalPageUrl;
  final String cropUrl;
  final String? restoredUrl;
  final List<Offset> cornersNormalized;
  final int width;
  final int height;
  final DateTime createdAt;
  final String albumName;
  final String photoYear;
  final String note;
  final List<String> appliedOperations;
  final Map<String, String> enginesUsed;

  const DetectedPhoto({
    required this.id,
    required this.index,
    required this.scanId,
    required this.originalPageUrl,
    required this.cropUrl,
    this.restoredUrl,
    required this.cornersNormalized,
    required this.width,
    required this.height,
    required this.createdAt,
    this.albumName = 'Taranan Albüm',
    this.photoYear = '',
    this.note = '',
    this.appliedOperations = const [],
    this.enginesUsed = const {},
  });

  String get displayUrl => restoredUrl ?? cropUrl;
  bool get isRestored => restoredUrl != null && restoredUrl!.isNotEmpty;

  DetectedPhoto copyWith({
    String? id,
    int? index,
    String? scanId,
    String? originalPageUrl,
    String? cropUrl,
    String? restoredUrl,
    bool clearRestoredUrl = false,
    List<Offset>? cornersNormalized,
    int? width,
    int? height,
    DateTime? createdAt,
    String? albumName,
    String? photoYear,
    String? note,
    List<String>? appliedOperations,
    Map<String, String>? enginesUsed,
  }) {
    return DetectedPhoto(
      id: id ?? this.id,
      index: index ?? this.index,
      scanId: scanId ?? this.scanId,
      originalPageUrl: originalPageUrl ?? this.originalPageUrl,
      cropUrl: cropUrl ?? this.cropUrl,
      restoredUrl: clearRestoredUrl ? null : (restoredUrl ?? this.restoredUrl),
      cornersNormalized: cornersNormalized ?? this.cornersNormalized,
      width: width ?? this.width,
      height: height ?? this.height,
      createdAt: createdAt ?? this.createdAt,
      albumName: albumName ?? this.albumName,
      photoYear: photoYear ?? this.photoYear,
      note: note ?? this.note,
      appliedOperations: appliedOperations ?? this.appliedOperations,
      enginesUsed: enginesUsed ?? this.enginesUsed,
    );
  }

  factory DetectedPhoto.fromBackendJson(
    Map<String, dynamic> json, {
    required String scanId,
    required String originalPageUrl,
    String albumName = 'Taranan Albüm',
  }) {
    final rawCorners = (json['corners_normalized'] as List<dynamic>? ?? [])
        .map((pair) {
          final list = pair as List<dynamic>;
          return Offset(
            (list[0] as num).toDouble().clamp(0.0, 1.0),
            (list[1] as num).toDouble().clamp(0.0, 1.0),
          );
        })
        .toList();

    return DetectedPhoto(
      id: json['id']?.toString() ?? '',
      index: (json['index'] as num?)?.toInt() ?? 1,
      scanId: scanId,
      originalPageUrl: originalPageUrl,
      cropUrl: json['crop_url']?.toString() ?? '',
      cornersNormalized: rawCorners.length == 4
          ? rawCorners
          : const [
              Offset(0.05, 0.05),
              Offset(0.95, 0.05),
              Offset(0.95, 0.95),
              Offset(0.05, 0.95),
            ],
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
      createdAt: DateTime.now(),
      albumName: albumName,
    );
  }

  Map<String, dynamic> toStorageJson() => {
        'id': id,
        'index': index,
        'scanId': scanId,
        'originalPageUrl': originalPageUrl,
        'cropUrl': cropUrl,
        'restoredUrl': restoredUrl,
        'cornersNormalized': cornersNormalized.map((c) => [c.dx, c.dy]).toList(),
        'width': width,
        'height': height,
        'createdAt': createdAt.toIso8601String(),
        'albumName': albumName,
        'photoYear': photoYear,
        'note': note,
        'appliedOperations': appliedOperations,
        'enginesUsed': enginesUsed,
      };

  factory DetectedPhoto.fromStorageJson(Map<String, dynamic> json) {
    final corners = (json['cornersNormalized'] as List<dynamic>? ?? [])
        .map((e) {
          final pair = e as List<dynamic>;
          return Offset((pair[0] as num).toDouble(), (pair[1] as num).toDouble());
        })
        .toList();
    final rawEngines = json['enginesUsed'] as Map<String, dynamic>? ?? {};

    return DetectedPhoto(
      id: json['id']?.toString() ?? '',
      index: (json['index'] as num?)?.toInt() ?? 1,
      scanId: json['scanId']?.toString() ?? '',
      originalPageUrl: json['originalPageUrl']?.toString() ?? '',
      cropUrl: json['cropUrl']?.toString() ?? '',
      restoredUrl: json['restoredUrl']?.toString(),
      cornersNormalized: corners,
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ?? DateTime.now(),
      albumName: json['albumName']?.toString() ?? 'Taranan Albüm',
      photoYear: json['photoYear']?.toString() ?? '',
      note: json['note']?.toString() ?? '',
      appliedOperations: (json['appliedOperations'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      enginesUsed: rawEngines.map((k, v) => MapEntry(k, v.toString())),
    );
  }

  static String encodeList(List<DetectedPhoto> photos) =>
      jsonEncode(photos.map((p) => p.toStorageJson()).toList());

  static List<DetectedPhoto> decodeList(String raw) {
    final parsed = jsonDecode(raw) as List<dynamic>;
    return parsed
        .map((e) => DetectedPhoto.fromStorageJson(e as Map<String, dynamic>))
        .toList();
  }
}

class ScanSession {
  final String scanId;
  final String originalUrl;
  final int originalWidth;
  final int originalHeight;
  final List<DetectedPhoto> photos;

  const ScanSession({
    required this.scanId,
    required this.originalUrl,
    required this.originalWidth,
    required this.originalHeight,
    required this.photos,
  });

  ScanSession copyWith({List<DetectedPhoto>? photos}) {
    return ScanSession(
      scanId: scanId,
      originalUrl: originalUrl,
      originalWidth: originalWidth,
      originalHeight: originalHeight,
      photos: photos ?? this.photos,
    );
  }

  factory ScanSession.fromJson(Map<String, dynamic> json, {String albumName = 'Taranan Albüm'}) {
    final scanId = json['scan_id']?.toString() ?? '';
    final originalUrl = json['original_url']?.toString() ?? '';
    final rawPhotos = json['photos'] as List<dynamic>? ?? [];
    return ScanSession(
      scanId: scanId,
      originalUrl: originalUrl,
      originalWidth: (json['original_width'] as num?)?.toInt() ?? 0,
      originalHeight: (json['original_height'] as num?)?.toInt() ?? 0,
      photos: rawPhotos
          .map((item) => DetectedPhoto.fromBackendJson(
                item as Map<String, dynamic>,
                scanId: scanId,
                originalPageUrl: originalUrl,
                albumName: albumName,
              ))
          .toList(),
    );
  }
}

class EnhanceResult {
  final String resultUrl;
  final String? originalUrl;
  final List<String> appliedOperations;
  final Map<String, String> enginesUsed;
  final String activeProvider;
  final List<String> warnings;
  final int width;
  final int height;

  const EnhanceResult({
    required this.resultUrl,
    this.originalUrl,
    required this.appliedOperations,
    required this.enginesUsed,
    required this.activeProvider,
    required this.warnings,
    required this.width,
    required this.height,
  });

  factory EnhanceResult.fromJson(Map<String, dynamic> json) {
    final enginesRaw = json['engines_used'] as Map<String, dynamic>? ?? {};
    return EnhanceResult(
      resultUrl: json['result_url']?.toString() ?? '',
      originalUrl: json['original_url']?.toString(),
      appliedOperations: (json['applied_operations'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      enginesUsed: enginesRaw.map((k, v) => MapEntry(k, v.toString())),
      activeProvider: json['active_provider']?.toString() ?? 'CPUExecutionProvider',
      warnings: (json['warnings'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
    );
  }
}

class BackendHealthInfo {
  final bool reachable;
  final String status;
  final String activeProvider;
  final List<String> availableProviders;
  final Map<String, dynamic> models;
  final String? errorMessage;

  const BackendHealthInfo({
    required this.reachable,
    required this.status,
    required this.activeProvider,
    required this.availableProviders,
    required this.models,
    this.errorMessage,
  });

  factory BackendHealthInfo.fromJson(Map<String, dynamic> json) {
    return BackendHealthInfo(
      reachable: true,
      status: json['status']?.toString() ?? 'ok',
      activeProvider: json['active_provider']?.toString() ?? 'CPUExecutionProvider',
      availableProviders: (json['available_providers'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList(),
      models: json['models'] as Map<String, dynamic>? ?? {},
    );
  }

  factory BackendHealthInfo.offline(String message) {
    return BackendHealthInfo(
      reachable: false,
      status: 'offline',
      activeProvider: '-',
      availableProviders: const [],
      models: const {},
      errorMessage: message,
    );
  }
}

class ModelDownloadItem {
  final String task;
  final String filename;
  final String description;
  final String status;
  final double progressPct;
  final int downloadedBytes;
  final int? totalBytes;
  final double speedMbps;
  final int? etaSeconds;
  final String? error;
  final bool optional;

  const ModelDownloadItem({
    required this.task,
    required this.filename,
    required this.description,
    required this.status,
    required this.progressPct,
    required this.downloadedBytes,
    this.totalBytes,
    required this.speedMbps,
    this.etaSeconds,
    this.error,
    required this.optional,
  });

  bool get isReady => status == 'ready';
  bool get isDownloading => status == 'downloading';
  bool get isQueued => status == 'queued';
  bool get isValidating => status == 'validating';
  bool get isFailed => status == 'failed';
  bool get isActive => isQueued || isDownloading || isValidating;

  factory ModelDownloadItem.fromJson(String key, Map<String, dynamic> json) {
    return ModelDownloadItem(
      task: json['task']?.toString() ?? key,
      filename: json['filename']?.toString() ?? key,
      description: json['description']?.toString() ?? '',
      status: json['status']?.toString() ?? 'not_installed',
      progressPct: (json['progress_pct'] as num?)?.toDouble() ?? 0.0,
      downloadedBytes: (json['downloaded_bytes'] as num?)?.toInt() ?? 0,
      totalBytes: (json['total_bytes'] as num?)?.toInt(),
      speedMbps: (json['speed_mbps'] as num?)?.toDouble() ?? 0.0,
      etaSeconds: (json['eta_seconds'] as num?)?.toInt(),
      error: json['error']?.toString(),
      optional: json['optional'] == true,
    );
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static String formatEta(int? seconds) {
    if (seconds == null || seconds <= 0) return '';
    if (seconds < 60) return '~$seconds sn kaldı';
    final mins = seconds ~/ 60;
    final rem = seconds % 60;
    return rem == 0 ? '~$mins dk kaldı' : '~$mins dk $rem sn kaldı';
  }
}

class ModelsDownloadState {
  final bool isDownloading;
  final String modelsDir;
  final List<ModelDownloadItem> models;
  final double overallProgressPct;
  final int readyCount;
  final int requiredCount;
  final String? activeTask;
  final bool reachable;
  final String? lastError;

  const ModelsDownloadState({
    required this.isDownloading,
    required this.modelsDir,
    required this.models,
    required this.overallProgressPct,
    required this.readyCount,
    required this.requiredCount,
    this.activeTask,
    required this.reachable,
    this.lastError,
  });

  const ModelsDownloadState.initial()
      : isDownloading = false,
        modelsDir = '',
        models = const [],
        overallProgressPct = 0.0,
        readyCount = 0,
        requiredCount = 0,
        activeTask = null,
        reachable = false,
        lastError = null;

  bool get hasMissingRequired => requiredCount > 0 && readyCount < requiredCount;
  bool get hasFailures => models.any((m) => m.isFailed);

  ModelDownloadItem? get activeModel {
    if (activeTask != null) {
      for (final m in models) {
        if (m.task == activeTask) return m;
      }
    }
    for (final m in models) {
      if (m.isActive) return m;
    }
    return null;
  }

  factory ModelsDownloadState.fromJson(Map<String, dynamic> json) {
    final rawModels = json['models'] as Map<String, dynamic>? ?? {};
    final items = rawModels.entries
        .map(
          (e) => ModelDownloadItem.fromJson(
            e.key,
            e.value as Map<String, dynamic>? ?? const {},
          ),
        )
        .toList();

    return ModelsDownloadState(
      isDownloading: json['is_downloading'] == true,
      modelsDir: json['models_dir']?.toString() ?? '',
      models: items,
      overallProgressPct:
          (json['overall_progress_pct'] as num?)?.toDouble() ?? 0.0,
      readyCount: (json['ready_count'] as num?)?.toInt() ?? 0,
      requiredCount: (json['required_count'] as num?)?.toInt() ?? 0,
      activeTask: json['active_task']?.toString(),
      reachable: true,
      lastError: null,
    );
  }

  factory ModelsDownloadState.offline(String error) {
    return ModelsDownloadState(
      isDownloading: false,
      modelsDir: '',
      models: const [],
      overallProgressPct: 0.0,
      readyCount: 0,
      requiredCount: 0,
      activeTask: null,
      reachable: false,
      lastError: error,
    );
  }
}
