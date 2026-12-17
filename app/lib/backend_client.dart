/// JSON-lines client for the Python backend sidecar (backend_main.py).
///
/// Release layout (v0.9.7+): engine/ocr-backend.exe beside the
/// Flutter exe; old layout (backend beside exe) still accepted.
/// Dev fallback: `python backend/backend_main.py` found by walking up
/// from the working directory / exe directory, or OCR_BACKEND_CMD.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

class BackendException implements Exception {
  final String message;
  BackendException(this.message);
  @override
  String toString() => message;
}

class BackendEvent {
  final String name;
  final Map<String, dynamic> data;
  BackendEvent(this.name, this.data);
}

class BackendClient {
  Process? _process;
  int _nextId = 0;
  final _pending = <int, Completer<Map<String, dynamic>>>{};
  final _events = StreamController<BackendEvent>.broadcast();
  bool _dead = false;

  Stream<BackendEvent> get events => _events.stream;
  bool get isRunning => _process != null && !_dead;

  Future<void> start() async {
    final (exe, args) = _findBackend();
    _process = await Process.start(exe, args);
    _process!.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine, onDone: _onDead, onError: (_) => _onDead());
    _process!.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) => stderr.writeln('[backend] $line'));
    unawaited(_process!.exitCode.then((_) => _onDead()));
  }

  (String, List<String>) _findBackend() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final sep = Platform.pathSeparator;
    for (final rel in ['engine${sep}ocr-backend.exe', 'ocr-backend.exe']) {
      final bundled = File('$exeDir$sep$rel');
      if (Platform.isWindows && bundled.existsSync()) {
        return (bundled.path, const <String>[]);
      }
    }
    final override = Platform.environment['OCR_BACKEND_CMD'];
    if (override != null && override.isNotEmpty) {
      final parts = override.split(' ');
      return (parts.first, parts.sublist(1));
    }
    // Dev: walk up from cwd and exe dir looking for backend/backend_main.py.
    for (final start in [Directory.current.path, exeDir]) {
      var dir = Directory(start);
      for (var i = 0; i < 6; i++) {
        final cand = File('${dir.path}${sep}backend${sep}backend_main.py');
        if (cand.existsSync()) {
          return (Platform.isWindows ? 'python' : 'python3', [cand.path]);
        }
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
    }
    // Last resort: hope it is on PATH / beside us anyway.
    return ('$exeDir${sep}engine${sep}ocr-backend.exe', const <String>[]);
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(line) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final event = msg['event'];
    if (event is String) {
      _events.add(
        BackendEvent(
          event,
          (msg['data'] as Map?)?.cast<String, dynamic>() ?? {},
        ),
      );
      return;
    }
    final id = msg['id'];
    if (id is int) {
      final completer = _pending.remove(id);
      if (completer == null) return;
      if (msg['ok'] == true) {
        completer.complete(
          (msg['result'] as Map?)?.cast<String, dynamic>() ?? {},
        );
      } else {
        completer.completeError(
          BackendException('${msg['error'] ?? 'خطای ناشناخته'}'),
        );
      }
    }
  }

  void _onDead() {
    if (_dead) return;
    _dead = true;
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(BackendException('موتور برنامه بسته شد.'));
      }
    }
    _pending.clear();
    _events.add(BackendEvent('backend_dead', {}));
  }

  Future<Map<String, dynamic>> call(
    String cmd, [
    Map<String, dynamic> params = const {},
  ]) {
    final proc = _process;
    if (proc == null || _dead) {
      return Future.error(BackendException('موتور برنامه در دسترس نیست.'));
    }
    final id = ++_nextId;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    proc.stdin.writeln(jsonEncode({'id': id, 'cmd': cmd, 'params': params}));
    return completer.future;
  }

  Future<void> shutdown() async {
    try {
      await call('shutdown').timeout(const Duration(seconds: 2));
    } catch (_) {}
    _process?.kill();
  }
}
