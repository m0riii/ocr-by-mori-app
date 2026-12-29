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
  String _convertingFile = '';
  // While a transfer dialog is open the home DropTarget must be
  // disabled: desktop_drop delivers drops to targets behind
  // dialogs too, so v0.9 OCR-converted files dropped for sending
  // (epub/txt appeared beside the source file).
  int _transferDialogs = 0;
  Timer? _searchDebounce;
  // v1.0.2: monotonic search sequence so a slow, stale backend reply
  // never overwrites a newer query's results.
  int _searchSeq = 0;
  Timer? _licenseTimer;
  bool _licenseDialogOpen = false;
  // v1.0.2 archive library view state (filters/sort/grid).
  String _archiveFilter = 'all'; // all | pdf | image | excel
  String _archiveSort = 'newest'; // newest | name | type | size
  bool _archiveGrid = true;
  bool _copyFlash = false; // copy button briefly shows the green check
  String? _archiveDocFilter; // null = every doc-type tag
  final _collapsedGroups = <String>{};
  StreamSubscription<BackendEvent>? _eventSub;

  Tokens get t => Tokens(_dark);

  @override
  void initState() {
    super.initState();
    _dark = widget.startDark;
    _eventSub = _backend.events.listen(_onEvent);
    _boot();
    // v1.0.2: periodic in-app license check (every 4 hours) so an app
    // left running continuously still enforces expiry.
    _licenseTimer = Timer.periodic(
      const Duration(hours: 4),
      (_) => unawaited(_refreshLicense()),
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _licenseTimer?.cancel();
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


  /// Periodic license check (v1.0.2): silently refreshes status and
  /// re-opens the blocking dialog if the trial/year expired while the
  /// app stayed open.
  Future<void> _refreshLicense() async {
    try {
      final r = await _backend.call('license_status');
      if (!mounted) return;
      _ping = {..._ping, 'license': r};
      if (r['warning'] != null) {
        setState(
          () => _statusText = tr('licenseWarn', {'n': fa(r['warning'])}),
        );
      }
      if (r['status'] == 'expired' && !_licenseDialogOpen) {
        unawaited(_checkLicenseGate());
      }
    } catch (_) {}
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
    if (_licenseDialogOpen) return;
    final ctx = _navKey.currentContext;
    if (ctx == null) return;
    _licenseDialogOpen = true;
    try {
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
                  if (!mounted) return;
                  _ping = {..._ping, 'license': r};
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
    } finally {
      _licenseDialogOpen = false;
    }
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
    _searchDebounce?.cancel();
    final seq = ++_searchSeq;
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
      // Stale reply (a newer search started meanwhile): drop it.
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchMode = true;
        _query = query;
        _results = (r['results'] as List).cast<Map<String, dynamic>>();
        _selectedResultIndex = null;
      });
      if (record) {
        final h = await _backend.call('history_list');
        if (mounted && seq == _searchSeq) {
          setState(
            () =>
                _history = (h['history'] as List).cast<Map<String, dynamic>>(),
          );
        }
      }
    } catch (e) {
      if (mounted && seq == _searchSeq) _showError('$e');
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
      _convertingFile = path.split(RegExp(r'[\\/]')).last;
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
      if (mounted) {
        setState(() {
          _converting = false;
          _convertingFile = '';
        });
      }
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
                  if (_indexStatus['active'] == true || _converting) ...[
                    const SizedBox(height: 10),
                    _liveStatusPill(),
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
    // Liquid-glass backdrop in both themes: base gradient plus soft
    // ambient halos (emerald glows in dark, crystal sky-blue in light).
    final glowA = _dark
        ? const Color(0x3D10B981)
        : const Color(0x402560EB);
    final glowB = _dark
        ? const Color(0x3310B981)
        : const Color(0x380EA5E9);
    final glowC = _dark
        ? const Color(0x1F34D399)
        : const Color(0x262563EB);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: t.bgGradient,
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
            child: _halo(glowA),
          ),
          Positioned(
            bottom: -260,
            left: -180,
            width: 720,
            height: 720,
            child: _halo(glowB),
          ),
          Positioned(
            top: 180,
            left: 40,
            width: 460,
            height: 460,
            child: _halo(glowC),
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
      child: _GlassLogo(dark: t.dark),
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
      child: _GlassCard(
        tokens: t,
        radius: 12,
        width: 44,
        height: 44,
        blur: 10,
        onTap: onTap,
        child: Center(child: Icon(icon, size: 22, color: t.iconColor)),
      ),
    );
  }

  /// Theme toggle: glowing emerald/silver crescent moon in dark mode,
  /// sun in light mode; both sit on a frosted glass tile.
  Widget _themeToggleButton() {
    final glow = _dark ? const Color(0xFF34D399) : const Color(0xFF38BDF8);
    return Tooltip(
      message: _dark ? tr('lightTheme') : tr('darkTheme'),
      child: _GlassCard(
        tokens: t,
        radius: 12,
        width: 44,
        height: 44,
        blur: 10,
        onTap: () => _setTheme(!_dark),
        child: Stack(
          alignment: Alignment.center,
          children: [
            IgnorePointer(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                child: Icon(
                  _dark ? Icons.dark_mode_rounded : Icons.wb_sunny_rounded,
                  size: 21,
                  color: glow,
                ),
              ),
            ),
            Icon(
              _dark ? Icons.dark_mode_rounded : Icons.wb_sunny_rounded,
              size: 21,
              color: _dark
                  ? const Color(0xFFD1FAE5)
                  : const Color(0xFF1E3A8A),
            ),
          ],
        ),
      ),
    );
  }

  Widget _searchField() {
    final field = Container(
      height: 56,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: t.fieldGradient,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.fieldBorder),
        boxShadow: [
          BoxShadow(
            color: t.glassShadow,
            blurRadius: _dark ? 20 : 18,
            offset: Offset(0, _dark ? 8 : 6),
          ),
          if (_dark)
            const BoxShadow(
              color: Color.fromRGBO(16, 185, 129, 0.10),
              blurRadius: 26,
              spreadRadius: 1,
            )
          else
            const BoxShadow(
              color: Color.fromRGBO(14, 165, 233, 0.10),
              blurRadius: 22,
              spreadRadius: 1,
            ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          children: [
            TextField(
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
              // Enter = submitted search: cancel the debounce (so the
              // pending live search cannot fire after it) and run once.
              onSubmitted: (_) {
                _searchDebounce?.cancel();
                _doSearch(record: true);
              },
            ),
            // 1px specular highlight along the top glass edge.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 1.2,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [t.specular, t.specular.withValues(alpha: 0)],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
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

  /// v1.0.2 live status pill: a frosted-glass card with the animated
  /// 3D glass orb (concentric progress ring), progress text, active
  /// filename, percentage and a pause/resume button. Shown above the
  /// archive while indexing or OCR conversion is running.
  Widget _liveStatusPill() {
    final indexing = _indexStatus['active'] == true;
    final paused = _indexStatus['paused'] == true;
    final done = (_indexStatus['done'] as num?)?.toInt() ?? 0;
    final total = (_indexStatus['total'] as num?)?.toInt() ?? 0;
    final page = (_indexStatus['page'] as num?)?.toInt() ?? 0;
    final pages = (_indexStatus['pages'] as num?)?.toInt() ?? 0;
    final currentFile = '${_indexStatus['current_file'] ?? ''}';
    final double fraction;
    final String title;
    final String subtitle;
    if (_converting) {
      fraction = (_convertProgress ?? 0).clamp(0.0, 1.0);
      title = _statusText.isNotEmpty ? _statusText : tr('preparing');
      subtitle = _convertingFile;
    } else {
      final percent =
          (_indexStatus['percent'] as num?)?.toDouble() ??
          (total > 0 ? done * 100 / total : 0.0);
      fraction = (percent / 100).clamp(0.0, 1.0);
      if (paused) {
        title = tr('indexingPaused', {'done': fa(done), 'total': fa(total)});
        subtitle = currentFile;
      } else if (pages > 0) {
        title = tr('readingProgress', {
          'page': fa(page),
          'pages': fa(pages),
        });
        subtitle = currentFile;
      } else {
        final percentText = fa(
          percent == percent.roundToDouble()
              ? percent.toInt()
              : percent.toStringAsFixed(1),
        );
        title = tr('indexingPercent', {'percent': percentText});
        subtitle = currentFile;
      }
    }
    return _GlassCard(
      tokens: t,
      radius: 18,
      blur: 14,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          _LiveGlassOrb(
            tokens: t,
            progress: fraction,
            size: 48,
            active: paused ? false : true,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: t.textPrimary,
                  ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: t.textMuted),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          _RollingNumber(
            value: (fraction * 100).round(),
            suffix: '٪',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: t.accent,
            ),
          ),
          if (indexing && !_converting) ...[
            const SizedBox(width: 10),
            _GlassCard(
              tokens: t,
              radius: 12,
              width: 40,
              height: 40,
              onTap: () => unawaited(_togglePause()),
              child: Center(
                child: Tooltip(
                  message: paused ? tr('resume') : tr('pause'),
                  child: Icon(
                    paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    size: 22,
                    color: t.textBody,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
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
      child: _searchMode ? _resultsList() : _archiveArea(),
    );
  }

  Widget _emptyCard(String text) {
    return _GlassCard(
      tokens: t,
      radius: 18,
      blur: 12,
      padding: const EdgeInsets.all(20),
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
        itemBuilder: (ctx, i) => _RiseIn(
          index: i,
          child: _ResultCard(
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

  // ============================================================ archive
  // v1.0.2 organized library: frosted toolbar (type filters, doc-type
  // tag filter, sort menu, grid/list toggle), collapsible grouped glass
  // cards in grid view, crisp glass rows in list view, and offline
  // document-type badges with a manual override menu on every card.
  static const _docTypeCodes = <String>[
    'electricity_bill',
    'utility_bill',
    'invoice',
    'contract',
    'bank_receipt',
  ];

  String _extOf(Object? path) {
    final p = '${path ?? ''}'.toLowerCase();
    final i = p.lastIndexOf('.');
    return i >= 0 ? p.substring(i + 1) : '';
  }

  String _kindOf(Object? path) {
    final e = _extOf(path);
    if (e == 'pdf') return 'pdf';
    if (e == 'xlsx' || e == 'xlsm') return 'excel';
    if (const ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'tif', 'tiff'].contains(e)) {
      return 'image';
    }
    return 'other';
  }

  String _kindLabel(String kind) => switch (kind) {
    'pdf' => tr('groupPdf'),
    'image' => tr('groupImages'),
    'excel' => tr('groupExcel'),
    _ => tr('groupOther'),
  };

  IconData _kindIcon(String kind) => switch (kind) {
    'pdf' => Icons.picture_as_pdf_outlined,
    'image' => Icons.image_outlined,
    'excel' => Icons.table_chart_outlined,
    _ => Icons.insert_drive_file_outlined,
  };

  String _docTypeLabel(String? code) => switch (code) {
    'electricity_bill' => tr('docTypeElectricityBill'),
    'utility_bill' => tr('docTypeUtilityBill'),
    'invoice' => tr('docTypeInvoice'),
    'contract' => tr('docTypeContract'),
    'bank_receipt' => tr('docTypeBankReceipt'),
    _ => tr('docTypeNone'),
  };

  IconData _docTypeIcon(String? code) => switch (code) {
    'electricity_bill' => Icons.bolt_rounded,
    'utility_bill' => Icons.receipt_long_rounded,
    'invoice' => Icons.request_quote_rounded,
    'contract' => Icons.description_rounded,
    'bank_receipt' => Icons.account_balance_rounded,
    _ => Icons.sell_outlined,
  };

  List<Map<String, dynamic>> _visibleArchiveFiles() {
    final rows = _archiveFiles.where((row) {
      if (_archiveFilter != 'all' && _kindOf(row['path']) != _archiveFilter) {
        return false;
      }
      if (_archiveDocFilter != null &&
          '${row['doc_type'] ?? ''}' != _archiveDocFilter) {
        return false;
      }
      return true;
    }).toList();
    int byTitle(Map<String, dynamic> a, Map<String, dynamic> b) => '${a['title'] ?? a['path']}'
        .toLowerCase()
        .compareTo('${b['title'] ?? b['path']}'.toLowerCase());
    switch (_archiveSort) {
      case 'name':
        rows.sort(byTitle);
        break;
      case 'type':
        rows.sort(
          (a, b) => _kindOf(a['path']).compareTo(_kindOf(b['path'])) != 0
              ? _kindOf(a['path']).compareTo(_kindOf(b['path']))
              : byTitle(a, b),
        );
        break;
      case 'size':
        rows.sort(
          (a, b) => ((b['size'] as num?) ?? 0).compareTo(
            (a['size'] as num?) ?? 0,
          ),
        );
        break;
      default: // newest (indexed_at desc, backend order as fallback)
        rows.sort(
          (a, b) => '${b['indexed_at'] ?? ''}'.compareTo(
            '${a['indexed_at'] ?? ''}',
          ),
        );
    }
    return rows;
  }

  String _formatSize(num? bytes) {
    final b = (bytes ?? 0).toDouble();
    if (b <= 0) return '';
    if (b >= 1024 * 1024) {
      final mb = b / (1024 * 1024);
      return '${fa(mb >= 100 ? mb.round() : mb.toStringAsFixed(1))} MB';
    }
    final kb = b / 1024;
    return '${fa(kb.round())} KB';
  }

  String _friendlyDate(Object? indexedAt) {
    final raw = '${indexedAt ?? ''}';
    if (raw.isEmpty) return '';
    final dt = DateTime.tryParse('${raw.replaceFirst(' ', 'T')}Z')?.toLocal();
    if (dt == null) return raw;
    final now = DateTime.now();
    final day = DateTime(dt.year, dt.month, dt.day);
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return tr('editedToday');
    if (diff == 1) return tr('editedYesterday');
    String two(int n) => n.toString().padLeft(2, '0');
    return tr('editedOn', {
      'date': fa('${dt.year}/${two(dt.month)}/${two(dt.day)}'),
    });
  }

  String _metaFor(Map<String, dynamic> row) {
    final status = row['status'];
    if (status == 'done') {
      return tr(isExcelPath(row['path']) ? 'sheets' : 'pages', {
        'n': fa(row['pages'] ?? 0),
      });
    }
    if (status == 'indexing') return tr('indexing');
    if (status == 'error') return tr('failedIndex');
    return tr('indexPending');
  }

  String _badgeFor(Map<String, dynamic> row) {
    if (row['status'] == 'done') {
      if (_kindOf(row['path']) == 'image') {
        final s = _formatSize(row['size'] as num?);
        if (s.isNotEmpty) return s;
      }
      return _metaFor(row);
    }
    return _metaFor(row);
  }

  Future<void> _setDocType(Map<String, dynamic> row, String? code) async {
    final id = row['id'];
    if (id == null) return;
    try {
      final r = await _backend.call('set_doc_type', {
        'file_id': id,
        'doc_type': code ?? '',
      });
      if (!mounted) return;
      final file = r['file'];
      if (file is Map) {
        final updated = file.cast<String, dynamic>();
        setState(() {
          final idx = _archiveFiles.indexWhere((f) => f['id'] == id);
          if (idx >= 0) _archiveFiles[idx] = updated;
          if (_selectedBook?['id'] == id) _selectedBook = updated;
        });
      } else {
        await _refreshArchive();
      }
    } catch (e) {
      if (mounted) _showError('$e');
    }
  }

  Widget _docTypeMenuButton(Map<String, dynamic> row, {bool compact = false}) {
    final current = row['doc_type'] as String?;
    final manual = row['doc_type_manual'] == 1 || row['doc_type_manual'] == true;
    final hasTag = current != null && current.isNotEmpty;
    final label = hasTag ? _docTypeLabel(current) : tr('docTypeMenuTitle');
    return PopupMenuButton<String>(
      tooltip: tr('docTypeMenuTitle'),
      color: t.dialogBg,
      surfaceTintColor: Colors.transparent,
      elevation: 16,
      offset: const Offset(0, 34),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: t.cardBorder),
      ),
      onSelected: (v) => unawaited(
        _setDocType(row, v == '__clear__' ? '' : v),
      ),
      itemBuilder: (ctx) => [
        for (final code in _docTypeCodes)
          PopupMenuItem<String>(
            value: code,
            height: 38,
            child: Row(
              children: [
                Icon(_docTypeIcon(code), size: 18, color: t.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _docTypeLabel(code),
                    style: TextStyle(fontSize: 14, color: t.textPrimary),
                  ),
                ),
                if (current == code)
                  Icon(Icons.check_rounded, size: 17, color: t.accent),
              ],
            ),
          ),
        const PopupMenuDivider(height: 8),
        PopupMenuItem<String>(
          value: 'auto',
          height: 38,
          child: Row(
            children: [
              Icon(Icons.auto_awesome_outlined, size: 18, color: t.textMuted),
              const SizedBox(width: 8),
              Text(
                tr('docTypeAuto'),
                style: TextStyle(fontSize: 14, color: t.textPrimary),
              ),
              if (!manual && row['doc_type_manual'] == 0)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: Icon(Icons.check_rounded, size: 17, color: t.accent),
                ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: '__clear__',
          height: 38,
          child: Row(
            children: [
              Icon(Icons.label_off_outlined, size: 18, color: t.textMuted),
              const SizedBox(width: 8),
              Text(
                tr('docTypeNone'),
                style: TextStyle(fontSize: 14, color: t.textPrimary),
              ),
            ],
          ),
        ),
      ],
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10,
          vertical: compact ? 4 : 5,
        ),
        decoration: BoxDecoration(
          color: hasTag
              ? t.accent.withValues(alpha: t.dark ? 0.16 : 0.10)
              : t.chipBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: hasTag
                ? t.accent.withValues(alpha: 0.55)
                : t.chipBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _docTypeIcon(hasTag ? current : null),
              size: compact ? 13 : 14,
              color: hasTag ? t.accent : t.textMuted,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: compact ? 11 : 12,
                fontWeight: hasTag ? FontWeight.w700 : FontWeight.w500,
                color: hasTag ? t.accent : t.textMuted,
              ),
            ),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: hasTag ? t.accent : t.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _archivePill({
    required Widget child,
    bool active = false,
    VoidCallback? onTap,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 14,
      vertical: 8,
    ),
  }) {
    final shape = BorderRadius.circular(999);
    final content = AnimatedContainer(
      duration: const Duration(milliseconds: 320),
      curve: _appleEase,
      padding: padding,
      decoration: BoxDecoration(
        gradient: active
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: t.accentGradient,
              )
            : null,
        color: active ? null : t.chipBg,
        borderRadius: shape,
        border: Border.all(
          color: active ? t.accentBorder : t.chipBorder,
        ),
        boxShadow: active
            ? [
                BoxShadow(
                  color: t.accentShadow.withValues(alpha: 0.35),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: child,
    );
    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      borderRadius: shape,
      child: InkWell(borderRadius: shape, onTap: onTap, child: content),
    );
  }

  Widget _archiveToolbar() {
    final docCounts = <String, int>{};
    for (final f in _archiveFiles) {
      final d = '${f['doc_type'] ?? ''}';
      if (d.isNotEmpty) docCounts[d] = (docCounts[d] ?? 0) + 1;
    }
    final filters = <String, String>{
      'all': tr('filterAll'),
      'pdf': tr('filterPdf'),
      'image': tr('filterImage'),
      'excel': tr('filterExcel'),
    };
    final sortLabels = <String, String>{
      'newest': tr('sortNewest'),
      'name': tr('sortName'),
      'type': tr('sortType'),
      'size': tr('sortSize'),
    };
    final docLabel = _archiveDocFilter == null
        ? tr('docTypeFilterAll')
        : _docTypeLabel(_archiveDocFilter);
    return _GlassCard(
      tokens: t,
      radius: 18,
      blur: 12,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final entry in filters.entries)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: _archivePill(
                        active: _archiveFilter == entry.key,
                        onTap: () =>
                            setState(() => _archiveFilter = entry.key),
                        child: Text(
                          entry.value,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: _archiveFilter == entry.key
                                ? Colors.white
                                : t.textBody,
                          ),
                        ),
                      ),
                    ),
                  if (docCounts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: PopupMenuButton<String>(
                        tooltip: tr('docTypeMenuTitle'),
                        color: t.dialogBg,
                        surfaceTintColor: Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(color: t.cardBorder),
                        ),
                        onSelected: (v) => setState(
                          () => _archiveDocFilter = v.isEmpty ? null : v,
                        ),
                        itemBuilder: (ctx) => [
                          PopupMenuItem<String>(
                            value: '',
                            height: 38,
                            child: Text(
                              tr('docTypeFilterAll'),
                              style: TextStyle(
                                fontSize: 14,
                                color: t.textPrimary,
                              ),
                            ),
                          ),
                          for (final entry in docCounts.entries)
                            PopupMenuItem<String>(
                              value: entry.key,
                              height: 38,
                              child: Row(
                                children: [
                                  Icon(
                                    _docTypeIcon(entry.key),
                                    size: 18,
                                    color: t.accent,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _docTypeLabel(entry.key),
                                      style: TextStyle(
                                        fontSize: 14,
                                        color: t.textPrimary,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    fa(entry.value),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: t.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        child: _archivePill(
                          active: _archiveDocFilter != null,
                          // v1.0.3: clean horizontal padding and spacing
                          // so the label never sits tight against the
                          // arrow/icon (RTL polish).
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.sell_outlined,
                                size: 14,
                                color: _archiveDocFilter != null
                                    ? Colors.white
                                    : t.textMuted,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                docLabel,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: _archiveDocFilter != null
                                      ? Colors.white
                                      : t.textBody,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.arrow_drop_down_rounded,
                                size: 17,
                                color: _archiveDocFilter != null
                                    ? Colors.white
                                    : t.textMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<String>(
            tooltip: tr('sortNewest'),
            color: t.dialogBg,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: t.cardBorder),
            ),
            onSelected: (v) => setState(() => _archiveSort = v),
            itemBuilder: (ctx) => [
              for (final entry in sortLabels.entries)
                PopupMenuItem<String>(
                  value: entry.key,
                  height: 38,
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          entry.value,
                          style: TextStyle(fontSize: 14, color: t.textPrimary),
                        ),
                      ),
                      if (_archiveSort == entry.key)
                        Icon(Icons.check_rounded, size: 17, color: t.accent),
                    ],
                  ),
                ),
            ],
            child: _archivePill(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.swap_vert_rounded, size: 17, color: t.accent),
                  const SizedBox(width: 5),
                  Text(
                    sortLabels[_archiveSort] ?? tr('sortNewest'),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: t.textBody,
                    ),
                  ),
                  Icon(Icons.arrow_drop_down_rounded, size: 18, color: t.textMuted),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: t.chipBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: t.chipBorder),
            ),
            child: Stack(
              children: [
                AnimatedPositionedDirectional(
                  duration: const Duration(milliseconds: 380),
                  curve: _springEase,
                  start: _archiveGrid ? 0 : 35,
                  top: 0,
                  child: Container(
                    width: 32,
                    height: 30,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: t.accentGradient,
                      ),
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _viewToggleItem(
                      icon: Icons.grid_view_rounded,
                      active: _archiveGrid,
                      tooltip: tr('viewGrid'),
                      onTap: () => setState(() => _archiveGrid = true),
                    ),
                    const SizedBox(width: 3),
                    _viewToggleItem(
                      icon: Icons.view_list_rounded,
                      active: !_archiveGrid,
                      tooltip: tr('viewList'),
                      onTap: () => setState(() => _archiveGrid = false),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _viewToggleItem({
    required IconData icon,
    required bool active,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final shape = BorderRadius.circular(9);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        borderRadius: shape,
        child: InkWell(
          borderRadius: shape,
          onTap: onTap,
          child: Container(
            width: 32,
            height: 30,
            decoration: BoxDecoration(borderRadius: shape),
            child: AnimatedScale(
              scale: active ? 1.12 : 1.0,
              duration: const Duration(milliseconds: 320),
              curve: _springEase,
              child: Icon(
                icon,
                size: 18,
                color: active ? Colors.white : t.textMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _archiveArea() {
    if (_archiveFiles.isEmpty) {
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: _emptyCard(tr('archiveEmpty')),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _archiveToolbar(),
        const SizedBox(height: 8),
        Expanded(
          child: _archiveGrid ? _archiveGridBody() : _archiveListBody(),
        ),
      ],
    );
  }

  Widget _groupHeader(String kind, int count) {
    final collapsed = _collapsedGroups.contains(kind);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() {
        if (collapsed) {
          _collapsedGroups.remove(kind);
        } else {
          _collapsedGroups.add(kind);
        }
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          children: [
            AnimatedRotation(
              turns: collapsed ? -0.25 : 0,
              duration: const Duration(milliseconds: 150),
              child: Icon(
                Icons.expand_more_rounded,
                size: 22,
                color: t.textBody,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                _kindLabel(kind),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: t.textPrimary,
                ),
              ),
            ),
            Text(
              ' (',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: t.textPrimary,
              ),
            ),
            _RollingNumber(
              value: count,
              suffix: ')',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: t.textPrimary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Container(
                height: 1,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      t.accent.withValues(alpha: 0.30),
                      t.accent.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _archiveGridBody() {
    final rows = _visibleArchiveFiles();
    if (rows.isEmpty) {
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: _emptyCard(tr('nothingFound')),
      );
    }
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      groups.putIfAbsent(_kindOf(r['path']), () => []).add(r);
    }
    final children = <Widget>[];
    for (final kind in const ['pdf', 'image', 'excel', 'other']) {
      final list = groups[kind];
      if (list == null || list.isEmpty) continue;
      final collapsed = _collapsedGroups.contains(kind);
      children.add(_groupHeader(kind, list.length));
      if (!collapsed) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 360,
                mainAxisExtent: 202,
                crossAxisSpacing: 14,
                mainAxisSpacing: 14,
              ),
              itemCount: list.length,
              itemBuilder: (ctx, i) =>
                  _RiseIn(index: i, child: _archiveGridCard(list[i])),
            ),
          ),
        );
      }
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 8),
      children: children,
    );
  }

  Widget _archivePreviewTile(Map<String, dynamic> row, {double height = 86}) {
    final kind = _kindOf(row['path']);
    return Container(
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: t.dark
              ? const [
                  Color.fromRGBO(24, 70, 56, 0.55),
                  Color.fromRGBO(8, 28, 22, 0.65),
                ]
              : const [
                  Color.fromRGBO(232, 243, 255, 0.90),
                  Color.fromRGBO(203, 227, 252, 0.70),
                ],
        ),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.specular.withValues(alpha: t.dark ? 0.14 : 0.7)),
      ),
      child: Center(
        child: Stack(
          alignment: Alignment.center,
          children: [
            Icon(
              _kindIcon(kind),
              size: height * 0.46,
              color: t.accent.withValues(alpha: 0.92),
            ),
            Positioned(
              bottom: 6,
              child: Container(
                width: height * 0.36,
                height: 3,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      t.accent.withValues(alpha: 0),
                      t.accent,
                      t.accent.withValues(alpha: 0),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _archiveGridCard(Map<String, dynamic> row) {
    final selected = _selectedBook?['id'] == row['id'];
    final kind = _kindOf(row['path']);
    final title = '${row['title'] ?? row['path']}'.split(RegExp(r'[\\/]')).last;
    final date = _friendlyDate(row['indexed_at']);
    return _GlassCard(
      tokens: t,
      radius: 16,
      selected: selected,
      onTap: () => _selectBook(row),
      onDoubleTap: () {
        _selectBook(row);
        unawaited(
          _backend.call('open_pdf_at_page', {'path': row['path'], 'page': 1}),
        );
      },
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _archivePreviewTile(row),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(_kindIcon(kind), size: 16, color: t.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textDirection: TextDirection.rtl,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: t.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _archivePill(
                child: Text(
                  _badgeFor(row),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: t.textBody,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(child: _docTypeMenuButton(row, compact: true)),
            ],
          ),
          const Spacer(),
          if (date.isNotEmpty)
            Text(
              date,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: t.textMuted),
            ),
        ],
      ),
    );
  }

  Widget _archiveListBody() {
    final rows = _visibleArchiveFiles();
    if (rows.isEmpty) {
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: _emptyCard(tr('nothingFound')),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 4),
      itemCount: rows.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final row = rows[i];
        final selected = _selectedBook?['id'] == row['id'];
        final kind = _kindOf(row['path']);
        final title = '${row['title'] ?? row['path']}';
        final date = _friendlyDate(row['indexed_at']);
        return _RiseIn(
          index: i,
          child: _GlassCard(
          tokens: t,
          radius: 16,
          selected: selected,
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
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: t.dark
                        ? const [
                            Color.fromRGBO(24, 70, 56, 0.60),
                            Color.fromRGBO(8, 28, 22, 0.70),
                          ]
                        : const [
                            Color.fromRGBO(232, 243, 255, 0.95),
                            Color.fromRGBO(203, 227, 252, 0.80),
                          ],
                  ),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: t.specular.withValues(alpha: t.dark ? 0.16 : 0.75),
                  ),
                ),
                child: Icon(_kindIcon(kind), size: 24, color: t.accent),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: t.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        _metaFor(row),
                        if (date.isNotEmpty) date,
                      ].join(' — '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: t.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              _archivePill(
                child: Text(
                  _badgeFor(row),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: t.textBody,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _docTypeMenuButton(row),
            ],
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
    return _GlassCard(
      tokens: t,
      radius: 16,
      blur: 12,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${book['title'] ?? book['path']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
                label: _copyFlash ? tr('textCopied') : tr('copyText'),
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
    if (!mounted) return;
    setState(() {
      _statusText = tr('textCopied');
      _copyFlash = true;
    });
    Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copyFlash = false);
    });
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
