import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:dio/dio.dart';

import '../models/scanned_photo.dart';

class PhotoMyneApiService {
  static const int defaultPort = 8742;
  static const String defaultBaseUrl = 'http://127.0.0.1:$defaultPort';
  static const String androidEmulatorBaseUrl = 'http://10.0.2.2:$defaultPort';

  final Dio _dio;
  String _baseUrl;

  PhotoMyneApiService({String baseUrl = defaultBaseUrl})
      : _baseUrl = _normalizeBaseUrl(baseUrl),
        _dio = Dio(
          BaseOptions(
            baseUrl: _normalizeBaseUrl(baseUrl),
            connectTimeout: const Duration(seconds: 12),
            receiveTimeout: const Duration(minutes: 10),
            sendTimeout: const Duration(minutes: 2),
          ),
        );

  static String formatError(Object error) {
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.connectionError:
          return 'Yerel yapay zeka sunucusuna bağlanılamadı. Sunucu yeniden başlatılıyor olabilir; lütfen birkaç saniye sonra tekrar deneyin.';
        case DioExceptionType.receiveTimeout:
          return 'İşlem beklenenden uzun sürdü ve zaman aşımına uğradı. Daha küçük bir kırpma veya adım adım restorasyon deneyebilirsiniz.';
        case DioExceptionType.sendTimeout:
          return 'Fotoğraf sunucuya gönderilirken zaman aşımı oluştu.';
        case DioExceptionType.badResponse:
          final data = error.response?.data;
          if (data is Map && data['detail'] != null) {
            return data['detail'].toString();
          }
          return 'Sunucu hatası (${error.response?.statusCode ?? 'bilinmiyor'}).';
        default:
          return error.message ?? error.toString();
      }
    }
    return error.toString();
  }

  static String _normalizeBaseUrl(String raw) {
    var url = raw.trim();
    if (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  String get baseUrl => _baseUrl;

  void updateBaseUrl(String newBaseUrl) {
    _baseUrl = _normalizeBaseUrl(newBaseUrl);
    _dio.options.baseUrl = _baseUrl;
  }

  String resolveMediaUrl(String pathOrUrl) {
    if (pathOrUrl.startsWith('http://') || pathOrUrl.startsWith('https://')) {
      return pathOrUrl;
    }
    final cleanPath = pathOrUrl.startsWith('/') ? pathOrUrl : '/$pathOrUrl';
    return '$_baseUrl$cleanPath';
  }

  Future<BackendHealthInfo> testConnection() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>('/api/v1/health');
      final data = response.data ?? <String, dynamic>{};
      return BackendHealthInfo.fromJson(data);
    } on DioException catch (e) {
      return BackendHealthInfo.offline(
        e.message ?? 'Sunucuya bağlanılamadı ($_baseUrl)',
      );
    } catch (e) {
      return BackendHealthInfo.offline(e.toString());
    }
  }

  Future<ScanSession> detectAndCrop({
    required Uint8List imageBytes,
    String filename = 'album_page.png',
    String albumName = 'Taranan Albüm',
  }) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(imageBytes, filename: filename),
    });

    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/scan/detect-and-crop',
      data: formData,
    );
    final data = response.data;
    if (data == null) {
      throw Exception('Sunucudan boş yanıt alındı.');
    }
    return ScanSession.fromJson(data, albumName: albumName);
  }

  Future<DetectedPhoto> manualCrop({
    required DetectedPhoto photo,
    required List<Offset> cornersNormalized,
  }) async {
    final cornersPayload = cornersNormalized
        .map((pt) => [
              double.parse(pt.dx.clamp(0.0, 1.0).toStringAsFixed(6)),
              double.parse(pt.dy.clamp(0.0, 1.0).toStringAsFixed(6)),
            ])
        .toList();

    final formData = FormData.fromMap({
      'scan_id': photo.scanId,
      'image_url': photo.originalPageUrl,
      'photo_id': photo.id,
      'corners': jsonEncode(cornersPayload),
    });

    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/scan/manual-crop',
      data: formData,
    );
    final data = response.data;
    if (data == null) {
      throw Exception('Manuel kırpma yanıtı alınamadı.');
    }

    final updatedCorners = (data['corners_normalized'] as List<dynamic>? ?? [])
        .map((e) {
          final pair = e as List<dynamic>;
          return Offset((pair[0] as num).toDouble(), (pair[1] as num).toDouble());
        })
        .toList();

    return photo.copyWith(
      cropUrl: data['crop_url']?.toString() ?? photo.cropUrl,
      clearRestoredUrl: true,
      cornersNormalized: updatedCorners.length == 4 ? updatedCorners : cornersNormalized,
      width: (data['width'] as num?)?.toInt() ?? photo.width,
      height: (data['height'] as num?)?.toInt() ?? photo.height,
      appliedOperations: const [],
      enginesUsed: const {},
    );
  }

  Future<EnhanceResult> enhancePhoto({
    required String imageUrl,
    required RestoreOptions options,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/restore/enhance',
      data: {
        'image_url': imageUrl,
        'auto_color': options.autoColor,
        'face_restore': options.faceRestore,
        'colorize': options.colorize,
        'upscale': options.upscale,
        'upscale_factor': options.upscaleFactor,
        'scratch_repair': options.scratchRepair,
        'denoise_deblur': options.denoiseDeblur,
        'glare_remove': options.glareRemove,
        'defade_restore': options.defadeRestore,
        'motion_deblur': options.motionDeblur,
        'face_model': options.faceModel,
        'colorize_model': options.colorizeModel,
        'upscale_model': options.upscaleModel,
      },
    );
    final data = response.data;
    if (data == null) {
      throw Exception('Restorasyon yanıtı alınamadı.');
    }
    return EnhanceResult.fromJson(data);
  }

  Future<Uint8List> downloadImageBytes(String pathOrUrl) async {
    final fullUrl = resolveMediaUrl(pathOrUrl);
    final response = await _dio.get<List<int>>(
      fullUrl,
      options: Options(responseType: ResponseType.bytes),
    );
    final bytes = response.data;
    if (bytes == null || bytes.isEmpty) {
      throw Exception('Görsel verisi indirilemedi: $fullUrl');
    }
    return Uint8List.fromList(bytes);
  }

  Future<ModelsDownloadState> getModelsStatus() async {
    try {
      final response =
          await _dio.get<Map<String, dynamic>>('/api/v1/models/status');
      final data = response.data ?? <String, dynamic>{};
      return ModelsDownloadState.fromJson(data);
    } on DioException catch (e) {
      return ModelsDownloadState.offline(
        e.message ?? 'Model durumu alınamadı ($_baseUrl)',
      );
    } catch (e) {
      return ModelsDownloadState.offline(e.toString());
    }
  }

  Future<void> triggerModelsDownload({
    List<String>? models,
    bool force = false,
  }) async {
    await _dio.post<Map<String, dynamic>>(
      '/api/v1/models/download',
      data: {
        'models': models,
        'force': force,
      },
    );
  }

  Future<void> cancelModelsDownload() async {
    await _dio.post<Map<String, dynamic>>('/api/v1/models/cancel');
  }

  Future<Map<String, dynamic>> getStorageStats() async {
    final response =
        await _dio.get<Map<String, dynamic>>('/api/v1/storage/stats');
    return response.data ?? <String, dynamic>{};
  }

  Future<Map<String, dynamic>> cleanupStorage({
    required List<String> keepUrls,
    bool deleteAll = false,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/storage/cleanup',
      data: {
        'keep_urls': keepUrls,
        'delete_all': deleteAll,
      },
    );
    return response.data ?? <String, dynamic>{};
  }

  Future<Map<String, dynamic>> rotatePhoto({
    required String imageUrl,
    required int angle,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/restore/rotate',
      data: {
        'image_url': imageUrl,
        'angle': angle,
      },
    );
    final data = response.data;
    if (data == null) {
      throw Exception('Döndürme yanıtı alınamadı.');
    }
    return data;
  }

  Future<Map<String, dynamic>> adjustPhoto({
    required String imageUrl,
    double brightness = 0.0,
    double contrast = 1.0,
    double warmth = 0.0,
    double sharpness = 0.0,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/restore/adjust',
      data: {
        'image_url': imageUrl,
        'brightness': brightness,
        'contrast': contrast,
        'warmth': warmth,
        'sharpness': sharpness,
      },
    );
    final data = response.data;
    if (data == null) {
      throw Exception('Renk ayarı yanıtı alınamadı.');
    }
    return data;
  }

  Future<Uint8List> exportPhotoBytes({
    required String imageUrl,
    String format = 'png',
    int quality = 92,
    String note = '',
    String year = '',
  }) async {
    final response = await _dio.post<List<int>>(
      '/api/v1/restore/export',
      data: {
        'image_url': imageUrl,
        'format': format,
        'quality': quality,
        'note': note,
        'year': year,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    final bytes = response.data;
    if (bytes == null || bytes.isEmpty) {
      throw Exception('Dışa aktarma verisi alınamadı.');
    }
    return Uint8List.fromList(bytes);
  }

  Future<Map<String, dynamic>> inpaintMask({
    required String imageUrl,
    required List<Map<String, dynamic>> strokes,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/restore/inpaint-mask',
      data: {
        'image_url': imageUrl,
        'strokes': strokes,
      },
    );
    final data = response.data;
    if (data == null) {
      throw Exception('Leke onarım yanıtı alınamadı.');
    }
    return data;
  }
}
