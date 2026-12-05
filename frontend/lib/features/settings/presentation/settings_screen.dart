import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/scanned_photo.dart';
import '../../../core/network/api_client.dart';
import '../../../core/providers/app_providers.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final TextEditingController _urlController;
  Map<String, dynamic>? _storageStats;
  bool _isLoadingStorage = false;
  bool _isCleaningStorage = false;

  @override
  void initState() {
    super.initState();
    final currentUrl = ref.read(settingsProvider).serverUrl;
    _urlController = TextEditingController(text: currentUrl);
    unawaited(_refreshStorageStats());
  }

  Future<void> _refreshStorageStats() async {
    if (!mounted) return;
    setState(() => _isLoadingStorage = true);
    try {
      final stats = await ref.read(apiServiceProvider).getStorageStats();
      if (mounted) {
        setState(() => _storageStats = stats);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _storageStats = null);
      }
    } finally {
      if (mounted) setState(() => _isLoadingStorage = false);
    }
  }

  Future<void> _cleanupUnusedOutputs() async {
    setState(() => _isCleaningStorage = true);
    try {
      final photos = ref.read(albumGalleryProvider);
      final keepUrls = <String>[];
      for (final p in photos) {
        if (p.cropUrl.isNotEmpty) keepUrls.add(p.cropUrl);
        if (p.restoredUrl != null && p.restoredUrl!.isNotEmpty) {
          keepUrls.add(p.restoredUrl!);
        }
        if (p.originalPageUrl.isNotEmpty) keepUrls.add(p.originalPageUrl);
      }

      final res =
          await ref.read(apiServiceProvider).cleanupStorage(keepUrls: keepUrls);
      await _refreshStorageStats();
      if (!mounted) return;
      final deleted = res['deleted_count'] ?? 0;
      final freedMb = res['freed_mb'] ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              Text('$deleted gereksiz dosya silindi ($freedMb MB açıldı).'),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Temizleme hatası: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isCleaningStorage = false);
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _saveAndTest() async {
    final notifier = ref.read(settingsProvider.notifier);
    await notifier.setServerUrl(_urlController.text);
    final info = await notifier.testConnection();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          info.reachable
              ? 'Bağlantı başarılı (${info.activeProvider})'
              : 'Bağlantı başarısız: ${info.errorMessage}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AppSettingsState>(settingsProvider, (previous, next) {
      if (previous?.serverUrl != next.serverUrl &&
          _urlController.text != next.serverUrl) {
        _urlController.text = next.serverUrl;
      }
    });

    final settingsState = ref.watch(settingsProvider);
    final downloadState = ref.watch(modelDownloadProvider);
    final health = settingsState.lastHealth;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Ayarlar & Sunucu Bağlantısı')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Backend Sunucu Adresi',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Yerel FastAPI sunucusu (ör. ${PhotoMyneApiService.defaultBaseUrl}) veya Cloudflare Tunnel URL adresinizi girin.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _urlController,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'Sunucu URL',
                      hintText: PhotoMyneApiService.defaultBaseUrl,
                      prefixIcon: Icon(Icons.dns_outlined),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        label: const Text(
                            'Localhost (${PhotoMyneApiService.defaultPort})'),
                        onPressed: () => _urlController.text =
                            PhotoMyneApiService.defaultBaseUrl,
                      ),
                      ActionChip(
                        label: const Text('Android Emulator (10.0.2.2)'),
                        onPressed: () => _urlController.text =
                            PhotoMyneApiService.androidEmulatorBaseUrl,
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: settingsState.isTestingConnection
                              ? null
                              : _saveAndTest,
                          icon: settingsState.isTestingConnection
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.network_check),
                          label: Text(
                            settingsState.isTestingConnection
                                ? 'Test Ediliyor...'
                                : 'Kaydet ve Bağlantıyı Test Et',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (health != null) ...[
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          health.reachable
                              ? Icons.check_circle
                              : Icons.error_outline,
                          color: health.reachable
                              ? Colors.green
                              : colorScheme.error,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          health.reachable
                              ? 'Sunucu Çevrimiçi'
                              : 'Sunucuya Erişilemiyor',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (health.reachable) ...[
                      Text('Aktif ONNX Sağlayıcı: ${health.activeProvider}'),
                      Text(
                          'Kullanılabilir Sağlayıcılar: ${health.availableProviders.join(", ")}'),
                      const SizedBox(height: 10),
                      const Text('Model Durumu:',
                          style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      for (final entry in health.models.entries)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              Icon(
                                (entry.value as Map)['available'] == true
                                    ? Icons.memory
                                    : Icons.auto_fix_normal,
                                size: 16,
                                color: (entry.value as Map)['available'] == true
                                    ? Colors.green
                                    : colorScheme.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${entry.key}: ${(entry.value as Map)['mode']} (${(entry.value as Map)['active_file'] ?? 'fallback'})',
                                  style: const TextStyle(fontSize: 13),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ] else
                      Text(health.errorMessage ?? 'Bilinmeyen bağlantı hatası'),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          _buildModelsCard(context, downloadState, settingsState),
          const SizedBox(height: 14),
          _buildStorageCard(context),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Görünüm Teması',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                          value: ThemeMode.system, label: Text('Sistem')),
                      ButtonSegment(
                          value: ThemeMode.light, label: Text('Açık')),
                      ButtonSegment(value: ThemeMode.dark, label: Text('Koyu')),
                    ],
                    selected: {settingsState.themeMode},
                    onSelectionChanged: (sel) => ref
                        .read(settingsProvider.notifier)
                        .setThemeMode(sel.first),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModelsCard(
    BuildContext context,
    ModelsDownloadState downloadState,
    AppSettingsState settingsState,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final notifier = ref.read(modelDownloadProvider.notifier);
    final settingsNotifier = ref.read(settingsProvider.notifier);
    const highEndKeys = [
      'face_restore_gpen1024',
      'upscale_clear_reality',
      'colorize_artistic',
      'scratch_repair',
      'denoise_deblur',
      'deblur_nafnet',
    ];
    final hasMissingHighEnd = highEndKeys.any((k) {
      for (final m in downloadState.models) {
        if (m.task == k) return !m.isReady;
      }
      return true;
    });

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'AI Modelleri & İndirme Takibi',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        downloadState.reachable
                            ? '${downloadState.readyCount}/${downloadState.requiredCount} zorunlu model hazır'
                            : 'Sunucuya erişilemiyor',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Durumu Yenile',
                  icon: const Icon(Icons.refresh),
                  onPressed: notifier.refresh,
                ),
              ],
            ),
            if (downloadState.reachable) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: (downloadState.isDownloading ||
                            (!downloadState.hasMissingRequired &&
                                !downloadState.hasFailures))
                        ? null
                        : () => notifier.startDownload(force: false),
                    icon: const Icon(Icons.download_for_offline_outlined),
                    label: Text(
                      downloadState.isDownloading
                          ? 'İndiriliyor (%${downloadState.overallProgressPct.toStringAsFixed(0)})'
                          : 'Eksik Modelleri İndir',
                    ),
                  ),
                  FilledButton.icon(
                    onPressed:
                        (downloadState.isDownloading || !hasMissingHighEnd)
                            ? null
                            : () => notifier.startDownload(models: highEndKeys),
                    icon: const Icon(Icons.auto_awesome),
                    label: const Text('Üst Düzey Modelleri İndir'),
                  ),
                  if (downloadState.isDownloading)
                    OutlinedButton.icon(
                      onPressed: notifier.cancelDownload,
                      icon: const Icon(Icons.cancel_outlined, size: 18),
                      label: const Text('İptal'),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'Varsayılan AI Model Profilleri',
                style: Theme.of(context)
                    .textTheme
                    .titleSmall
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: settingsState.faceModel,
                decoration: const InputDecoration(
                  labelText: 'Yüz Restorasyon Modeli',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'gpen_bfr_1024',
                    child: Text('GPEN-BFR 1024 (Üst Düzey)'),
                  ),
                  DropdownMenuItem(
                    value: 'restoreformer_plus_plus',
                    child: Text('RestoreFormer++ (Doğal Yüz)'),
                  ),
                  DropdownMenuItem(
                    value: 'codeformer',
                    child: Text('CodeFormer 512 (Hızlı)'),
                  ),
                ],
                onChanged: (val) {
                  if (val != null) {
                    settingsNotifier.setModelPreferences(faceModel: val);
                  }
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: settingsState.upscaleModel,
                decoration: const InputDecoration(
                  labelText: 'Çözünürlük Artırma (Upscale) Modeli',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'clear_reality_x4',
                    child: Text('ClearReality x4 (Üst Düzey Doğal)'),
                  ),
                  DropdownMenuItem(
                    value: 'ultra_sharp_x4',
                    child: Text('4x-UltraSharp (Keskin Detay)'),
                  ),
                  DropdownMenuItem(
                    value: 'realesr-general-x4v3',
                    child: Text('Real-ESRGAN x4 (Standart)'),
                  ),
                ],
                onChanged: (val) {
                  if (val != null) {
                    settingsNotifier.setModelPreferences(upscaleModel: val);
                  }
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: settingsState.colorizeModel,
                decoration: const InputDecoration(
                  labelText: 'Renklendirme Modeli',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'ddcolor_artistic',
                    child: Text('DDColor Artistic (Canlı & Sıcak)'),
                  ),
                  DropdownMenuItem(
                    value: 'ddcolor_modelscope',
                    child: Text('DDColor ModelScope (Doğal)'),
                  ),
                ],
                onChanged: (val) {
                  if (val != null) {
                    settingsNotifier.setModelPreferences(colorizeModel: val);
                  }
                },
              ),
              if (downloadState.isDownloading) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: downloadState.overallProgressPct > 0
                        ? (downloadState.overallProgressPct / 100.0)
                            .clamp(0.0, 1.0)
                        : null,
                    minHeight: 6,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              for (final item in downloadState.models)
                _buildModelItemTile(context, item, notifier, colorScheme),
            ] else ...[
              const SizedBox(height: 8),
              Text(
                downloadState.lastError ??
                    'Sunucuya bağlanıldığında model indirme durumu burada canlı izlenir.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildModelItemTile(
    BuildContext context,
    ModelDownloadItem item,
    ModelDownloadNotifier notifier,
    ColorScheme colorScheme,
  ) {
    final (String statusLabel, Color statusColor) = switch (item.status) {
      'ready' => ('Hazır', Colors.green),
      'downloading' => ('İndiriliyor', colorScheme.primary),
      'queued' => ('Sırada', colorScheme.secondary),
      'validating' => ('Doğrulanıyor', colorScheme.primary),
      'cancelled' => ('İptal Edildi', colorScheme.tertiary),
      'failed' => ('Hata', colorScheme.error),
      _ => ('Kurulu Değil', colorScheme.outline),
    };

    final hasTotal = item.totalBytes != null && item.totalBytes! > 0;
    final telemetry = <String>[];
    if (item.isDownloading) {
      telemetry.add('%${item.progressPct.toStringAsFixed(1)}');
      if (hasTotal) {
        telemetry.add(
          '${ModelDownloadItem.formatBytes(item.downloadedBytes)} / ${ModelDownloadItem.formatBytes(item.totalBytes!)}',
        );
      } else if (item.downloadedBytes > 0) {
        telemetry.add(ModelDownloadItem.formatBytes(item.downloadedBytes));
      }
      if (item.speedMbps > 0) {
        telemetry.add('${item.speedMbps.toStringAsFixed(1)} MB/s');
      }
      final eta = ModelDownloadItem.formatEta(item.etaSeconds);
      if (eta.isNotEmpty) {
        telemetry.add(eta);
      }
    } else if (item.isValidating) {
      telemetry.add('ONNX dosyası doğrulanıyor...');
    } else if (item.isReady &&
        item.totalBytes != null &&
        item.totalBytes! > 0) {
      telemetry.add(ModelDownloadItem.formatBytes(item.totalBytes!));
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border.all(
            color: colorScheme.outlineVariant.withValues(alpha: 0.7),
          ),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.filename,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ),
                if (item.optional)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'Opsiyonel',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    statusLabel,
                    style: TextStyle(
                      color: statusColor,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            if (item.description.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                item.description,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (item.isDownloading || item.isValidating) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: item.isValidating
                      ? null
                      : (hasTotal
                          ? (item.progressPct / 100.0).clamp(0.0, 1.0)
                          : null),
                  minHeight: 5,
                ),
              ),
            ],
            if (telemetry.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                telemetry.join(' • '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (item.isFailed) ...[
              const SizedBox(height: 6),
              if (item.error != null && item.error!.isNotEmpty)
                Text(
                  item.error!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colorScheme.error, fontSize: 12),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => notifier.startDownload(
                    models: [item.task],
                    force: true,
                  ),
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Tekrar Dene'),
                ),
              ),
            ] else if (!item.isReady && !item.isActive) ...[
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => notifier.startDownload(models: [item.task]),
                  icon: Icon(
                    item.status == 'cancelled'
                        ? Icons.play_arrow
                        : Icons.download,
                    size: 16,
                  ),
                  label: Text(
                    item.status == 'cancelled' ? 'Devam Et' : 'İndir',
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStorageCard(BuildContext context) {
    final fileCount = _storageStats?['file_count'];
    final totalMb = _storageStats?['total_mb'];

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Depolama & Önbellek',
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _storageStats != null
                            ? '$fileCount dosya • $totalMb MB sunucu çıktısı'
                            : 'Sunucu çıktı boyutu okunamadı',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Boyutu Yenile',
                  icon: _isLoadingStorage
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                  onPressed: _isLoadingStorage ? null : _refreshStorageStats,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed:
                        _isCleaningStorage ? null : _cleanupUnusedOutputs,
                    icon: _isCleaningStorage
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cleaning_services_outlined),
                    label: Text(
                      _isCleaningStorage
                          ? 'Temizleniyor...'
                          : 'Gereksiz Dosyaları Temizle',
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
