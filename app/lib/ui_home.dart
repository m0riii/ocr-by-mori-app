part of 'main.dart';

// Home screen (OcrApp) — split from main.dart for v0.8.1.

class OcrApp extends StatefulWidget {
  final bool startDark;
  const OcrApp({super.key, required this.startDark});
  @override
  State<OcrApp> createState() => _OcrAppState();
}

class _OcrAppState extends State<OcrApp> {
  final _backend = BackendClient();
  // Dialogs must use a context below MaterialApp; this state's own
  // context is above it, so showDialog silently failed (viewer,
  // settings and confirms never opened).
  final _navKey = GlobalKey<NavigatorState>();
  final _searchController = TextEditingController();
  final _resultsScrollController = ScrollController();
  bool _dark = true; // default dark, settings may override
  bool _ready = false;
  String? _fatalError;
  Map<String, dynamic> _settings = {};
  Map<String, dynamic> _ping = {};
  List<String> _folders = [];
  List<Map<String, dynamic>> _history = [];
  List<Map<String, dynamic>> _results = [];
  List<Map<String, dynamic>> _archiveFiles = [];
  bool _searchMode = false;
  String _query = '';
  int? _selectedResultIndex;
  Map<String, dynamic>? _selectedBook;
  Map<String, dynamic> _indexStatus = {
    'done': 0,
    'total': 0,
    'paused': false,
    'active': false,
  };
  String _statusText = '';
  // Update-available flags driving the «جدید»/NEW badges on the
  // settings gear and inside Settings. Set by the 10-day background
  // check event and by manual checks in Settings (via callback).
  bool _appUpdateAvailable = false;
  bool _engineUpdateAvailable = false;
  String? _appUpdateVersion;
  String? _engineUpdateVersion;
  double? _convertProgress;
  bool _converting = false;
  // While a transfer dialog is open the home DropTarget must be
  // disabled: desktop_drop delivers drops to targets behind
  // dialogs too, so v0.9 OCR-converted files dropped for sending
  // (epub/txt appeared beside the source file).
  int _transferDialogs = 0;
  Timer? _searchDebounce;
  StreamSubscription<BackendEvent>? _eventSub;

  Tokens get t => Tokens(_dark);

  @override
  void initState() {
    super.initState();
    _dark = widget.startDark;
    _eventSub = _backend.events.listen(_onEvent);
    _boot();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _eventSub?.cancel();
    _searchController.dispose();
    _resultsScrollController.dispose();
    super.dispose();
  }

  Future<void> _boot() async {
    try {
      await _backend.start();
      _ping = await _backend.call('ping');
      _settings = await _backend.call('get_settings');
      L10n.lang = _settings['language'] == 'en' ? 'en' : 'fa';
      if (mounted && !widget.startDark) {
        setState(() => _dark = _settings['theme'] == 'dark');
      }
      await _refreshAll();
      if (!mounted) return;
      await _restoreSession();
      if (!mounted) return;
      setState(() => _ready = true);
      unawaited(_checkLicenseGate());
      unawaited(_maybeShowWhatsNew());
      final note = _ping['engine_note'];
      if (note is String && note.isNotEmpty) {
        setState(() => _statusText = note);
      }
      // Staged app update («بعداً» last time): prompt again on launch.
      unawaited(_promptStagedUpdateOnLaunch());
      // Automatic update check every 10 days (backend decides from
      // the stored last-check timestamp; silent unless an update
      // is available). No UI toggle.
      unawaited(
        _backend
            .call('update_check_tick')
            .catchError((_) => <String, dynamic>{}),
      );
    } catch (e) {
      if (mounted) setState(() => _fatalError = '$e');
    }
  }


