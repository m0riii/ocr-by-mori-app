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
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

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
    'searchHint': 'جستجو… (چند کلمه با فاصله، مثل: سند رسید)',
    'history': 'تاریخچه',
    'clearAll': 'پاک کردن همه',
    'noFolder': 'پوشه‌ای اضافه نشده',
    'foldersCount': '{count} پوشه',
    'convertFile': 'تبدیل فایل',
    'addFolder': '+ پوشه',
    'resume': 'ادامه',
    'pause': 'توقف',
    'indexingPaused': 'متوقف شد — {done} از {total} فایل نمایه شد',
    'indexingProgress': 'در حال نمایه‌سازی… {done} از {total} فایل',
    'indexingDetail': 'در حال نمایه‌سازی… {percent}٪ — صفحهٔ {page} از {pages}',
    'indexingPercent': 'در حال نمایه‌سازی… {percent}٪',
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
    'removeFolder': 'حذف پوشه',
    'removeFolderConfirm':
        'از حذف پوشهٔ «{name}» مطمئن هستید؟ فایل‌های نمایه‌شدهٔ آن از جستجو حذف می‌شوند.',
    'deleteConfirm': '«{title}» از آرشیو حذف شود؟',
    'noTextYet': 'هنوز متنی برای این فایل استخراج نشده است.',
    'text': 'متن',
    'page': 'صفحهٔ {n}',
    'openFile': 'باز کردن فایل',
    'openPage': 'باز کردن',
    'downloadingEnginePct': 'در حال دانلود موتور… {n}٪',
    'downloadingUpdatePct': 'در حال دانلود به‌روزرسانی… {n}٪',
    'appUpdateUnavailable': 'به‌روزرسانی برنامه فعلاً در دسترس نیست',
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
    'supportSection': 'پشتیبانی و برنامه‌نویس',
    'developerLine': 'برنامه‌نویس: Mori',
    'sendEmail': 'ارسال ایمیل',
    'appearanceSection': 'ظاهر',
    'light': 'روشن',
    'dark': 'تیره',
    'updateAvailableApp':
        'نسخهٔ جدید برنامه {v} منتشر شده است — از تنظیمات به‌روزرسانی کنید',
    'updateAvailableEngine':
        'موتور جدید Ketab OCR نسخهٔ {v} منتشر شده است — از تنظیمات آپدیت کنید',
    'newBadge': 'جدید',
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
    'searchHint': 'Search… (multiple words, e.g. invoice bank)',
    'history': 'History',
    'clearAll': 'Clear all',
    'noFolder': 'No folder added',
    'foldersCount': '{count} folders',
    'convertFile': 'Convert file',
    'addFolder': '+ Folder',
    'resume': 'Resume',
    'pause': 'Pause',
    'indexingPaused': 'Paused — {done} of {total} files indexed',
    'indexingProgress': 'Indexing… {done} of {total} files',
    'indexingDetail': 'Indexing… {percent}% — page {page} of {pages}',
    'indexingPercent': 'Indexing… {percent}%',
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
    'removeFolder': 'Remove folder',
    'removeFolderConfirm':
        'Are you sure you want to remove the folder "{name}"? Its indexed files will be removed from search.',
    'deleteConfirm': 'Delete “{title}” from the archive?',
    'noTextYet': 'No text has been extracted for this file yet.',
    'text': 'Text',
    'page': 'Page {n}',
    'openFile': 'Open file',
    'openPage': 'Open',
    'downloadingEnginePct': 'Downloading engine… {n}%',
    'downloadingUpdatePct': 'Downloading update… {n}%',
    'appUpdateUnavailable': 'App update is not available right now',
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
    'supportSection': 'Support & developer',
    'developerLine': 'Developer: Mori',
    'sendEmail': 'Send email',
    'appearanceSection': 'Appearance',
    'light': 'Light',
    'dark': 'Dark',
    'updateAvailableApp':
        'A new app version {v} is available — update from Settings',
    'updateAvailableEngine':
        'A new Ketab OCR engine {v} is available — update from Settings',
    'newBadge': 'NEW',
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
      : const [Color(0xFFDCE6F0), Color(0xFFD0DCEA), Color(0xFFC2D2E2)];
  Color get textPrimary => dark ? Colors.white : const Color(0xFF2E3440);
  Color get textBody =>
      dark ? const Color(0xFFCBD5E1) : const Color(0xFF454C59);
  Color get textMuted =>
      dark ? const Color(0xFF94A3B8) : const Color(0xFF6B7280);
  Color get accent => dark ? const Color(0xFF60A5FA) : const Color(0xFF3B6EA5);
  Color get fieldBg => dark
      ? const Color.fromRGBO(255, 255, 255, 0.08)
      : const Color(0xFFE6EEF6);
  Color get fieldBorder => dark
      ? const Color.fromRGBO(255, 255, 255, 0.16)
      : const Color(0xFFB4C6D8);
  Color get chipBg => dark
      ? const Color.fromRGBO(255, 255, 255, 0.08)
      : const Color(0xFFE6EEF6);
  Color get chipBorder => dark
      ? const Color.fromRGBO(255, 255, 255, 0.14)
      : const Color(0xFFBCCFDF);
  Color get cardBg => dark
      ? const Color.fromRGBO(255, 255, 255, 0.07)
      : const Color(0xFFE6EEF6);
  Color get cardBorder => dark
      ? const Color.fromRGBO(255, 255, 255, 0.14)
      : const Color(0xFFB4C6D8);
  Color get selectedBg =>
      dark ? const Color(0xFF1E2A45) : const Color(0xFFCFE0F0);
  Color get highlightBg =>
      dark ? const Color.fromRGBO(251, 191, 36, 0.35) : const Color(0xFFF2DFA7);
  Color get iconBtnBg => dark
      ? const Color.fromRGBO(255, 255, 255, 0.08)
      : const Color(0xFFE6EEF6);
  Color get iconColor => dark ? Colors.white : const Color(0xFF374151);
  static const blueGradient = [Color(0xFF2563EB), Color(0xFF3B82F6)];
}

