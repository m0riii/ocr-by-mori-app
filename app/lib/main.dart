/// OCR by Mori v0.6 — Flutter UI (Windows), Python backend sidecar.
///
/// Search-first single column, exactly the approved sample look:
/// header (Archivo Black «OCR» + blue «by Mori», theme/settings icons),
/// big search field, history chips with «پاک کردن همه» always visible,
/// toolbar (gradient folder chips, تبدیل فایل, + پوشه), indexing row
/// only while indexing, full-width results/archive list with NO side
/// scrollbar (mouse wheel only), hover-expand result cards (3 -> 5
/// lines after a 300ms rest), single-click select, double-click opens
/// the PDF at the page. All v0.5 features; v0.5 UI bugs fixed by
/// design (glassy header, history only on submit, folder-icon gradient
/// chips, clear-all pinned).
import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'backend_client.dart';

void main(List<String> args) {
  runApp(OcrApp(startDark: args.contains('--dark')));
}

/// Persian digits in fa mode, Latin digits in en mode.
String fa(Object? value) => L10n.en
    ? '$value'
    : '$value'.replaceAllMapped(
        RegExp(r'[0-9]'),
        (m) => '۰۱۲۳۴۵۶۷۸۹'[int.parse(m.group(0)!)],
      );

/// Lightweight in-file localisation: fa (default, RTL) / en (LTR).
/// [lang] is set from persisted settings at boot and by the Settings
/// language selector; the whole app rebuilds on switch, no restart.
class L10n {
  static String lang = 'fa';
  static bool get en => lang == 'en';
  static TextDirection get dir => en ? TextDirection.ltr : TextDirection.rtl;

  static String t(String key, [Map<String, Object?> args = const {}]) {
    var out = (en ? _en : _fa)[key] ?? _fa[key] ?? key;
    args.forEach((k, v) => out = out.replaceAll('{$k}', '$v'));
    return out;
  }

  static const _fa = <String, String>{
    'convertingPage': 'در حال تبدیل… صفحهٔ {done} از {total}',
    'backendClosed': 'موتور برنامه بسته شد.',
    'pickSourceFolder': 'پوشهٔ منبع را انتخاب کنید',
    'pickFile': 'انتخاب فایل',
    'preparing': 'در حال آماده‌سازی…',
    'convertDone': 'تبدیل کامل شد ✓',
    'errorPrefix': 'خطا: {e}',
    'convertError': 'خطا در تبدیل\n{e}',
    'no': 'نه',
    'yes': 'بله',
    'error': 'خطا',
    'ok': 'باشه',
    'engineStartFailed': 'موتور برنامه شروع نشد.\n{e}',
    'lightTheme': 'تم روشن',
    'darkTheme': 'تم تیره',
    'settings': 'تنظیمات',
    'searchHint': 'جستجو در همهٔ فایل‌ها…',
    'history': 'تاریخچه',
    'clearAll': 'پاک کردن همه',
    'noFolder': 'پوشه‌ای اضافه نشده',
    'convertFile': 'تبدیل فایل',
    'addFolder': '+ پوشه',
    'resume': 'ادامه',
    'pause': 'توقف',
    'indexingPaused': 'متوقف شد — {done} از {total} فایل نمایه شد',
    'indexingProgress': 'در حال نمایه‌سازی… {done} از {total} فایل',
    'nothingFound': 'چیزی پیدا نشد.',
    'openingFile': 'در حال باز کردن فایل…',
    'openFailed': 'فایل باز نشد: {e}',
    'archiveEmpty':
        'هنوز فایلی نمایه نشده است.\nپوشهٔ منبع را اضافه کنید، یا یک فایل PDF را روی پنجره رها کنید.',
    'pages': '{n} صفحه',
    'indexing': 'در حال نمایه‌سازی…',
    'indexError': 'خطا در نمایه‌سازی',
    'indexPending': 'در انتظار نمایه‌سازی',
    'close': 'بستن',
    'downloadEpub': 'دانلود EPUB',
    'searchablePdf': 'PDF قابل‌جستجو',
    'showText': 'نمایش متن',
    'copyText': 'کپی متن',
    'openFolder': 'باز کردن پوشه',
    'deleteFromArchive': 'حذف از آرشیو',
    'textCopied': 'متن کپی شد ✓',
    'delete': 'حذف',
    'deleteConfirm': '«{title}» از آرشیو حذف شود؟',
    'noTextYet': 'هنوز متنی برای این فایل استخراج نشده است.',
    'text': 'متن',
    'page': 'صفحهٔ {n}',
    'openFile': 'باز کردن فایل',
    'downloadingEnginePct': 'در حال دانلود موتور… {n}٪',
    'downloadingUpdatePct': 'در حال دانلود به‌روزرسانی… {n}٪',
    'tokenSaved': 'توکن ذخیره شد ✓',
    'checking': 'در حال بررسی…',
    'update': 'به‌روزرسانی',
    'appUpdateOffer': 'نسخهٔ {v} برنامه منتشر شده است.\nدانلود و نصب شود؟',
    'appUpdateOpenPage':
        'نسخهٔ {v} برنامه منتشر شده است.\nصفحهٔ انتشار باز شود؟',
    'updateDownloadFailed': 'دانلود به‌روزرسانی ناموفق بود: {e}',
    'downloadingEngine': 'در حال دانلود موتور…',
    'engineUpdateError': 'خطا در آپدیت موتور: {e}',
    'appVersionSection': 'نسخهٔ برنامه',
    'appVersionLine': 'نسخهٔ برنامه: {v}',
    'checkAppUpdate': 'بررسی به‌روزرسانی برنامه',
    'engineSection': 'موتور کتاب (Ketab OCR)',
    'engineVersionLine': 'موتور Ketab OCR نسخهٔ: {v}',
    'readerModelLine': 'مدل خواننده: {v}',
    'checkEngineUpdate': 'بررسی آپدیت موتور',
    'updateEngine': 'آپدیت موتور',
    'supportSection': 'پشتیبانی و ساپورت',
    'sendEmail': 'ارسال ایمیل',
    'copy': 'کپی',
    'appearanceSection': 'ظاهر',
    'light': 'روشن',
    'dark': 'تیره',
    'autoUpdate': 'به‌روزرسانی خودکار (روزانه ساعت ۰۹:۰۰، بی‌صدا)',
    'tokenSection': 'توکن GitHub (برای به‌روزرسانی)',
    'tokenHint': 'ghp_… یا github_pat_… (فقط خواندن)',
    'saveToken': 'ذخیرهٔ توکن',
    'tokenHelp':
        'مخزن خصوصی است؛ بدون توکن، بررسی نسخهٔ برنامه ممکن نیست.\n'
        'توکن را از github.com ← Settings ← Developer settings ←\n'
        'Personal access tokens بسازید (فقط خواندن، همین مخزن).',
    'repoLine': 'مخزن: github.com/{repo}',
    'languageSection': 'زبان / Language',
  };

