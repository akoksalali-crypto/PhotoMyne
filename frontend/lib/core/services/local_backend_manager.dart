import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../network/api_client.dart';

class LocalBackendManager {
  LocalBackendManager._();

  static final LocalBackendManager instance = LocalBackendManager._();

  Process? _managedProcess;
  Future<bool>? _inFlight;

  Future<bool> ensureRunning({required String serverUrl}) {
    if (!Platform.isWindows) return Future.value(false);
    return _inFlight ??= _ensureRunningInternal(serverUrl).whenComplete(() {
      _inFlight = null;
    });
  }

  Future<bool> _ensureRunningInternal(String serverUrl) async {
    final uri = Uri.tryParse(serverUrl.trim());
    if (uri == null || !uri.hasAuthority) return false;

    final host = uri.host.toLowerCase();
    if (host != '127.0.0.1' && host != 'localhost') {
      return false;
    }

    final port = uri.hasPort ? uri.port : PhotoMyneApiService.defaultPort;
    final healthUri = Uri(
      scheme: uri.scheme.isEmpty ? 'http' : uri.scheme,
      host: '127.0.0.1',
      port: port,
      path: '/api/v1/health',
    );

    if (await _isHealthy(healthUri)) {
      return true;
    }

    final backendDir = _findBackendDir();
    if (backendDir == null) {
      return false;
    }

    final venvPython = File(
      p.join(backendDir.path, '.venv', 'Scripts', 'python.exe'),
    );
    final pythonExe = venvPython.existsSync() ? venvPython.path : 'python';

    try {
      final proc = await Process.start(
        pythonExe,
        [
          '-m',
          'uvicorn',
          'app.main:app',
          '--host',
          '127.0.0.1',
          '--port',
          '$port',
        ],
        workingDirectory: backendDir.path,
        runInShell: false,
      );
      _managedProcess = proc;

      proc.stdout.drain<void>().catchError((_) {});
      proc.stderr.drain<void>().catchError((_) {});
      unawaited(
        proc.exitCode.then((_) {
          if (identical(_managedProcess, proc)) {
            _managedProcess = null;
          }
        }),
      );

      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (DateTime.now().isBefore(deadline)) {
        if (await _isHealthy(healthUri)) {
          return true;
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      return await _isHealthy(healthUri);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _isHealthy(Uri healthUri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 1500);
    try {
      final req = await client
          .getUrl(healthUri)
          .timeout(const Duration(milliseconds: 1500));
      final res = await req.close().timeout(const Duration(milliseconds: 1500));
      await res.drain<void>();
      return res.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Directory? _findBackendDir() {
    final seeds = <Directory>[
      File(Platform.resolvedExecutable).parent,
      Directory.current,
    ];

    for (final seed in seeds) {
      Directory current = seed;
      for (var depth = 0; depth < 8; depth++) {
        final candidate = Directory(p.join(current.path, 'backend'));
        final mainPy = File(p.join(candidate.path, 'app', 'main.py'));
        if (candidate.existsSync() && mainPy.existsSync()) {
          return candidate;
        }
        final parent = current.parent;
        if (parent.path == current.path) break;
        current = parent;
      }
    }
    return null;
  }

  void stop() {
    final proc = _managedProcess;
    _managedProcess = null;
    if (proc != null) {
      try {
        proc.kill(ProcessSignal.sigterm);
      } catch (_) {}
    }
  }
}