/// Small blue pill shown next to a section (or on the settings gear)
/// when an app/engine update is available: «جدید» / "NEW".
class _NewBadge extends StatelessWidget {
  final bool compact;
  const _NewBadge({this.compact = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 8,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF3B82F6),
        borderRadius: BorderRadius.circular(999),
        border: compact ? Border.all(color: Colors.white, width: 1.2) : null,
        boxShadow: const [
          BoxShadow(
            color: Color(0x553B82F6),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Text(
        tr('newBadge'),
        style: TextStyle(
          color: Colors.white,
          fontSize: compact ? 8 : 11,
          fontWeight: FontWeight.w800,
          height: 1.25,
        ),
      ),
    );
  }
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
  final _resultsScrollController = ScrollController();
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
  // Update-available flags driving the «جدید»/NEW badges on the
  // settings gear and inside Settings. Set by the 10-day background
  // check event and by manual checks in Settings (via callback).
  bool _appUpdateAvailable = false;
  bool _engineUpdateAvailable = false;
  String? _appUpdateVersion;
  String? _engineUpdateVersion;
  double? _convertProgress;
  bool _converting = false;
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
      final note = _ping['engine_note'];
      if (note is String && note.isNotEmpty) {
        setState(() => _statusText = note);
      }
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
    final path = '${_settings['last_selected_path'] ?? ''}';
    final page = (_settings['last_selected_page'] as num?)?.toInt() ?? 1;
    if (path.isNotEmpty) {
      // Ignore gracefully if the book/folder no longer exists.
      for (final row in _archiveFiles) {
        if (row['path'] == path) {
          _selectedBook = row;
          break;
        }
      }
    }
    final query = '${_settings['last_query'] ?? ''}'.trim();
    if (query.isEmpty) return;
    _searchController.text = query;
    _searchController.selection = TextSelection.collapsed(offset: query.length);
    await _doSearch(record: false);
    if (!mounted || path.isEmpty) return;
    final i = _results.indexWhere(
      (r) => r['path'] == path && (r['page'] as num?)?.toInt() == page,
    );
    if (i >= 0) setState(() => _selectedResultIndex = i);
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
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2563EB),
          brightness: _dark ? Brightness.dark : Brightness.light,
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: _dark
              ? const Color(0xFF1E293B)
              : const Color(0xFFE6EEF6),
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
      child: _ShineLogo(
        asset: t.dark ? 'assets/logo.png' : 'assets/logo_dark.png',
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
          Stack(
            clipBehavior: Clip.none,
            children: [
              _iconButton(
                Icons.settings_outlined,
                tooltip: tr('settings'),
                onTap: _openSettings,
              ),
              if (_appUpdateAvailable || _engineUpdateAvailable)
                const PositionedDirectional(
                  top: -6,
                  end: -8,
                  child: IgnorePointer(child: _NewBadge(compact: true)),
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
      onRemove: () => _removeFolder(folder),
    );
  }

  Widget _blueButton({required String label, VoidCallback? onTap}) {
    return _BlueButton(label: label, onTap: onTap);
  }

  Widget _indexingRow() {
    final done = (_indexStatus['done'] as num?)?.toInt() ?? 0;
    final total = (_indexStatus['total'] as num?)?.toInt() ?? 0;
    final paused = _indexStatus['paused'] == true;
    final percent =
        (_indexStatus['percent'] as num?)?.toInt() ??
        (total > 0 ? (done * 100 / total).round() : 0);
    final page = (_indexStatus['page'] as num?)?.toInt() ?? 0;
    final pages = (_indexStatus['pages'] as num?)?.toInt() ?? 0;
    final stage = '${_indexStatus['stage'] ?? ''}';
    final currentFile = '${_indexStatus['current_file'] ?? ''}';
    final String label;
    if (paused) {
      label = tr('indexingPaused', {'done': fa(done), 'total': fa(total)});
    } else if (pages > 0) {
      label = tr('indexingDetail', {
        'percent': fa(percent),
        'page': fa(page),
        'pages': fa(pages),
      });
    } else {
      label = tr('indexingPercent', {'percent': fa(percent)});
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
                  value: percent / 100,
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
        filePath: '${file['path']}',
        title: '${file['title'] ?? file['path']}',
        pages: pages,
        initialPage: page,
        query: query,
        // Opens the page currently visible in the viewer, not the
        // page the viewer was first opened at.
        onOpenFile: (visiblePage) => unawaited(
          _backend.call('open_pdf_at_page', {
            'path': file['path'],
            'page': visiblePage,
          }),
        ),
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
  final BackendClient backend;
  final String filePath;
  final String title;
  final List<Map<String, dynamic>> pages;
  final int initialPage;
  final String query;
  final ValueChanged<int> onOpenFile;
  const _TextViewerDialog({
    required this.tokens,
    required this.backend,
    required this.filePath,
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
  final _listKey = GlobalKey();
  final _scrollController = ScrollController();
  // App-level preview cache (survives dialog close/reopen, so a
  // reopened viewer shows previews instantly) + in-flight dedupe.
  // v0.8 bug: per-dialog futures + concurrent backend renders hung
  // forever on reopen, leaving an endless spinner.
  static final _previewCache = <String, Uint8List>{};
  static final _previewInFlight = <String, Future<Uint8List?>>{};
  late int _currentPage;

  Future<Uint8List?> _previewFor(int page) {
    final key = '${widget.filePath}#$page';
    final cached = _previewCache[key];
    if (cached != null) return Future.value(cached);
    return _previewInFlight.putIfAbsent(key, () async {
      try {
        final r = await widget.backend
            .call('page_preview', {'path': widget.filePath, 'page': page})
            .timeout(const Duration(seconds: 20));
        final b64 = r['image_base64'] as String?;
        if (b64 == null || b64.isEmpty) return null;
        final bytes = base64Decode(b64);
        if (_previewCache.length > 60) _previewCache.clear();
        _previewCache[key] = bytes;
        return bytes;
      } catch (_) {
        return null; // best-effort; retry placeholder shown
      } finally {
        _previewInFlight.remove(key);
      }
    });
  }

  void _showPreviewLarge(int page, Uint8List bytes) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: Stack(
          children: [
            InteractiveViewer(
              maxScale: 5,
              child: Image.memory(bytes, fit: BoxFit.contain),
            ),
            PositionedDirectional(
              top: 4,
              end: 4,
              child: IconButton(
                icon: const Icon(Icons.close),
                tooltip: tr('close'),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Fixed preview height: placeholder and loaded image occupy the
  // exact same space, so item heights never jump while scrolling.
  // (v0.8 bug: 220px placeholder grew to ~500px on load, which kept
  // changing maxScrollExtent mid-drag and pinned the scrollbar
  // thumb at the bottom.)
  static const _previewHeight = 430.0;

  Widget _pagePreview(int page) {
    final t = widget.tokens;
    return FutureBuilder<Uint8List?>(
      future: _previewFor(page),
      builder: (ctx, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Container(
            height: _previewHeight,
            alignment: Alignment.center,
            child: SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: t.accent,
              ),
            ),
          );
        }
        final bytes = snap.data;
        if (bytes == null) {
          // Failed/timed out: tap to retry instead of endless spinner.
          return GestureDetector(
            onTap: () => setState(() {}),
            child: Container(
              height: _previewHeight,
              alignment: Alignment.center,
              child: Icon(Icons.refresh, size: 30, color: t.textMuted),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: GestureDetector(
            onTap: () => _showPreviewLarge(page, bytes),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Container(
                height: _previewHeight,
                width: double.infinity,
                decoration: BoxDecoration(
                  border: Border.all(color: t.cardBorder),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Image.memory(
                  bytes,
                  fit: BoxFit.contain,
                  cacheWidth: 760,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _currentPage = widget.initialPage;
    _scrollController.addListener(_trackVisiblePage);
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

  @override
  void dispose() {
    _scrollController.removeListener(_trackVisiblePage);
    _scrollController.dispose();
    super.dispose();
  }

  /// Current page = last page whose top has scrolled to (or past)
  /// near the top of the list viewport.
  void _trackVisiblePage() {
    final listCtx = _listKey.currentContext;
    if (listCtx == null) return;
    final listBox = listCtx.findRenderObject() as RenderBox?;
    if (listBox == null || !listBox.hasSize) return;
    final viewportTop = listBox.localToGlobal(Offset.zero).dy;
    int? best;
    double bestDy = double.negativeInfinity;
    for (final entry in _pageKeys.entries) {
      final ctx = entry.value.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final dy = box.localToGlobal(Offset.zero).dy - viewportTop;
      if (dy <= 80 && dy > bestDy) {
        bestDy = dy;
        best = entry.key;
      }
    }
    if (best != null && best != _currentPage) {
      _currentPage = best;
    }
  }

  List<String> get _terms {
    final out = <String>{};
    for (final raw in widget.query.split(RegExp(r'\s+'))) {
      final w = raw.replaceAll(RegExp(r'^#+'), '').replaceAll('"', '');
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

  TextSpan _highlight(String text, TextStyle style) {
    final t = widget.tokens;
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

  /// Page text with the original's rhythm: stored text is plain (no
  /// heading metadata), so a short first line is treated as the
  /// page heading — bold and a step larger, like the source file.
  /// Line breaks / paragraph spacing of the rest are preserved, and
  /// search highlighting works inside the heading too.
  TextSpan _pageText(String text) {
    final t = widget.tokens;
    final body = TextStyle(
      fontFamily: 'Vazirmatn',
      fontSize: 15,
      height: 2.0,
      color: t.textBody,
    );
    final lines = text.split('\n');
    final firstIdx = lines.indexWhere((l) => l.trim().isNotEmpty);
    if (firstIdx < 0) return TextSpan(text: text, style: body);
    final heading = lines[firstIdx].trim();
    if (heading.length > 90 || lines.length - firstIdx < 2) {
      return _highlight(text, body);
    }
    final headingStyle = TextStyle(
      fontFamily: 'Vazirmatn',
      fontSize: 18.5,
      height: 1.7,
      fontWeight: FontWeight.w700,
      color: t.textPrimary,
    );
    final rest = lines.sublist(firstIdx + 1).join('\n');
    return TextSpan(
      style: body,
      children: [
        _highlight(heading, headingStyle),
        if (rest.trim().isNotEmpty) ...[
          const TextSpan(text: '\n'),
          _highlight(rest, body),
        ],
      ],
    );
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
          // Explicit Scrollbar so Mori can see the text length and
          // drag the thumb to the bottom. scrollbars:false only
          // suppresses the automatic desktop scrollbar (which would
          // duplicate this one); the explicit Scrollbar still shows.
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: Scrollbar(
              controller: _scrollController,
              thumbVisibility: true,
              trackVisibility: true,
              interactive: true,
              thickness: 10,
              radius: const Radius.circular(5),
              child: ListView.builder(
                key: _listKey,
                controller: _scrollController,
                // Keep several pages built above/below so scrollbar
                // drags (especially back up from the bottom) don't
                // fight extent re-estimation of unbuilt items.
                scrollCacheExtent: const ScrollCacheExtent.pixels(4000),
                // Gutter so text never sits under the thumb.
                padding: const EdgeInsetsDirectional.only(end: 18),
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
                      Row(
                        children: [
                          Text(
                            tr('page', {'n': fa(page)}),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: t.accent,
                            ),
                          ),
                          const Spacer(),
                          // Per-page open: PDF at exactly this page.
                          TextButton.icon(
                            onPressed: () => widget.onOpenFile(page),
                            icon: const Icon(Icons.open_in_new, size: 15),
                            label: Text(
                              tr('openPage'),
                              style: const TextStyle(fontSize: 12.5),
                            ),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _pagePreview(page),
                      SelectableText.rich(
                        _pageText('${p['text']}'),
                        textAlign: L10n.en ? TextAlign.left : TextAlign.right,
                        textDirection: L10n.dir,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              _trackVisiblePage();
              widget.onOpenFile(_currentPage);
            },
            child: Text(tr('openFile')),
          ),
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
/// appearance.
class _SettingsDialog extends StatefulWidget {
  final Tokens tokens;
  final BackendClient backend;
  final Map<String, dynamic> ping;
  final Map<String, dynamic> settings;
  final bool dark;
  final Future<void> Function(bool dark) onTheme;
  final Future<void> Function(String lang) onLanguage;
  final void Function(Map<String, dynamic>) onSettingsChanged;
  final bool appUpdateAvailable;
  final bool engineUpdateAvailable;
  final String? appUpdateVersion;
  final String? engineUpdateVersion;
  final void Function({
    required bool appAvailable,
    required bool engineAvailable,
    String? appVersion,
    String? engineVersion,
  })
  onUpdateStateChanged;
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
    required this.appUpdateAvailable,
    required this.engineUpdateAvailable,
    required this.appUpdateVersion,
    required this.engineUpdateVersion,
    required this.onUpdateStateChanged,
    required this.confirm,
    required this.showError,
  });
  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late bool _dark;
  late String _lang;
  String _appUpdateText = '';
  String _engineUpdateText = '';
  Map<String, dynamic> _engineInfo = {};
  bool _checkingApp = false;
  bool _checkingEngine = false;
  bool _updatingEngine = false;
  // NEW-badge flags, seeded from the app state (10-day check) and
  // kept in sync back to it after manual checks / installs.
  late bool _appUpdateAvailable;
  late bool _engineUpdateAvailable;
  String? _appUpdateVersion;
  String? _engineUpdateVersion;
  double? _engineProgress;
  StreamSubscription<BackendEvent>? _sub;

  // Derive from local _dark so switching theme recolours the dialog
  // live instead of keeping the tokens captured when it opened.
  Tokens get t => Tokens(_dark);

  @override
  void initState() {
    super.initState();
    _dark = widget.dark;
    _lang = L10n.lang;
    _appUpdateAvailable = widget.appUpdateAvailable;
    _engineUpdateAvailable = widget.engineUpdateAvailable;
    _appUpdateVersion = widget.appUpdateVersion;
    _engineUpdateVersion = widget.engineUpdateVersion;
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
    super.dispose();
  }

  void _reportUpdateState() {
    widget.onUpdateStateChanged(
      appAvailable: _appUpdateAvailable,
      engineAvailable: _engineUpdateAvailable,
      appVersion: _appUpdateVersion,
      engineVersion: _engineUpdateVersion,
    );
  }

  Future<void> _loadEngineInfo() async {
    try {
      final info = await widget.backend.call('engine_info');
      // engine_info always reports update_available:false; keep a
      // known-available update (badge + update button) intact.
      if (mounted) {
        setState(
          () => _engineInfo = {
            ...info,
            'update_available':
                _engineUpdateAvailable || info['update_available'] == true,
          },
        );
      }
    } catch (_) {}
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
        // Private repo: no token UI any more, so show a neutral
        // message instead of token instructions.
        _appUpdateText = r['app_check_error'] == 'private_or_not_found'
            ? tr('appUpdateUnavailable')
            : '${r['app_text'] ?? ''}';
        if (_engineUpdateText.isEmpty) {
          _engineUpdateText = '${r['engine_text'] ?? ''}';
        }
        // NEW badges: app result is authoritative when the check
        // actually ran; a failed/offline check keeps the old badge.
        // Engine only ever turns on here (package-version check must
        // not wipe a known model-only update).
        if (r['offline'] != true && r['app_check_error'] == null) {
          _appUpdateAvailable = r['app_newer'] == true;
          _appUpdateVersion = _appUpdateAvailable
              ? '${r['app_latest'] ?? ''}'
              : null;
        }
        if (r['engine_newer'] == true) {
          _engineUpdateAvailable = true;
          _engineUpdateVersion = '${r['engine_latest'] ?? ''}';
          _engineInfo = {..._engineInfo, 'update_available': true};
        }
      });
      _reportUpdateState();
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
        // Installed: clear the NEW badge before restarting.
        setState(() {
          _appUpdateAvailable = false;
          _appUpdateVersion = null;
        });
        _reportUpdateState();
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
        // Authoritative unless offline (keep the old badge then).
        if (r['offline'] != true) {
          _engineUpdateAvailable = r['update_available'] == true;
          _engineUpdateVersion = _engineUpdateAvailable
              ? '${r['package_latest'] ?? r['reader_latest'] ?? ''}'
              : null;
        }
      });
      _reportUpdateState();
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
        // Updated: clear the NEW badge.
        if (r['update_available'] != true) {
          _engineUpdateAvailable = false;
          _engineUpdateVersion = null;
        }
      });
      _reportUpdateState();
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

  Widget _section(String title, {bool first = false, bool badge = false}) =>
      Padding(
        padding: EdgeInsets.only(top: first ? 2 : 18, bottom: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!first) ...[
              Divider(height: 1, color: t.fieldBorder),
              const SizedBox(height: 14),
            ],
            Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    textAlign: TextAlign.start,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: t.textPrimary,
                    ),
                  ),
                ),
                if (badge) ...[const SizedBox(width: 8), const _NewBadge()],
              ],
            ),
          ],
        ),
      );

  Widget _line(String text, {double size = 14}) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      textAlign: TextAlign.start,
      style: TextStyle(fontSize: size, color: t.textBody, height: 1.8),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final engineVersion =
        _engineInfo['engine_version'] ?? widget.ping['engine_version'];
    final modelVersion =
        _engineInfo['model_version'] ?? widget.ping['model_version'];
    final engineUpdateAvailable =
        _engineUpdateAvailable || _engineInfo['update_available'] == true;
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
        // Close stays pinned in actions, outside the scroll area,
        // centered (not left or right) in both fa RTL and en LTR.
        actionsAlignment: MainAxisAlignment.center,
        content: SizedBox(
          width: 460,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.72,
            ),
            // No visible side scrollbar (Mori's preference): wheel
            // scrolling only, nothing overlapping the text.
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(scrollbars: false),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ---- language: فارسی / English ----
                    _section(tr('languageSection'), first: true),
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
                    // ---- Ketab OCR engine core ----
                    _section(
                      tr('engineSection'),
                      badge: _engineUpdateAvailable,
                    ),
                    _line(tr('engineVersionLine', {'v': fa(engineVersion)})),
                    _line(
                      tr('readerModelLine', {'v': fa(modelVersion)}),
                      size: 13,
                    ),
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
                    // ---- app version (GitHub releases) ----
                    _section(
                      tr('appVersionSection'),
                      badge: _appUpdateAvailable,
                    ),
                    _line(
                      tr('appVersionLine', {
                        'v': fa(widget.ping['app_version']),
                      }),
                    ),
                    if (_appUpdateText.isNotEmpty)
                      _line(_appUpdateText, size: 13),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton(
                        onPressed: _checkingApp ? null : _checkAppUpdates,
                        child: Text(tr('checkAppUpdate')),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _line(
                      tr('repoLine', {'repo': widget.ping['repo']}),
                      size: 12,
                    ),
                    // ---- support & developer ----
                    _section(tr('supportSection')),
                    Row(
                      children: [
                        Expanded(
                          child: Directionality(
                            textDirection: TextDirection.ltr,
                            child: SelectableText(
                              '${widget.ping['support_email']}',
                              textAlign: TextAlign.start,
                              style: TextStyle(fontSize: 14, color: t.textBody),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () => widget.backend.call('open_url', {
                            'url': 'mailto:${widget.ping['support_email']}',
                          }),
                          child: Text(tr('sendEmail')),
                        ),
                      ],
                    ),
                    _line(tr('developerLine')),
                    const SizedBox(height: 4),
                  ],
                ),
              ),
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
/// Magnifier inside the search field: grows and tilts on hover,
/// click runs the search (same as pressing Enter).
/// Header logo with a crystal shine: on hover a diagonal light band
/// sweeps across the letters once, with a slight scale-up.
class _ShineLogo extends StatefulWidget {
  final String asset;
  const _ShineLogo({required this.asset});
  @override
  State<_ShineLogo> createState() => _ShineLogoState();
}

class _ShineLogoState extends State<_ShineLogo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shine = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );
  bool _hover = false;

  @override
  void dispose() {
    _shine.dispose();
    super.dispose();
  }

  Widget _image({Color? color}) =>
      Image.asset(widget.asset, height: 42, fit: BoxFit.contain, color: color);

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) {
        setState(() => _hover = true);
        _shine.forward(from: 0);
      },
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedScale(
        scale: _hover ? 1.02 : 1.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        child: Stack(
          children: [
            // Soft crystal glow behind the letters while hovering.
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _hover ? 0.55 : 0.0,
                  duration: const Duration(milliseconds: 220),
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6),
                    child: _image(color: const Color(0xFF7CC4FF)),
                  ),
                ),
              ),
            ),
            _image(),
            // Shine band masked to the logo glyphs themselves.
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _shine,
                  builder: (context, _) {
                    final v = Curves.easeInOut.transform(_shine.value);
                    // Band travels from before the logo to after it.
                    final center = -0.35 + v * 1.7;
                    return ShaderMask(
                      blendMode: BlendMode.srcIn,
                      shaderCallback: (rect) => LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: const [
                          Colors.transparent,
                          Color(0x66FFFFFF),
                          Color(0xE6FFFFFF),
                          Color(0x66FFFFFF),
                          Colors.transparent,
                        ],
                        stops: [
                          (center - 0.28).clamp(0.0, 1.0),
                          (center - 0.12).clamp(0.0, 1.0),
                          center.clamp(0.0, 1.0),
                          (center + 0.12).clamp(0.0, 1.0),
                          (center + 0.28).clamp(0.0, 1.0),
                        ],
                      ).createShader(rect),
                      child: _image(color: Colors.white),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchIconButton extends StatefulWidget {
  final Color color;
  final Color hoverColor;
  final VoidCallback onTap;
  const _SearchIconButton({
    required this.color,
    required this.hoverColor,
    required this.onTap,
  });
  @override
  State<_SearchIconButton> createState() => _SearchIconButtonState();
}

class _SearchIconButtonState extends State<_SearchIconButton> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: widget.onTap,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: AnimatedScale(
              scale: _hover ? 1.18 : 1.0,
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
              child: AnimatedRotation(
                turns: _hover ? -0.035 : 0,
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOut,
                child: Icon(
                  Icons.search,
                  size: 24,
                  color: _hover ? widget.hoverColor : widget.color,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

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

/// Folder chip: lifts, brightens and deepens its shadow on hover,
/// exactly like _BlueButton.
class _FolderChip extends StatefulWidget {
  final String name;
  final String path;
  final VoidCallback onRemove;
  const _FolderChip({
    required this.name,
    required this.path,
    required this.onRemove,
  });
  @override
  State<_FolderChip> createState() => _FolderChipState();
}

class _FolderChipState extends State<_FolderChip> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(0, _hover ? -1.5 : 0, 0),
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: _hover
                ? const [Color(0xFF3B82F6), Color(0xFF60A5FA)]
                : Tokens.blueGradient,
          ),
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: const Color(
                0xFF2563EB,
              ).withValues(alpha: _hover ? 0.55 : 0.35),
              blurRadius: _hover ? 16 : 10,
              offset: Offset(0, _hover ? 6 : 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.folder_outlined, size: 19, color: Colors.white),
            const SizedBox(width: 8),
            Tooltip(
              message: widget.path,
              child: Text(
                widget.name,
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
              onTap: widget.onRemove,
              child: const Padding(
                padding: EdgeInsets.all(4),
                child: Icon(Icons.close, size: 18, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// More than five folders: a stacked-cards chip (offset, rotated layers
/// behind the front chip, like a deck of cards). Clicking it opens a
/// floating menu anchored under the stack, listing every folder with a
/// × to remove it (same confirm flow as the chips). Click outside,
/// Esc, or picking a row closes the menu.
class _FolderStack extends StatefulWidget {
  final List<String> folders;
  final Tokens tokens;
  final ValueChanged<String> onRemove;
  const _FolderStack({
    required this.folders,
    required this.tokens,
    required this.onRemove,
  });
  @override
  State<_FolderStack> createState() => _FolderStackState();
}

class _FolderStackState extends State<_FolderStack> {
  final _link = LayerLink();
  final _menuScroll = ScrollController();
  OverlayEntry? _menu;
  bool _hover = false;

  static String _name(String folder) =>
      folder.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).lastOrNull ??
      folder;

  @override
  void didUpdateWidget(_FolderStack old) {
    super.didUpdateWidget(old);
    if (_menu != null) {
      if (widget.folders.length <= 5) {
        _closeMenu();
      } else {
        _menu!.markNeedsBuild();
      }
    }
  }

  @override
  void dispose() {
    _menu?.remove();
    _menu = null;
    _menuScroll.dispose();
    super.dispose();
  }

  void _toggleMenu() => _menu == null ? _openMenu() : _closeMenu();

  void _openMenu() {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    _menu = OverlayEntry(
      builder: (context) => Stack(
        children: [
          // Barrier: click anywhere outside closes the menu.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closeMenu,
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: rtl ? Alignment.bottomRight : Alignment.bottomLeft,
            followerAnchor: rtl ? Alignment.topRight : Alignment.topLeft,
            offset: const Offset(0, 8),
            child: Focus(
              autofocus: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  _closeMenu();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOut,
                builder: (context, value, child) => Opacity(
                  opacity: value,
                  child: Transform.translate(
                    offset: Offset(0, -6 * (1 - value)),
                    child: child,
                  ),
                ),
                child: _menuCard(),
              ),
            ),
          ),
        ],
      ),
    );
    Overlay.of(context).insert(_menu!);
    setState(() {});
  }

  void _closeMenu() {
    _menu?.remove();
    _menu = null;
    if (mounted) setState(() {});
  }

  Widget _menuCard() {
    final t = widget.tokens;
    return Material(
      color: t.dark ? const Color(0xFF16233D) : const Color(0xFFE6EEF6),
      elevation: 18,
      shadowColor: Colors.black.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        width: 330,
        constraints: const BoxConstraints(maxHeight: 360),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: t.fieldBorder),
        ),
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: Scrollbar(
            controller: _menuScroll,
            thumbVisibility: true,
            trackVisibility: true,
            interactive: true,
            thickness: 10,
            radius: const Radius.circular(5),
            child: ListView.separated(
              controller: _menuScroll,
              shrinkWrap: true,
              // Directional end gutter: the bar sits in its own space
              // (left in RTL fa, right in LTR en), never over the text.
              padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 28, 8),
              itemCount: widget.folders.length,
              separatorBuilder: (context, i) =>
                  Divider(height: 1, color: t.fieldBorder),
              itemBuilder: (context, i) {
                final folder = widget.folders[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: _closeMenu,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.folder_outlined, size: 20, color: t.accent),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Tooltip(
                            message: folder,
                            child: Text(
                              _name(folder),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: t.textPrimary,
                              ),
                            ),
                          ),
                        ),
                        Tooltip(
                          message: tr('removeFolder'),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () {
                              _closeMenu();
                              widget.onRemove(folder);
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                Icons.close,
                                size: 19,
                                color: t.dark
                                    ? const Color(0xFFF87171)
                                    : const Color(0xFFDC2626),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _layer({
    required double end,
    required double top,
    required double angle,
    required double opacity,
  }) {
    return AnimatedPositionedDirectional(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      end: end,
      top: top,
      child: Transform.rotate(
        angle: angle,
        child: Opacity(
          opacity: opacity,
          child: Container(
            width: 244,
            height: 44,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: Tokens.blueGradient,
              ),
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final open = _menu != null;
    return CompositedTransformTarget(
      link: _link,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: _toggleMenu,
          child: Tooltip(
            message: tr('foldersCount', {'count': fa(widget.folders.length)}),
            child: SizedBox(
              width: 262,
              height: 54,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  _layer(
                    end: _hover ? 2 : 0,
                    top: _hover ? 10 : 9,
                    angle: -0.052,
                    opacity: 0.55,
                  ),
                  _layer(
                    end: _hover ? 10 : 9,
                    top: _hover ? 5 : 4.5,
                    angle: -0.026,
                    opacity: 0.75,
                  ),
                  PositionedDirectional(
                    start: 0,
                    top: 0,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      curve: Curves.easeOut,
                      transform: Matrix4.translationValues(
                        0,
                        _hover ? -1.5 : 0,
                        0,
                      ),
                      width: 244,
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: _hover || open
                              ? const [Color(0xFF3B82F6), Color(0xFF60A5FA)]
                              : Tokens.blueGradient,
                        ),
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(
                              0xFF2563EB,
                            ).withValues(alpha: _hover ? 0.55 : 0.35),
                            blurRadius: _hover ? 16 : 10,
                            offset: Offset(0, _hover ? 6 : 4),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.folder_outlined,
                            size: 19,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Tooltip(
                              message: widget.folders.first,
                              child: Text(
                                _name(widget.folders.first),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              fa(widget.folders.length),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF2563EB),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          AnimatedRotation(
                            turns: open ? 0.5 : 0,
                            duration: const Duration(milliseconds: 140),
                            child: const Icon(
                              Icons.expand_more,
                              size: 20,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