  static const _en = <String, String>{
    'convertingPage': 'Converting… page {done} of {total}',
    'backendClosed': 'The app engine has closed.',
    'pickSourceFolder': 'Choose the source folder',
    'pickFile': 'Choose a file',
    'preparing': 'Preparing…',
    'convertDone': 'Conversion complete ✓',
    'errorPrefix': 'Error: {e}',
    'convertError': 'Conversion error\n{e}',
    'no': 'No',
    'yes': 'Yes',
    'error': 'Error',
    'ok': 'OK',
    'engineStartFailed': 'The app engine failed to start.\n{e}',
    'lightTheme': 'Light theme',
    'darkTheme': 'Dark theme',
    'settings': 'Settings',
    'searchHint': 'Search all files…',
    'history': 'History',
    'clearAll': 'Clear all',
    'noFolder': 'No folder added',
    'convertFile': 'Convert file',
    'addFolder': '+ Folder',
    'resume': 'Resume',
    'pause': 'Pause',
    'indexingPaused': 'Paused — {done} of {total} files indexed',
    'indexingProgress': 'Indexing… {done} of {total} files',
    'nothingFound': 'Nothing found.',
    'openingFile': 'Opening file…',
    'openFailed': 'Could not open the file: {e}',
    'archiveEmpty':
        'No files indexed yet.\nAdd a source folder, or drop a PDF file onto the window.',
    'pages': '{n} pages',
    'indexing': 'Indexing…',
    'indexError': 'Indexing error',
    'indexPending': 'Waiting to be indexed',
    'close': 'Close',
    'downloadEpub': 'Download EPUB',
    'searchablePdf': 'Searchable PDF',
    'showText': 'Show text',
    'copyText': 'Copy text',
    'openFolder': 'Open folder',
    'deleteFromArchive': 'Delete from archive',
    'textCopied': 'Text copied ✓',
    'delete': 'Delete',
    'deleteConfirm': 'Delete “{title}” from the archive?',
    'noTextYet': 'No text has been extracted for this file yet.',
    'text': 'Text',
    'page': 'Page {n}',
    'openFile': 'Open file',
    'downloadingEnginePct': 'Downloading engine… {n}%',
    'downloadingUpdatePct': 'Downloading update… {n}%',
    'tokenSaved': 'Token saved ✓',
    'checking': 'Checking…',
    'update': 'Update',
    'appUpdateOffer':
        'Version {v} of the app has been released.\nDownload and install it?',
    'appUpdateOpenPage':
        'Version {v} of the app has been released.\nOpen the release page?',
    'updateDownloadFailed': 'Downloading the update failed: {e}',
    'downloadingEngine': 'Downloading engine…',
    'engineUpdateError': 'Engine update error: {e}',
    'appVersionSection': 'App version',
    'appVersionLine': 'App version: {v}',
    'checkAppUpdate': 'Check for app updates',
    'engineSection': 'Ketab engine (Ketab OCR)',
    'engineVersionLine': 'Ketab OCR engine version: {v}',
    'readerModelLine': 'Reader model: {v}',
    'checkEngineUpdate': 'Check for engine updates',
    'updateEngine': 'Update engine',
    'supportSection': 'Support',
    'sendEmail': 'Send email',
    'copy': 'Copy',
    'appearanceSection': 'Appearance',
    'light': 'Light',
    'dark': 'Dark',
    'autoUpdate': 'Automatic updates (daily at 09:00, silent)',
    'tokenSection': 'GitHub token (for updates)',
    'tokenHint': 'ghp_… or github_pat_… (read-only)',
    'saveToken': 'Save token',
    'tokenHelp':
        'The repository is private; without a token, checking the app version is not possible.\n'
        'Create the token at github.com → Settings → Developer settings →\n'
        'Personal access tokens (read-only, this repository only).',
    'repoLine': 'Repository: github.com/{repo}',
    'languageSection': 'زبان / Language',
  };
}