  /// License gate (v0.9.7): expired -> blocking dialog with the
  /// device code + activation install; 14/7/1-day warning -> status
  /// line only. Trial/active/grace pass silently.
  Future<void> _checkLicenseGate() async {
    final lic = (_ping['license'] as Map?)?.cast<String, dynamic>();
    if (lic == null) return;
    if (lic['warning'] != null && mounted) {
      setState(
        () => _statusText = tr('licenseWarn', {'n': fa(lic['warning'])}),
      );
    }
    if (lic['status'] != 'expired') return;
    final ctx = _navKey.currentContext;
    if (ctx == null) return;
    await showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (dialogCtx) => Directionality(
        textDirection: L10n.dir,
        child: AlertDialog(
          title: Text(tr('licenseSection')),
          content: SizedBox(
            width: 460,
            child: _LicenseSection(backend: _backend, tokens: t),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final r = await _backend
                    .call('license_status')
                    .catchError((_) => <String, dynamic>{});
                if (r['status'] != 'expired' && dialogCtx.mounted) {
                  Navigator.pop(dialogCtx);
                }
              },
              child: Text(tr('ok')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _promptStagedUpdateOnLaunch() async {
    try {
      final r = await _backend.call('app_update_status');
      if (!mounted || r['staged'] != true) return;
      final version = '${r['version'] ?? ''}';
      setState(() {
        _appUpdateAvailable = true;
        _appUpdateVersion = version;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _navKey.currentContext;
        if (mounted && ctx != null) {
          unawaited(_promptStagedAppUpdate(ctx, _backend, version, _showError));
        }
      });
    } catch (_) {}
  }

  void _onEvent(BackendEvent e) {
    if (!mounted) return;
    switch (e.name) {
      case 'index_progress':
        setState(() => _indexStatus = e.data);
        if (!_searchMode) unawaited(_refreshArchive(throttled: true));
      case 'index_event':
        if (!_searchMode) unawaited(_refreshArchive(throttled: true));
      case 'convert_status':
        setState(() => _statusText = backendText('${e.data['text'] ?? ''}'));
      case 'convert_progress':
        final done = (e.data['done'] as num?)?.toInt() ?? 0;
        final total = (e.data['total'] as num?)?.toInt() ?? 0;
        setState(() {
          _convertProgress = total > 0 ? done / total : null;
          _statusText = tr('convertingPage', {
            'done': fa(done),
            'total': fa(total),
          });
        });
      case 'update_available':
        // Subtle notice + NEW badges; installing stays a manual
        // Settings action. Only ever set flags here (never clear):
        // this check compares engine package versions, so a known
        // model-only engine update must not be wiped by it.
        setState(() {
          if (e.data['app_newer'] == true) {
            _appUpdateAvailable = true;
            _appUpdateVersion = '${e.data['app_latest'] ?? ''}';
          }
          if (e.data['engine_newer'] == true) {
            _engineUpdateAvailable = true;
            _engineUpdateVersion = '${e.data['engine_latest'] ?? ''}';
          }
          _statusText = e.data['app_newer'] == true
              ? tr('updateAvailableApp', {'v': fa(e.data['app_latest'])})
              : tr('updateAvailableEngine', {'v': fa(e.data['engine_latest'])});
        });
      case 'transfer_request':
        final ctx = _navKey.currentContext;
        if (ctx != null) {
          unawaited(_withTransferDialog(
            () => _showTransferRequest(ctx, _backend, t, e.data),
          ));
        }
      case 'transfer_received':
        setState(
          () => _statusText = tr('receivedOk', {
            'name': e.data['fileName'] ?? '',
          }),
        );
      case 'backend_dead':
        if (_ready) {
          setState(() => _statusText = tr('backendClosed'));
        }
    }
  }

  DateTime _lastArchiveRefresh = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _refreshArchive({bool throttled = false}) async {
    if (throttled &&
        DateTime.now().difference(_lastArchiveRefresh) <
            const Duration(seconds: 3)) {
      return;
    }
    _lastArchiveRefresh = DateTime.now();
    try {
      final r = await _backend.call('archive_list');
      if (!mounted) return;
      setState(
        () => _archiveFiles = (r['files'] as List).cast<Map<String, dynamic>>(),
      );
    } catch (_) {}
  }

  Future<void> _refreshAll() async {
    final folders = await _backend.call('list_folders');
    final history = await _backend.call('history_list');
    final status = await _backend.call('index_status');
    await _refreshArchive();
    if (!mounted) return;
    setState(() {
      _folders = (folders['folders'] as List).cast<String>().toSet().toList();
      _history = (history['history'] as List).cast<Map<String, dynamic>>();
      _indexStatus = status;
    });
  }

  // ------------------------------------------------------ session restore
  // Theme/language restore in _boot from settings; folders/history
  // come from the backend index. The last query and selection are
  // persisted here so reopening the app looks like Mori left it.
  void _persistSession(Map<String, dynamic> patch) {
    _settings = {..._settings, ...patch};
    unawaited(
      _backend
          .call('set_settings', {'patch': patch})
          .then((r) => _settings = r)
          .catchError((_) => _settings),
    );
  }

  void _persistSelection(String? path, int page) {
    _persistSession({
      'last_selected_path': path ?? '',
      'last_selected_page': page,
    });
  }

  Future<void> _restoreSession() async {
    // Query/results restore only. The selection (and its bottom
    // bar) deliberately does NOT come back on startup (Mori
    // 2026-12-15: «هربار برنامه باز میشه این پایینش میاد، میشه نیاد؟»).
    final query = '${_settings['last_query'] ?? ''}'.trim();
    if (query.isEmpty) return;
    _searchController.text = query;
    _searchController.selection = TextSelection.collapsed(offset: query.length);
    await _doSearch(record: false);
  }

  void _selectResult(int i) {
    setState(() => _selectedResultIndex = i);
    _persistSelection(
      '${_results[i]['path'] ?? ''}',
      (_results[i]['page'] as num?)?.toInt() ?? 1,
    );
  }

  void _selectBook(Map<String, dynamic>? book, {int page = 1}) {
    setState(() => _selectedBook = book);
    _persistSelection(book?['path'] as String?, page);
  }

  // ------------------------------------------------------------- search
  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: 300),
      () => _doSearch(record: false),
    );
  }

  Future<void> _doSearch({required bool record}) async {
    final query = _searchController.text.trim();
    if (_settings['last_query'] != query) {
      _persistSession({'last_query': query});
    }
    if (query.isEmpty) {
      setState(() {
        _searchMode = false;
        _query = '';
        _results = [];
        _selectedResultIndex = null;
      });
      await _refreshArchive();
      return;
    }
    try {
      final r = await _backend.call('search', {
        'query': query,
        'record': record,
      });
      if (!mounted) return;
      setState(() {
        _searchMode = true;
        _query = query;
        _results = (r['results'] as List).cast<Map<String, dynamic>>();
        _selectedResultIndex = null;
      });
      if (record) {
        final h = await _backend.call('history_list');
        if (mounted) {
          setState(
            () =>
                _history = (h['history'] as List).cast<Map<String, dynamic>>(),
          );
        }
      }
    } catch (e) {
      if (mounted) _showError('$e');
    }
  }

  Future<void> _searchFromHistory(String term) async {
    _searchController.text = term;
    _searchController.selection = TextSelection.collapsed(offset: term.length);
    await _doSearch(record: true);
  }

  Future<void> _clearHistory() async {
    // No confirm dialog: Mori reported the button looked dead.
    setState(() => _history = []);
    try {
      await _backend.call('history_clear');
    } catch (e) {
      if (mounted) _showError('$e');
    }
  }

  // ------------------------------------------------------------ folders
  Future<void> _addFolder() async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: tr('pickSourceFolder'),
    );
    if (path == null) return;
    final r = await _backend.call('add_folder', {'path': path});
    if (!mounted) return;
    setState(() {
      _folders = (r['folders'] as List).cast<String>().toSet().toList();
      _indexStatus = r;
    });
    await _refreshArchive();
  }

  Future<void> _removeFolder(String folder) async {
    final name =
        folder.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).lastOrNull ??
        folder;
    if (!await _confirm(
      tr('removeFolder'),
      tr('removeFolderConfirm', {'name': name}),
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => _folders = _folders.where((f) => f != folder).toList());
    final Map<String, dynamic> r;
    try {
      r = await _backend.call('remove_folder', {'path': folder});
    } catch (e) {
      if (mounted) _showError('$e');
      return;
    }
    if (!mounted) return;
    setState(() {
      _folders = (r['folders'] as List).cast<String>().toSet().toList();
      _indexStatus = r;
      if ((_selectedBook?['path'] as String?)?.startsWith(folder) ?? false) {
        _selectedBook = null;
        _persistSelection(null, 1);
      }
    });
    await _refreshArchive();
  }

  Future<void> _togglePause() async {
    final paused = _indexStatus['paused'] == true;
    final r = await _backend.call(
      paused ? 'resume_indexing' : 'pause_indexing',
    );
    if (mounted) setState(() => _indexStatus = r);
  }

  // ---------------------------------------------------------- conversion
  Future<void> _pickFile() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: tr('pickFile'),
      type: FileType.custom,
      allowedExtensions: [
        'pdf',
        'png',
        'jpg',
        'jpeg',
        'webp',
        'bmp',
        'tif',
        'tiff',
        'xlsx',
        'xlsm',
      ],
    );
    final path = picked?.files.single.path;
    if (path != null) await _convert(path);
  }

  Future<void> _convert(String path) async {
    if (_converting) return;
    setState(() {
      _converting = true;
      _selectedBook = null;
      _convertProgress = 0;
      _statusText = tr('preparing');
    });
    try {
      final r = await _backend.call('convert_file', {'path': path});
      if (!mounted) return;
      setState(() {
        _convertProgress = 1;
        _statusText = tr('convertDone');
        _searchMode = false;
        _searchController.clear();
        _selectedBook = (r['book'] as Map?)?.cast<String, dynamic>();
      });
      _persistSession({'last_query': ''});
      _persistSelection(_selectedBook?['path'] as String?, 1);
      await _refreshArchive();
    } catch (e) {
      if (mounted) {
        setState(() {
          _convertProgress = 0;
          _statusText = tr('errorPrefix', {'e': e});
        });
        _showError(tr('convertError', {'e': e}));
      }
    } finally {
      if (mounted) setState(() => _converting = false);
    }
  }

  // -------------------------------------------------------------- theme
  Future<void> _setTheme(bool dark) async {
    setState(() => _dark = dark);
    _settings = await _backend.call('set_settings', {
      'patch': {'theme': dark ? 'dark' : 'light'},
    });
  }

  // ------------------------------------------------------------- helpers
  Future<bool> _confirm(String title, String body) async {
    final ok = await showDialog<bool>(
      context: _navKey.currentContext!,
      builder: (ctx) => Directionality(
        textDirection: L10n.dir,
        child: AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('no')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('yes')),
            ),
          ],
        ),
      ),
    );
    return ok ?? false;
  }

  void _showError(String message) {
    showDialog<void>(
      context: _navKey.currentContext!,
      builder: (ctx) => Directionality(
        textDirection: L10n.dir,
        child: AlertDialog(
          title: Text(tr('error')),
          content: Text(message),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('ok')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navKey,
      debugShowCheckedModeBanner: false,
      title: 'OCR by Mori',
      theme: ThemeData(
        fontFamily: 'Vazirmatn',
        useMaterial3: true,
        brightness: _dark ? Brightness.dark : Brightness.light,
        // Light stays the original blue; dark seeds the whole Material
        // scheme (FilledButton, SegmentedButton, TextButton…) emerald.
        colorScheme: ColorScheme.fromSeed(
          seedColor: _dark ? const Color(0xFF10B981) : const Color(0xFF2563EB),
          brightness: _dark ? Brightness.dark : Brightness.light,
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: t.dialogBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: _dark
                ? const BorderSide(
                    color: Color.fromRGBO(52, 211, 153, 0.25),
                  )
                : BorderSide.none,
          ),
        ),
      ),
      home: Directionality(
        textDirection: L10n.dir,
        child: Scaffold(body: _body()),
      ),
    );
  }

  Widget _body() {
    if (_fatalError != null) {
      return _gradient(
        Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              tr('engineStartFailed', {'e': _fatalError}),
              textAlign: TextAlign.center,
              style: TextStyle(color: t.textPrimary, fontSize: 16),
            ),
          ),
        ),
      );
    }
    if (!_ready) {
      return _gradient(
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _logo(),
              const SizedBox(height: 20),
              const CircularProgressIndicator(),
              const SizedBox(height: 12),
              Text(
                tr('preparing'),
                style: TextStyle(color: t.textMuted, fontSize: 15),
              ),
            ],
          ),
        ),
      );
    }
    return DropTarget(
      enable: _transferDialogs == 0,
      onDragDone: (detail) {
        if (detail.files.isNotEmpty) {
          unawaited(_convert(detail.files.first.path));
        }
      },
      child: _gradient(
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(),
                  const SizedBox(height: 14),
                  _searchField(),
                  if (_history.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _historyRow(),
                  ],
                  const SizedBox(height: 12),
                  _toolbarRow(),
                  if (_indexStatus['active'] == true) ...[
                    const SizedBox(height: 10),
                    _indexingRow(),
                  ],
                  const SizedBox(height: 14),
                  Expanded(child: _listArea()),
                  if (_statusText.isNotEmpty || _converting) ...[
                    const SizedBox(height: 8),
                    _statusBar(),
                  ],
                  if (_selectedBook != null) ...[
                    const SizedBox(height: 10),
                    _selectedBar(_selectedBook!),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _gradient(Widget child) {
    if (!_dark) {
      // Light theme: untouched blue-white gradient.
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: t.bgGradient,
          ),
        ),
        child: child,
      );
    }
    // Dark theme: obsidian-emerald base with soft radial emerald
    // ambient halos behind the content (approved preview look).
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF030A08), Color(0xFF05120D), Color(0xFF071611)],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: -220,
            right: -140,
            width: 640,
            height: 640,
            child: _halo(const Color(0x3D10B981)),
          ),
          Positioned(
            bottom: -260,
            left: -180,
            width: 720,
            height: 720,
            child: _halo(const Color(0x3310B981)),
          ),
          Positioned(
            top: 180,
            left: 40,
            width: 460,
            height: 460,
            child: _halo(const Color(0x1F34D399)),
          ),
          child,
        ],
      ),
    );
  }

  Widget _halo(Color color) => IgnorePointer(
    child: DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color, color.withValues(alpha: 0)],
          stops: const [0.0, 1.0],
        ),
      ),
    ),
  );

  Widget _logo() {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: _ShineLogo(
        asset: t.dark ? 'assets/logo.png' : 'assets/logo_dark.png',
        dark: t.dark,
      ),
    );
  }

  Widget _header() {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        children: [
          _logo(),
          const Spacer(),
          _BlueButton(
            label: '⇄ ${tr('transfer')}',
            onTap: _openTransfer,
            tokens: t,
          ),
          const SizedBox(width: 10),
          _themeToggleButton(),
          const SizedBox(width: 8),
          Stack(
            clipBehavior: Clip.none,
            children: [
              _iconButton(
                Icons.settings_outlined,
                tooltip: tr('settings'),
                onTap: _openSettings,
              ),
              if (_appUpdateAvailable || _engineUpdateAvailable)
                PositionedDirectional(
                  top: -6,
                  end: -8,
                  child: IgnorePointer(
                    child: _NewBadge(compact: true, dark: _dark),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _iconButton(
    IconData icon, {
    required VoidCallback onTap,
    String? tooltip,
  }) {
    return Tooltip(
      message: tooltip ?? '',
      child: Material(
        color: _dark ? Colors.transparent : t.iconBtnBg,
        borderRadius: BorderRadius.circular(12),
        elevation: _dark ? 0 : 1,
        shadowColor: Colors.black.withValues(alpha: 0.08),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            width: 44,
            height: 44,
            decoration: _dark
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color.fromRGBO(24, 74, 58, 0.55),
                        Color.fromRGBO(7, 25, 20, 0.68),
                      ],
                    ),
                    border: Border.all(
                      color: const Color.fromRGBO(52, 211, 153, 0.24),
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color.fromRGBO(0, 0, 0, 0.30),
                        blurRadius: 10,
                        offset: Offset(0, 4),
                      ),
                    ],
                  )
                : null,
            child: Icon(icon, size: 22, color: t.iconColor),
          ),
        ),
      ),
    );
  }

  /// Theme toggle: glowing emerald/silver crescent moon in dark mode,
  /// sun in light mode.
  Widget _themeToggleButton() {
    return Tooltip(
      message: _dark ? tr('lightTheme') : tr('darkTheme'),
      child: Material(
        color: _dark ? Colors.transparent : t.iconBtnBg,
        borderRadius: BorderRadius.circular(12),
        elevation: _dark ? 0 : 1,
        shadowColor: Colors.black.withValues(alpha: 0.08),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _setTheme(!_dark),
          child: _dark
              ? Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color.fromRGBO(24, 74, 58, 0.62),
                        Color.fromRGBO(7, 25, 20, 0.72),
                      ],
                    ),
                    border: Border.all(
                      color: const Color.fromRGBO(52, 211, 153, 0.30),
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color.fromRGBO(52, 211, 153, 0.18),
                        blurRadius: 16,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      IgnorePointer(
                        child: ImageFiltered(
                          imageFilter: ui.ImageFilter.blur(
                            sigmaX: 7,
                            sigmaY: 7,
                          ),
                          child: const Icon(
                            Icons.dark_mode_rounded,
                            size: 21,
                            color: Color(0xFF34D399),
                          ),
                        ),
                      ),
                      const Icon(
                        Icons.dark_mode_rounded,
                        size: 21,
                        color: Color(0xFFD1FAE5),
                      ),
                    ],
                  ),
                )
              : SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(
                    Icons.wb_sunny_outlined,
                    size: 22,
                    color: t.iconColor,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _searchField() {
    final field = Container(
      height: 56,
      decoration: BoxDecoration(
        color: _dark ? null : t.fieldBg,
        gradient: _dark
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: t.fieldGradient,
              )
            : null,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.fieldBorder),
        boxShadow: [
          BoxShadow(
            color: _dark
                ? const Color.fromRGBO(0, 0, 0, 0.35)
                : Colors.black.withValues(alpha: 0.05),
            blurRadius: _dark ? 20 : 12,
            offset: Offset(0, _dark ? 8 : 4),
          ),
          if (_dark)
            const BoxShadow(
              color: Color.fromRGBO(16, 185, 129, 0.10),
              blurRadius: 26,
              spreadRadius: 1,
            ),
        ],
      ),
      child: TextField(
        controller: _searchController,
        textAlign: L10n.en ? TextAlign.left : TextAlign.right,
        textDirection: L10n.dir,
        style: TextStyle(fontSize: 17, color: t.textPrimary),
        decoration: InputDecoration(
          hintText: tr('searchHint'),
          hintStyle: TextStyle(color: t.textMuted, fontSize: 17),
          hintTextDirection: L10n.dir,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 16,
          ),
          suffixIcon: _SearchIconButton(
            color: t.textMuted,
            hoverColor: t.accent,
            onTap: () {
              _searchDebounce?.cancel();
              _doSearch(record: true);
            },
          ),
        ),
        onChanged: _onSearchChanged,
        // Enter = submitted search: only this is saved to history.
        onSubmitted: (_) => _doSearch(record: true),
      ),
    );
    if (!_dark) return field;
    // Frosted glass blur only on this single fixed field (never on
    // scrolling lists), so scrolling stays smooth.
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: field,
      ),
    );
  }

  Widget _historyRow() {
    // «پاک کردن همه» is pinned outside the scrolling chips, so it can
    // never be pushed off-screen (v0.5 bug).
    return Row(
      children: [
        Text(
          tr('history'),
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: t.textPrimary,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final h in _history)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: _historyChip(
                      '${h['query']}',
                      active: h['query'] == _query && _searchMode,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        _clearAllButton(),
      ],
    );
  }

  Widget _historyChip(String term, {bool active = false}) {
    return Material(
      color: t.chipBg,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => _searchFromHistory(term),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? t.accent : t.chipBorder,
              width: active ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.history, size: 15, color: t.textMuted),
              const SizedBox(width: 6),
              Text(term, style: TextStyle(fontSize: 14, color: t.textPrimary)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _clearAllButton() {
    final red = _dark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
    return Material(
      color: _dark
          ? const Color.fromRGBO(254, 202, 202, 0.12)
          : const Color(0xFFFEE2E2),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: _clearHistory,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: red),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_outline, size: 15, color: red),
              const SizedBox(width: 6),
              Text(
                tr('clearAll'),
                style: TextStyle(
                  fontSize: 14,
                  color: red,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolbarRow() {
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                if (_folders.isEmpty)
                  Text(
                    tr('noFolder'),
                    style: TextStyle(fontSize: 13, color: t.textMuted),
                  ),
                if (_folders.length > 5)
                  // Many folders: stacked-cards chip, click opens a
                  // floating menu listing them all (Mori's mockup).
                  _FolderStack(
                    folders: _folders,
                    tokens: t,
                    onRemove: _removeFolder,
                  )
                else
                  for (final folder in _folders)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: _folderChip(folder),
                    ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        _blueButton(
          label: tr('convertFile'),
          onTap: _converting ? null : () => unawaited(_pickFile()),
        ),
        const SizedBox(width: 10),
        _blueButton(
          label: tr('addFolder'),
          onTap: () => unawaited(_addFolder()),
        ),
      ],
    );
  }

  /// Gradient folder chip with folder icon + name + ×, with the same
  /// lively hover as the blue buttons (Mori: chip felt dead).
  Widget _folderChip(String folder) {
    final name =
        folder.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).lastOrNull ??
        folder;
    return _FolderChip(
      name: name,
      path: folder,
      tokens: t,
      onRemove: () => _removeFolder(folder),
    );
  }

  Widget _blueButton({required String label, VoidCallback? onTap}) {
    return _BlueButton(label: label, onTap: onTap, tokens: t);
  }

  Widget _indexingRow() {
    final done = (_indexStatus['done'] as num?)?.toInt() ?? 0;
    final total = (_indexStatus['total'] as num?)?.toInt() ?? 0;
    final paused = _indexStatus['paused'] == true;
    final percent =
        (_indexStatus['percent'] as num?)?.toDouble() ??
        (total > 0 ? done * 100 / total : 0.0);
    // One decimal so a big file visibly moves (0.4٪, 0.9٪…) instead
    // of sitting on ۰٪ while the first pages are read.
    final percentText = fa(
      percent == percent.roundToDouble()
          ? percent.toInt()
          : percent.toStringAsFixed(1),
    );
    final page = (_indexStatus['page'] as num?)?.toInt() ?? 0;
    final pages = (_indexStatus['pages'] as num?)?.toInt() ?? 0;
    final stage = '${_indexStatus['stage'] ?? ''}';
    final currentFile = '${_indexStatus['current_file'] ?? ''}';
    final String label;
    if (paused) {
      label = tr('indexingPaused', {'done': fa(done), 'total': fa(total)});
    } else if (pages > 0) {
      label = tr('indexingDetail', {
        'percent': percentText,
        'page': fa(page),
        'pages': fa(pages),
      });
    } else {
      label = tr('indexingPercent', {'percent': percentText});
    }
    final detail = [
      if (stage.isNotEmpty) _stageText(stage),
      if (currentFile.isNotEmpty) currentFile,
      if (total > 1)
        tr('indexingProgress', {'done': fa(done), 'total': fa(total)}),
    ].join(' — ');
    return Row(
      children: [
        _blueButton(
          label: paused ? tr('resume') : tr('pause'),
          onTap: () => unawaited(_togglePause()),
        ),
        if (!paused) ...[
          const SizedBox(width: 12),
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: t.accent,
            ),
          ),
        ],
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                detail.isEmpty ? label : '$label — $detail',
                style: TextStyle(fontSize: 14, color: t.textBody),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: (percent / 100).clamp(0.0, 1.0),
                  minHeight: 6,
                  backgroundColor: t.fieldBg,
                  color: t.accent,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Backend stage strings are Persian; translate the known ones in
  /// English mode, pass anything else through.
  String _stageText(String stage) {
    if (!L10n.en) return stage;
    return switch (stage) {
      'در حال آماده‌سازی موتور…' => 'Preparing the engine…',
      'در حال خواندن صفحات…' => 'Reading pages…',
      'متن آمادهٔ فایل خوانده شد' => 'Embedded text read',
      _ => stage,
    };
  }

  Widget _statusBar() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_statusText.isNotEmpty)
          Text(
            _statusText,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: t.textBody),
          ),
        if (_converting) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: _convertProgress,
              minHeight: 6,
              backgroundColor: t.fieldBg,
              color: t.accent,
            ),
          ),
        ],
      ],
    );
  }

  // ------------------------------------------------------------ list area
  Widget _listArea() {
    // scrollbars:false suppresses the automatic desktop scrollbar;
    // the results list adds its own explicit one (see _resultsList).
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: _searchMode ? _resultsList() : _archiveList(),
    );
  }

  Widget _emptyCard(String text) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: t.dark ? null : t.cardBg,
        gradient: t.dark
            ? LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: t.cardGradient,
              )
            : null,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.cardBorder),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 15, color: t.textBody, height: 1.9),
      ),
    );
  }

  Widget _resultsList() {
    if (_results.isEmpty) {
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: _emptyCard(tr('nothingFound')),
      );
    }
    // Explicit Scrollbar so Mori can see how many results there are
    // and drag the thumb. The surrounding ScrollConfiguration
    // (scrollbars:false in _listArea) only suppresses the automatic
    // desktop scrollbar; this explicit one still shows.
    return Scrollbar(
      controller: _resultsScrollController,
      thumbVisibility: true,
      trackVisibility: true,
      interactive: true,
      thickness: 10,
      radius: const Radius.circular(5),
      child: ListView.separated(
        controller: _resultsScrollController,
        // Gutter on the scrollbar side (end: left in RTL fa, right
        // in LTR en) so cards never sit under the thumb.
        padding: const EdgeInsetsDirectional.only(end: 18, bottom: 4),
        itemCount: _results.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (ctx, i) => _ResultCard(
          tokens: t,
          result: _results[i],
          selected: _selectedResultIndex == i,
          onSelect: () => _selectResult(i),
          onOpen: () => unawaited(_openResultPdf(i)),
          onText: () {
            _selectResult(i);
            _openViewer(
              fileId: (_results[i]['file_id'] as num).toInt(),
              page: (_results[i]['page'] as num).toInt(),
              query: _query,
            );
          },
        ),
      ),
    );
  }

  Future<void> _openResultPdf(int i) async {
    _selectResult(i);
    setState(() => _statusText = tr('openingFile'));
    try {
      await _backend.call('open_pdf_at_page', {
        'path': _results[i]['path'],
        'page': _results[i]['page'],
      });
      if (mounted) setState(() => _statusText = '');
    } catch (e) {
      if (mounted) _showError(tr('openFailed', {'e': e}));
    }
  }

  Widget _archiveList() {
    if (_archiveFiles.isEmpty) {
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: _emptyCard(tr('archiveEmpty')),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 4),
      itemCount: _archiveFiles.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final row = _archiveFiles[i];
        final status = row['status'];
        final sub = switch (status) {
          'done' => tr(isExcelPath(row['path']) ? 'sheets' : 'pages', {
            'n': fa(row['pages'] ?? 0),
          }),
          'indexing' => tr('indexing'),
          'error' => tr('indexError'),
          _ => tr('indexPending'),
        };
        final selected = _selectedBook?['id'] == row['id'];
        return Container(
          decoration: BoxDecoration(
            color: t.dark ? null : (selected ? t.selectedBg : t.cardBg),
            gradient: t.dark
                ? LinearGradient(
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                    colors: selected ? t.selectedGradient : t.cardGradient,
                  )
                : null,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? t.accent : t.cardBorder,
              width: selected ? 1.5 : 1,
            ),
            boxShadow: t.dark
                ? [
                    BoxShadow(
                      color: selected
                          ? const Color.fromRGBO(16, 185, 129, 0.22)
                          : const Color.fromRGBO(0, 0, 0, 0.35),
                      blurRadius: selected ? 22 : 14,
                      offset: const Offset(0, 6),
                    ),
                  ]
                : null,
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _selectBook(row),
              onDoubleTap: () {
                _selectBook(row);
                unawaited(
                  _backend.call('open_pdf_at_page', {
                    'path': row['path'],
                    'page': 1,
                  }),
                );
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${row['title'] ?? row['path']}',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: t.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sub,
                      style: TextStyle(fontSize: 13, color: t.textMuted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _selectedBar(Map<String, dynamic> book) {
    final status = book['status'];
    final info = switch (status) {
      'done' => tr(isExcelPath(book['path']) ? 'sheets' : 'pages', {
        'n': fa(book['pages'] ?? 0),
      }),
      'indexing' => tr('indexing'),
      'error' => tr('errorPrefix', {
        'e': '${book['error'] ?? ''}'.substring(
          0,
          ('${book['error'] ?? ''}'.length).clamp(0, 80),
        ),
      }),
      _ => tr('indexPending'),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
      decoration: BoxDecoration(
        color: t.dark ? null : t.cardBg,
        gradient: t.dark
            ? LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: t.cardGradient,
              )
            : null,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.cardBorder),
        boxShadow: t.dark
            ? const [
                BoxShadow(
                  color: Color.fromRGBO(0, 0, 0, 0.35),
                  blurRadius: 18,
                  offset: Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${book['title'] ?? book['path']}',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: t.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: tr('close'),
                icon: Icon(Icons.close, color: t.textMuted),
                onPressed: () => _selectBook(null),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(info, style: TextStyle(fontSize: 13, color: t.textMuted)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _blueButton(
                label: tr('downloadEpub'),
                onTap: book['epub'] == null
                    ? null
                    : () => unawaited(
                        _backend.call('open_path', {'path': book['epub']}),
                      ),
              ),
              _blueButton(
                label: tr('searchablePdf'),
                onTap: book['searchable_pdf'] == null
                    ? null
                    : () => unawaited(
                        _backend.call('open_path', {
                          'path': book['searchable_pdf'],
                        }),
                      ),
              ),
              _blueButton(
                label: tr('showText'),
                onTap: book['id'] == null
                    ? null
                    : () => _openViewer(
                        fileId: (book['id'] as num).toInt(),
                        page: 1,
                      ),
              ),
              _blueButton(
                label: tr('copyText'),
                onTap: (book['text_file'] == null && status != 'done')
                    ? null
                    : () => unawaited(_copyBookText(book)),
              ),
              _blueButton(
                label: tr('openFolder'),
                onTap: () {
                  final p = '${book['epub'] ?? book['path']}';
                  final dir = p.substring(
                    0,
                    p.lastIndexOf(RegExp(r'[\\/]')) > 0
                        ? p.lastIndexOf(RegExp(r'[\\/]'))
                        : p.length,
                  );
                  unawaited(_backend.call('open_path', {'path': dir}));
                },
              ),
              _blueButton(
                label: tr('deleteFromArchive'),
                onTap: () => unawaited(_deleteBook(book)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _copyBookText(Map<String, dynamic> book) async {
    String text;
    final textFile = book['text_file'] as String?;
    if (textFile != null && File(textFile).existsSync()) {
      text = await File(textFile).readAsString();
    } else if (book['id'] != null) {
      final r = await _backend.call('get_book_pages', {
        'file_id': (book['id'] as num).toInt(),
      });
      text = (r['pages'] as List)
          .map((p) => '${(p as Map)['text']}')
          .join('\n\n');
    } else {
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) setState(() => _statusText = tr('textCopied'));
  }

  Future<void> _deleteBook(Map<String, dynamic> book) async {
    final title = book['title'] ?? book['path'];
    if (!await _confirm(tr('delete'), tr('deleteConfirm', {'title': title})))
      return;
    await _backend.call('delete_book', {
      if (book['id'] != null) 'file_id': (book['id'] as num).toInt(),
      'source': book['path'],
    });
    if (!mounted) return;
    _selectBook(null);
    await _refreshArchive();
  }

  // ----------------------------------------------------------- text viewer
  Future<void> _openViewer({
    required int fileId,
    required int page,
    String query = '',
  }) async {
    Map<String, dynamic> r;
    try {
      r = await _backend.call('get_book_pages', {'file_id': fileId});
    } catch (e) {
      if (mounted) _showError('$e');
      return;
    }
    final pages = (r['pages'] as List).cast<Map<String, dynamic>>();
    if (!mounted) return;
    if (pages.isEmpty) {
      _showError(tr('noTextYet'));
      return;
    }
    final file = (r['file'] as Map).cast<String, dynamic>();
    await showDialog<void>(
      context: _navKey.currentContext!,
      builder: (ctx) => _TextViewerDialog(
        tokens: t,
        backend: _backend,
        fileId: fileId,
        filePath: '${file['path']}',
        title: '${file['title'] ?? file['path']}',
        pages: pages,
        initialPage: page,
        query: query,
        layoutMode: _settings['text_view_mode_v2'] == 'layout',
        // Opens the page currently visible in the viewer, not the
        // page the viewer was first opened at.
        onOpenFile: (visiblePage) => unawaited(
          _backend.call('open_pdf_at_page', {
            'path': file['path'],
            'page': visiblePage,
          }),
        ),
        // «ارسال فایل»: transfer dialog preloaded with the visible
        // page; backend extracts it as a single-page PDF on send.
        onSendFile: (visiblePage) {
          final ctx = _navKey.currentContext;
          if (ctx == null) return;
          unawaited(_withTransferDialog(
            () => showDialog<void>(
              context: ctx,
              builder: (_) => _TransferDialog(
                backend: _backend,
                tokens: t,
                pageFilePath: '${file['path']}',
                pageNumber: visiblePage,
              ),
            ),
          ));
        },
      ),
    );
  }

  // -------------------------------------------------------------- settings
  void _setUpdateState({
    required bool appAvailable,
    required bool engineAvailable,
    String? appVersion,
    String? engineVersion,
  }) {
    if (!mounted) return;
    setState(() {
      _appUpdateAvailable = appAvailable;
      _engineUpdateAvailable = engineAvailable;
      _appUpdateVersion = appVersion;
      _engineUpdateVersion = engineVersion;
    });
  }


  /// Runs [body] with the home drop-to-convert target disabled.
  Future<void> _withTransferDialog(Future<void> Function() body) async {
    if (mounted) setState(() => _transferDialogs++);
    try {
      await body();
    } finally {
      if (mounted) setState(() => _transferDialogs--);
    }
  }

  void _openTransfer() {
    final ctx = _navKey.currentContext;
    if (ctx == null) return;
    unawaited(_withTransferDialog(
      () => showDialog<void>(
        context: ctx,
        builder: (_) => _TransferDialog(backend: _backend, tokens: t),
      ),
    ));
  }

  /// What's-new popup at the top after an update (Mori 2026-12-15):
  /// short and general, shown once per version.
  Future<void> _maybeShowWhatsNew() async {
    final version = '${_ping['app_version'] ?? ''}';
    if (version.isEmpty) return;
    final seen = '${_settings['last_seen_version'] ?? ''}';
    if (seen == version) return;
    _persistSession({'last_seen_version': version});
    if (seen.isEmpty) return; // first install: no popup
    final key = 'whatsNew${version.replaceAll('.', '')}';
    final body = tr(key);
    if (body == key) return; // no notes written for this version
    final ctx = _navKey.currentContext;
    if (!mounted || ctx == null) return;
    await showDialog<void>(
      context: ctx,
      builder: (dialogCtx) => Directionality(
        textDirection: L10n.dir,
        child: AlertDialog(
          alignment: Alignment.topCenter,
          backgroundColor: t.dialogBg,
          title: Text(
            tr('whatsNewTitle', {'v': fa(version)}),
            style: TextStyle(color: t.textPrimary),
          ),
          content: Text(
            body,
            style: TextStyle(fontSize: 16, height: 1.9, color: t.textBody),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: Text(tr('ok')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSettings() async {
    _settings = await _backend.call('get_settings');
    if (!mounted) return;
    await showDialog<void>(
      context: _navKey.currentContext!,
      builder: (ctx) => _SettingsDialog(
        tokens: t,
        backend: _backend,
        ping: _ping,
        settings: _settings,
        dark: _dark,
        onTheme: (dark) async {
          await _setTheme(dark);
          if (mounted) setState(() {});
        },
        onLanguage: (lang) async {
          L10n.lang = lang;
          if (mounted) setState(() {});
          _settings = await _backend.call('set_settings', {
            'patch': {'language': lang},
          });
        },
        onSettingsChanged: (s) => _settings = s,
        appUpdateAvailable: _appUpdateAvailable,
        engineUpdateAvailable: _engineUpdateAvailable,
        appUpdateVersion: _appUpdateVersion,
        engineUpdateVersion: _engineUpdateVersion,
        onUpdateStateChanged: _setUpdateState,
        confirm: _confirm,
        showError: _showError,
      ),
    );
    // Theme/language may have changed inside the dialog.
    if (mounted) {
      _settings = await _backend.call('get_settings');
      setState(() {
        _dark = _settings['theme'] == 'dark';
        L10n.lang = _settings['language'] == 'en' ? 'en' : 'fa';
      });
    }
  }
}

/// Search result card: title + page + highlighted snippet, hover-expand
/// 3 -> 5 lines after the pointer rests 300ms (animated), single-click
/// select, double-click open PDF at page, «متن» opens the text viewer.