/// Short alias used across the UI.
String tr(String key, [Map<String, Object?> args = const {}]) =>
    L10n.t(key, args);

/// Backend convert-status lines are fixed Persian strings; translate
/// the known ones for en mode (anything else passes through as-is).
String backendText(String text) {
  if (!L10n.en) return text;
  const known = <String, String>{
    'در حال آماده‌سازی موتور…': 'Preparing the engine…',
    'در حال دانلود مدل‌ها (فقط بار اول)…':
        'Downloading models (first time only)…',
    'متن آمادهٔ فایل خوانده شد': 'Read the file’s embedded text',
    'در حال خواندن صفحات…': 'Reading pages…',
  };
  return known[text] ?? text;
}

const _hitStart = '\u0001';
const _hitEnd = '\u0002';

/// Theme tokens from the approved sample / v0.5 mockups.
class Tokens {
  final bool dark;
  const Tokens(this.dark);
  List<Color> get bgGradient => dark
      ? const [Color(0xFF0B1220), Color(0xFF1E293B), Color(0xFF1E1B4B)]
      : const [Color(0xFFDBEAFE), Color(0xFFE0E7FF), Color(0xFFEDE9FE)];
  Color get textPrimary => dark ? Colors.white : const Color(0xFF0F172A);
  Color get textBody =>
      dark ? const Color(0xFFCBD5E1) : const Color(0xFF374151);
  Color get textMuted =>
      dark ? const Color(0xFF94A3B8) : const Color(0xFF6B7280);
  Color get accent => dark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);
  Color get fieldBg =>
      dark ? const Color.fromRGBO(255, 255, 255, 0.08) : Colors.white;
  Color get fieldBorder => dark
      ? const Color.fromRGBO(255, 255, 255, 0.16)
      : const Color(0xFFBFDBFE);
  Color get chipBg =>
      dark ? const Color.fromRGBO(255, 255, 255, 0.08) : Colors.white;
  Color get chipBorder => dark
      ? const Color.fromRGBO(255, 255, 255, 0.14)
      : const Color(0xFFE5E7EB);
  Color get cardBg =>
      dark ? const Color.fromRGBO(255, 255, 255, 0.07) : Colors.white;
  Color get cardBorder => dark
      ? const Color.fromRGBO(255, 255, 255, 0.14)
      : const Color(0xFFBFDBFE);
  Color get selectedBg =>
      dark ? const Color(0xFF1E2A45) : const Color(0xFFDBEAFE);
  Color get highlightBg =>
      dark ? const Color.fromRGBO(251, 191, 36, 0.35) : const Color(0xFFFDE68A);
  Color get iconBtnBg =>
      dark ? const Color.fromRGBO(255, 255, 255, 0.08) : Colors.white;
  Color get iconColor => dark ? Colors.white : const Color(0xFF374151);
  static const blueGradient = [Color(0xFF2563EB), Color(0xFF3B82F6)];
}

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
  bool _dark = false;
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
  double? _convertProgress;
  bool _converting = false;
  Timer? _searchDebounce;
  Timer? _dailyTimer;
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
    _dailyTimer?.cancel();
    _eventSub?.cancel();
    _searchController.dispose();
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
      setState(() => _ready = true);
      final note = _ping['engine_note'];
      if (note is String && note.isNotEmpty) {
        setState(() => _statusText = note);
      }
      // Silent auto-update: once at startup (backend rate-limits to
      // once a day), then daily at 09:00 local.
      unawaited(
        _backend
            .call('auto_update_tick')
            .catchError((_) => <String, dynamic>{}),
      );
      _scheduleDailyTick();
    } catch (e) {
      if (mounted) setState(() => _fatalError = '$e');
    }
  }

  void _scheduleDailyTick() {
    _dailyTimer?.cancel();
    final now = DateTime.now();
    var target = DateTime(now.year, now.month, now.day, 9);
    if (!target.isAfter(now)) target = target.add(const Duration(days: 1));
    _dailyTimer = Timer(target.difference(now), () {
      unawaited(
        _backend
            .call('auto_update_tick')
            .catchError((_) => <String, dynamic>{}),
      );
      _scheduleDailyTick();
    });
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
      case 'auto_update_ready':
        // Silent update installed; the updater script relaunches us.
        exit(0);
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
    // No confirm dialog (looked dead on Windows); remove immediately.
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
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2563EB),
          brightness: _dark ? Brightness.dark : Brightness.light,
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: _dark ? const Color(0xFF1E293B) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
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

  Widget _gradient(Widget child) => Container(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topRight,
        end: Alignment.bottomLeft,
        colors: t.bgGradient,
      ),
    ),
    child: child,
  );

  Widget _logo() {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Image.asset(
        t.dark ? 'assets/logo.png' : 'assets/logo_dark.png',
        height: 42,
        fit: BoxFit.contain,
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
          _iconButton(
            _dark ? Icons.wb_sunny_outlined : Icons.dark_mode_outlined,
            tooltip: _dark ? tr('lightTheme') : tr('darkTheme'),
            onTap: () => _setTheme(!_dark),
          ),
          const SizedBox(width: 8),
          _iconButton(
            Icons.settings_outlined,
            tooltip: tr('settings'),
            onTap: _openSettings,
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
        color: t.iconBtnBg,
        borderRadius: BorderRadius.circular(12),
        elevation: 1,
        shadowColor: Colors.black.withValues(alpha: 0.08),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icon, size: 22, color: t.iconColor),
          ),
        ),
      ),
    );
  }

  Widget _searchField() {
    return Container(
      height: 56,
      decoration: BoxDecoration(
        color: t.fieldBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.fieldBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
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
          suffixIcon: Icon(Icons.search, color: t.textMuted, size: 24),
        ),
        onChanged: _onSearchChanged,
        // Enter = submitted search: only this is saved to history.
        onSubmitted: (_) => _doSearch(record: true),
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

  /// Gradient folder chip with folder icon + name + × (v0.5 bug fix:
  /// flat blue with no icon looked wrong; this matches the sample).
  Widget _folderChip(String folder) {
    final name =
        folder.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).lastOrNull ??
        folder;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: Tokens.blueGradient,
        ),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF2563EB).withValues(alpha: 0.35),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.folder_outlined, size: 19, color: Colors.white),
          const SizedBox(width: 8),
          Tooltip(
            message: folder,
            child: Text(
              name,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 4),
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => _removeFolder(folder),
            child: const Padding(
              padding: EdgeInsets.all(4),
              child: Icon(Icons.close, size: 18, color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  Widget _blueButton({required String label, VoidCallback? onTap}) {
    return _BlueButton(label: label, onTap: onTap);
  }

  Widget _indexingRow() {
    final done = (_indexStatus['done'] as num?)?.toInt() ?? 0;
    final total = (_indexStatus['total'] as num?)?.toInt() ?? 0;
    final paused = _indexStatus['paused'] == true;
    return Row(
      children: [
        _blueButton(
          label: paused ? tr('resume') : tr('pause'),
          onTap: () => unawaited(_togglePause()),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                paused
                    ? tr('indexingPaused', {
                        'done': fa(done),
                        'total': fa(total),
                      })
                    : tr('indexingProgress', {
                        'done': fa(done),
                        'total': fa(total),
                      }),
                style: TextStyle(fontSize: 14, color: t.textBody),
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: total > 0 ? done / total : null,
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
    // No side scrollbar (v0.5): mouse wheel / drag only.
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: _searchMode ? _resultsList() : _archiveList(),
    );
  }

  Widget _emptyCard(String text) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: t.cardBg,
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
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 4),
      itemCount: _results.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (ctx, i) => _ResultCard(
        tokens: t,
        result: _results[i],
        selected: _selectedResultIndex == i,
        onSelect: () => setState(() => _selectedResultIndex = i),
        onOpen: () => unawaited(_openResultPdf(i)),
        onText: () => _openViewer(
          fileId: (_results[i]['file_id'] as num).toInt(),
          page: (_results[i]['page'] as num).toInt(),
          query: _query,
        ),
      ),
    );
  }

  Future<void> _openResultPdf(int i) async {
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
          'done' => tr('pages', {'n': fa(row['pages'] ?? 0)}),
          'indexing' => tr('indexing'),
          'error' => tr('indexError'),
          _ => tr('indexPending'),
        };
        final selected = _selectedBook?['id'] == row['id'];
        return Material(
          color: selected ? t.selectedBg : t.cardBg,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(() => _selectedBook = row),
            onDoubleTap: () => unawaited(
              _backend.call('open_pdf_at_page', {
                'path': row['path'],
                'page': 1,
              }),
            ),
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: selected ? t.accent : t.cardBorder,
                  width: selected ? 1.5 : 1,
                ),
              ),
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
                  Text(sub, style: TextStyle(fontSize: 13, color: t.textMuted)),
                ],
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
      'done' => tr('pages', {'n': fa(book['pages'] ?? 0)}),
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
        color: t.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.cardBorder),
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
                onPressed: () => setState(() => _selectedBook = null),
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
    setState(() => _selectedBook = null);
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
        title: '${file['title'] ?? file['path']}',
        pages: pages,
        initialPage: page,
        query: query,
        onOpenFile: () => unawaited(
          _backend.call('open_pdf_at_page', {
            'path': file['path'],
            'page': page,
          }),
        ),
      ),
    );
  }

  // -------------------------------------------------------------- settings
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
class _ResultCard extends StatefulWidget {
  final Tokens tokens;
  final Map<String, dynamic> result;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onOpen;
  final VoidCallback onText;
  const _ResultCard({
    required this.tokens,
    required this.result,
    required this.selected,
    required this.onSelect,
    required this.onOpen,
    required this.onText,
  });
  @override
  State<_ResultCard> createState() => _ResultCardState();
}

class _ResultCardState extends State<_ResultCard> {
  bool _expanded = false;
  Timer? _expandTimer;

  @override
  void dispose() {
    _expandTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final r = widget.result;
    return MouseRegion(
      onEnter: (_) {
        _expandTimer?.cancel();
        _expandTimer = Timer(const Duration(milliseconds: 300), () {
          if (mounted) setState(() => _expanded = true);
        });
      },
      onExit: (_) {
        _expandTimer?.cancel();
        if (mounted) setState(() => _expanded = false);
      },
      child: Material(
        color: widget.selected ? t.selectedBg : t.cardBg,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: widget.onSelect,
          onDoubleTap: widget.onOpen,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: (widget.selected || _expanded) ? t.accent : t.cardBorder,
                width: (widget.selected || _expanded) ? 1.5 : 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.05),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${r['title'] ?? r['path']}',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: t.textPrimary,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: widget.onText,
                      child: Text(tr('text')),
                    ),
                  ],
                ),
                Text(
                  tr('page', {'n': fa(r['page'])}),
                  style: TextStyle(fontSize: 13, color: t.textMuted),
                ),
                const SizedBox(height: 8),
                AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  alignment: Alignment.topCenter,
                  child: _highlightedSnippet(
                    t,
                    '${r['snippet'] ?? ''}',
                    _expanded ? 5 : 3,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Snippet with \x01..\x02 FTS hit markers rendered as amber highlight.
Widget _highlightedSnippet(Tokens t, String text, int maxLines) {
  final spans = <TextSpan>[];
  final re = RegExp('$_hitStart(.*?)$_hitEnd', dotAll: true);
  var last = 0;
  for (final m in re.allMatches(text)) {
    if (m.start > last)
      spans.add(TextSpan(text: text.substring(last, m.start)));
    spans.add(
      TextSpan(
        text: m.group(1),
        style: TextStyle(backgroundColor: t.highlightBg),
      ),
    );
    last = m.end;
  }
  if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
  return RichText(
    textAlign: L10n.en ? TextAlign.left : TextAlign.right,
    textDirection: L10n.dir,
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    text: TextSpan(
      style: TextStyle(
        fontFamily: 'Vazirmatn',
        fontSize: 15,
        height: 1.9,
        color: t.textBody,
      ),
      children: spans,
    ),
  );
}

/// In-app text viewer: reflowed page text with dividers, query
/// highlighting (typed / yeh-kaf-normalised / ZWNJ-stripped forms),
/// opens scrolled to the requested page.
class _TextViewerDialog extends StatefulWidget {
  final Tokens tokens;
  final String title;
  final List<Map<String, dynamic>> pages;
  final int initialPage;
  final String query;
  final VoidCallback onOpenFile;
  const _TextViewerDialog({
    required this.tokens,
    required this.title,
    required this.pages,
    required this.initialPage,
    required this.query,
    required this.onOpenFile,
  });
  @override
  State<_TextViewerDialog> createState() => _TextViewerDialogState();
}

class _TextViewerDialogState extends State<_TextViewerDialog> {
  final _pageKeys = <int, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final key = _pageKeys[widget.initialPage];
      final ctx = key?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.05,
          duration: const Duration(milliseconds: 300),
        );
      }
    });
  }

  List<String> get _terms {
    final out = <String>{};
    for (final w in widget.query.split(RegExp(r'\s+'))) {
      if (w.trim().isEmpty) continue;
      final norm = w.replaceAll('ي', 'ی').replaceAll('ك', 'ک');
      out.addAll([
        w,
        norm,
        w.replaceAll('\u200c', ''),
        norm.replaceAll('\u200c', ''),
      ]);
    }
    return out.where((s) => s.isNotEmpty).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
  }

  TextSpan _highlight(String text) {
    final t = widget.tokens;
    final style = TextStyle(
      fontFamily: 'Vazirmatn',
      fontSize: 15,
      height: 2.0,
      color: t.textBody,
    );
    final terms = _terms;
    if (terms.isEmpty) return TextSpan(text: text, style: style);
    final re = RegExp(terms.map(RegExp.escape).join('|'));
    final spans = <TextSpan>[];
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last)
        spans.add(TextSpan(text: text.substring(last, m.start)));
      spans.add(
        TextSpan(
          text: m.group(0),
          style: TextStyle(backgroundColor: t.highlightBg),
        ),
      );
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    return TextSpan(style: style, children: spans);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    return Directionality(
      textDirection: L10n.dir,
      child: AlertDialog(
        title: Text(
          widget.title,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: t.textPrimary,
          ),
        ),
        content: SizedBox(
          width: 680,
          height: 520,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: ListView.builder(
              itemCount: widget.pages.length,
              itemBuilder: (ctx, i) {
                final p = widget.pages[i];
                final page = (p['page'] as num).toInt();
                final key = _pageKeys.putIfAbsent(page, () => GlobalKey());
                return Column(
                  key: key,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 10),
                    Divider(color: t.cardBorder, thickness: 1),
                    Text(
                      tr('page', {'n': fa(page)}),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: t.accent,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SelectableText.rich(
                      _highlight('${p['text']}'),
                      textAlign: L10n.en ? TextAlign.left : TextAlign.right,
                      textDirection: L10n.dir,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: widget.onOpenFile, child: Text(tr('openFile'))),
          TextButton(
            onPressed: () async {
              final text = widget.pages.map((p) => '${p['text']}').join('\n\n');
              await Clipboard.setData(ClipboardData(text: text));
            },
            child: Text(tr('copyText')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('close')),
          ),
        ],
      ),
    );
  }
}

/// Settings: two separate update sections — app version (GitHub
/// releases) and Ketab OCR engine core («موتور کتاب») — plus support,
/// appearance, auto-update and the read-only GitHub token field.
class _SettingsDialog extends StatefulWidget {
  final Tokens tokens;
  final BackendClient backend;
  final Map<String, dynamic> ping;
  final Map<String, dynamic> settings;
  final bool dark;
  final Future<void> Function(bool dark) onTheme;
  final Future<void> Function(String lang) onLanguage;
  final void Function(Map<String, dynamic>) onSettingsChanged;
  final Future<bool> Function(String, String) confirm;
  final void Function(String) showError;
  const _SettingsDialog({
    required this.tokens,
    required this.backend,
    required this.ping,
    required this.settings,
    required this.dark,
    required this.onTheme,
    required this.onLanguage,
    required this.onSettingsChanged,
    required this.confirm,
    required this.showError,
  });
  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late bool _dark;
  late String _lang;
  late bool _autoUpdate;
  late final TextEditingController _tokenController;
  String _appUpdateText = '';
  String _engineUpdateText = '';
  Map<String, dynamic> _engineInfo = {};
  bool _checkingApp = false;
  bool _checkingEngine = false;
  bool _updatingEngine = false;
  double? _engineProgress;
  StreamSubscription<BackendEvent>? _sub;

  Tokens get t => widget.tokens;

  @override
  void initState() {
    super.initState();
    _dark = widget.dark;
    _lang = L10n.lang;
    _autoUpdate = widget.settings['auto_update'] != false;
    _tokenController = TextEditingController(
      text: '${widget.settings['github_token'] ?? ''}',
    );
    _sub = widget.backend.events.listen((e) {
      if (!mounted) return;
      if (e.name == 'engine_update_progress') {
        final done = (e.data['done'] as num?)?.toInt() ?? 0;
        final total = (e.data['total'] as num?)?.toInt() ?? 0;
        setState(() {
          _engineProgress = total > 0 ? done / total : null;
          _engineUpdateText = tr('downloadingEnginePct', {
            'n': fa(total > 0 ? (done / total * 100).round() : 0),
          });
        });
      } else if (e.name == 'update_progress') {
        final done = (e.data['done'] as num?)?.toInt() ?? 0;
        final total = (e.data['total'] as num?)?.toInt() ?? 0;
        setState(
          () => _appUpdateText = tr('downloadingUpdatePct', {
            'n': fa(total > 0 ? (done / total * 100).round() : 0),
          }),
        );
      }
    });
    unawaited(_loadEngineInfo());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _loadEngineInfo() async {
    try {
      final info = await widget.backend.call('engine_info');
      if (mounted) setState(() => _engineInfo = info);
    } catch (_) {}
  }

  Future<void> _saveToken() async {
    final s = await widget.backend.call('set_settings', {
      'patch': {'github_token': _tokenController.text.trim()},
    });
    widget.onSettingsChanged(s);
    if (mounted) setState(() => _appUpdateText = tr('tokenSaved'));
  }

  Future<void> _checkAppUpdates() async {
    setState(() {
      _checkingApp = true;
      _appUpdateText = tr('checking');
    });
    try {
      final r = await widget.backend.call('check_updates', {'manual': true});
      if (!mounted) return;
      setState(() {
        _appUpdateText = '${r['app_text'] ?? ''}';
        if (_engineUpdateText.isEmpty) {
          _engineUpdateText = '${r['engine_text'] ?? ''}';
        }
      });
      if (r['app_newer'] == true) {
        await _offerAppUpdate(r);
      }
    } catch (e) {
      if (mounted) setState(() => _appUpdateText = tr('errorPrefix', {'e': e}));
    } finally {
      if (mounted) setState(() => _checkingApp = false);
    }
  }

  Future<void> _offerAppUpdate(Map<String, dynamic> r) async {
    final asset = (r['asset'] as Map?)?.cast<String, dynamic>();
    if (asset != null && asset['url'] != null) {
      final ok = await widget.confirm(
        tr('update'),
        tr('appUpdateOffer', {'v': r['app_latest']}),
      );
      if (!ok || !mounted) return;
      try {
        final dl = await widget.backend.call('download_update', {
          'url': asset['url'],
          'name': asset['name'],
        });
        final inst = await widget.backend.call('install_update', {
          'path': dl['path'],
        });
        if (!mounted) return;
        await widget.confirm(tr('update'), '${inst['message']}');
        exit(0);
      } catch (e) {
        if (mounted) widget.showError(tr('updateDownloadFailed', {'e': e}));
      }
      return;
    }
    final ok = await widget.confirm(
      tr('update'),
      tr('appUpdateOpenPage', {'v': r['app_latest']}),
    );
    if (ok) {
      await widget.backend.call('open_url', {
        'url':
            r['app_release_url'] ??
            'https://github.com/${widget.ping['repo']}/releases/latest',
      });
    }
  }

  Future<void> _checkEngineUpdate() async {
    setState(() {
      _checkingEngine = true;
      _engineUpdateText = tr('checking');
    });
    try {
      final r = await widget.backend.call('check_engine_update');
      if (!mounted) return;
      setState(() {
        _engineInfo = {..._engineInfo, ...r};
        _engineUpdateText = '${r['text'] ?? ''}';
      });
    } catch (e) {
      if (mounted)
        setState(() => _engineUpdateText = tr('errorPrefix', {'e': e}));
    } finally {
      if (mounted) setState(() => _checkingEngine = false);
    }
  }

  Future<void> _updateEngine() async {
    setState(() {
      _updatingEngine = true;
      _engineProgress = 0;
      _engineUpdateText = tr('downloadingEngine');
    });
    try {
      final r = await widget.backend.call('update_engine');
      if (!mounted) return;
      setState(() {
        _engineInfo = {..._engineInfo, ...r};
        _engineUpdateText = '${r['text'] ?? ''}';
      });
      await _loadEngineInfo();
    } catch (e) {
      if (mounted)
        setState(() => _engineUpdateText = tr('engineUpdateError', {'e': e}));
    } finally {
      if (mounted) {
        setState(() {
          _updatingEngine = false;
          _engineProgress = null;
        });
      }
    }
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 6),
    child: Text(
      title,
      style: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w700,
        color: t.textPrimary,
      ),
    ),
  );

  Widget _line(String text, {double size = 14}) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      style: TextStyle(fontSize: size, color: t.textBody, height: 1.8),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final engineVersion =
        _engineInfo['engine_version'] ?? widget.ping['engine_version'];
    final modelVersion =
        _engineInfo['model_version'] ?? widget.ping['model_version'];
    final engineUpdateAvailable = _engineInfo['update_available'] == true;
    return Directionality(
      textDirection: L10n.dir,
      child: AlertDialog(
        title: Text(
          tr('settings'),
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: t.textPrimary,
          ),
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ---- language: فارسی / English ----
                _section(tr('languageSection')),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'fa', label: Text('فارسی')),
                    ButtonSegment(value: 'en', label: Text('English')),
                  ],
                  selected: {_lang},
                  onSelectionChanged: (s) async {
                    setState(() => _lang = s.first);
                    L10n.lang = s.first;
                    await widget.onLanguage(s.first);
                    if (mounted) setState(() {});
                  },
                ),
                // ---- section 1: app version (GitHub releases) ----
                _section(tr('appVersionSection')),
                _line(
                  tr('appVersionLine', {'v': fa(widget.ping['app_version'])}),
                ),
                if (_appUpdateText.isNotEmpty) _line(_appUpdateText, size: 13),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: FilledButton(
                    onPressed: _checkingApp ? null : _checkAppUpdates,
                    child: Text(tr('checkAppUpdate')),
                  ),
                ),
                // ---- section 2: Ketab OCR engine core ----
                _section(tr('engineSection')),
                _line(tr('engineVersionLine', {'v': fa(engineVersion)})),
                _line(tr('readerModelLine', {'v': fa(modelVersion)}), size: 13),
                if (_engineUpdateText.isNotEmpty)
                  _line(_engineUpdateText, size: 13),
                if (_updatingEngine) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: _engineProgress,
                      minHeight: 6,
                      color: t.accent,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Row(
                  children: [
                    FilledButton(
                      onPressed: (_checkingEngine || _updatingEngine)
                          ? null
                          : _checkEngineUpdate,
                      child: Text(tr('checkEngineUpdate')),
                    ),
                    if (engineUpdateAvailable) ...[
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _updatingEngine ? null : _updateEngine,
                        child: Text(tr('updateEngine')),
                      ),
                    ],
                  ],
                ),
                // ---- support ----
                _section(tr('supportSection')),
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        '${widget.ping['support_email']}',
                        style: TextStyle(fontSize: 14, color: t.textBody),
                      ),
                    ),
                    TextButton(
                      onPressed: () => widget.backend.call('open_url', {
                        'url': 'mailto:${widget.ping['support_email']}',
                      }),
                      child: Text(tr('sendEmail')),
                    ),
                    TextButton(
                      onPressed: () => Clipboard.setData(
                        ClipboardData(text: '${widget.ping['support_email']}'),
                      ),
                      child: Text(tr('copy')),
                    ),
                  ],
                ),
                // ---- appearance ----
                _section(tr('appearanceSection')),
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(value: false, label: Text(tr('light'))),
                    ButtonSegment(value: true, label: Text(tr('dark'))),
                  ],
                  selected: {_dark},
                  onSelectionChanged: (s) async {
                    setState(() => _dark = s.first);
                    await widget.onTheme(s.first);
                  },
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(tr('autoUpdate')),
                  value: _autoUpdate,
                  onChanged: (v) async {
                    setState(() => _autoUpdate = v ?? true);
                    final s = await widget.backend.call('set_settings', {
                      'patch': {'auto_update': _autoUpdate},
                    });
                    widget.onSettingsChanged(s);
                  },
                ),
                // ---- GitHub token (private repo release checks) ----
                _section(tr('tokenSection')),
                TextField(
                  controller: _tokenController,
                  obscureText: true,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    hintText: tr('tokenHint'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: FilledButton(
                    onPressed: _saveToken,
                    child: Text(tr('saveToken')),
                  ),
                ),
                _line(tr('tokenHelp'), size: 12),
                const SizedBox(height: 8),
                _line(tr('repoLine', {'repo': widget.ping['repo']}), size: 12),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('close')),
          ),
        ],
      ),
    );
  }
}

/// Blue gradient button with a lively hover: lifts, brightens and
/// deepens its shadow under the mouse (Mori: blue buttons felt dead).
class _BlueButton extends StatefulWidget {
  final String label;
  final VoidCallback? onTap;
  const _BlueButton({required this.label, required this.onTap});
  @override
  State<_BlueButton> createState() => _BlueButtonState();
}

class _BlueButtonState extends State<_BlueButton> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final hover = _hover && enabled;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(0, hover ? -1.5 : 0, 0),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: !enabled
                ? const [Color(0xFF93C5FD), Color(0xFFBFDBFE)]
                : hover
                ? const [Color(0xFF3B82F6), Color(0xFF60A5FA)]
                : Tokens.blueGradient,
          ),
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: const Color(
                0xFF2563EB,
              ).withValues(alpha: hover ? 0.55 : 0.35),
              blurRadius: hover ? 16 : 10,
              offset: Offset(0, hover ? 6 : 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: widget.onTap,
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Align(
                widthFactor: 1,
                child: Text(
                  widget.label,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
