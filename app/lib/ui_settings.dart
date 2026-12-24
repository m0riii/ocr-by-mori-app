part of 'main.dart';

// Settings dialog — split from main.dart for v0.8.1.

/// Telegram-style prompt for a staged app update: «راه‌اندازی مجدد»
/// launches the backend updater script and exits the app (the script
/// waits for exit, swaps folders, relaunches); «بعداً» keeps the
/// staged update on disk so the next launch prompts again.
/// Returns true when the user chose Later.
Future<bool> _promptStagedAppUpdate(
  BuildContext context,
  BackendClient backend,
  String version,
  void Function(String) showError,
) async {
  final restart = await showDialog<bool>(
    context: context,
    builder: (context) => Directionality(
      textDirection: L10n.dir,
      child: AlertDialog(
        title: Text(tr('restartTitle')),
        content: Text(tr('appUpdateRestartBody', {'v': fa(version)})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('restartLater')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('restartNow')),
          ),
        ],
      ),
    ),
  );
  if (restart != true) return true;
  try {
    await backend.call('app_update_install', {'app_pid': pid});
  } catch (e) {
    showError(tr('appUpdateInstallFailed', {'e': e}));
    return true;
  }
  exit(0);
}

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
  bool _downloadingApp = false;
  double? _appProgress;
  String? _stagedAppVersion;
  Map<String, dynamic>? _appAsset;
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
      } else if (e.name == 'app_update_progress' ||
          e.name == 'update_progress') {
        final done = (e.data['done'] as num?)?.toInt() ?? 0;
        final total = (e.data['total'] as num?)?.toInt() ?? 0;
        setState(() {
          _appProgress = total > 0 ? done / total : null;
          _appUpdateText = tr('downloadingUpdatePct', {
            'n': fa(total > 0 ? (done / total * 100).round() : 0),
          });
        });
      }
    });
    unawaited(_loadEngineInfo());
    unawaited(_loadStagedAppUpdate());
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
        } else if (r['engine_models_up_to_date'] == true) {
          // Models already updated in-app: clear badge/button even
          // though the bundled engine code is still older.
          _engineUpdateAvailable = false;
          _engineUpdateVersion = null;
          _engineInfo = {..._engineInfo, 'update_available': false};
          _engineUpdateText = '${r['engine_text'] ?? ''}';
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

  Future<void> _loadStagedAppUpdate() async {
    try {
      final r = await widget.backend.call('app_update_status');
      if (!mounted || r['staged'] != true) return;
      setState(() {
        _stagedAppVersion = '${r['version'] ?? ''}';
        _appUpdateAvailable = true;
        _appUpdateVersion = _stagedAppVersion;
        _appUpdateText = tr('appUpdateReadyLine', {'v': fa(_stagedAppVersion)});
      });
      _reportUpdateState();
    } catch (_) {}
  }

  Future<void> _offerAppUpdate(Map<String, dynamic> r) async {
    final staged = (r['staged_update'] as Map?)?.cast<String, dynamic>();
    if (staged != null && staged['staged'] == true) {
      if (!mounted) return;
      setState(() {
        _stagedAppVersion = '${staged['version'] ?? r['app_latest'] ?? ''}';
        _appUpdateText = tr('appUpdateReadyLine', {'v': fa(_stagedAppVersion)});
      });
      await _promptStagedAppUpdate(
        context,
        widget.backend,
        _stagedAppVersion!,
        widget.showError,
      );
      return;
    }
    final asset = (r['asset'] as Map?)?.cast<String, dynamic>();
    if (asset != null && asset['url'] != null) {
      if (mounted) setState(() => _appAsset = asset);
      final ok = await widget.confirm(
        tr('update'),
        tr('appUpdateOffer', {'v': r['app_latest']}),
      );
      if (!ok || !mounted) return;
      await _downloadAppUpdate(asset, '${r['app_latest'] ?? ''}');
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

  Future<void> _downloadAppUpdate(
    Map<String, dynamic> asset,
    String version,
  ) async {
    setState(() {
      _downloadingApp = true;
      _appProgress = 0;
      _appUpdateText = tr('downloadingUpdatePct', {'n': fa(0)});
    });
    try {
      final r = await widget.backend.call('app_update_download', {
        'url': asset['url'],
        'version': version,
        'name': asset['name'],
        'size': asset['size'],
        'digest': asset['digest'],
      });
      if (!mounted) return;
      setState(() {
        _stagedAppVersion = '${r['version'] ?? version}';
        _appUpdateAvailable = true;
        _appUpdateVersion = _stagedAppVersion;
        _appUpdateText = tr('appUpdateReadyLine', {'v': fa(_stagedAppVersion)});
      });
      _reportUpdateState();
      await _promptStagedAppUpdate(
        context,
        widget.backend,
        _stagedAppVersion!,
        widget.showError,
      );
    } catch (e) {
      if (mounted) {
        setState(() => _appUpdateText = tr('updateDownloadFailed', {'e': e}));
        widget.showError(tr('updateDownloadFailed', {'e': e}));
      }
    } finally {
      if (mounted) {
        setState(() {
          _downloadingApp = false;
          _appProgress = null;
        });
      }
    }
  }

  /// Telegram-style restart prompt after an update is ready.
  Future<void> _promptRestart() async {
    if (!mounted) return;
    final restart = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: L10n.dir,
        child: AlertDialog(
          title: Text(tr('restartTitle')),
          content: Text(tr('restartBody')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('restartLater')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(tr('restartNow')),
            ),
          ],
        ),
      ),
    );
    if (restart == true) {
      await Process.start(
        Platform.resolvedExecutable,
        const <String>[],
        mode: ProcessStartMode.detached,
      );
      exit(0);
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
      if (r['restart_required'] == true) {
        await _promptRestart();
      }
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
                if (badge) ...[
                  const SizedBox(width: 8),
                  _NewBadge(dark: t.dark),
                ],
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
    final engineModelsVersion = '${_engineInfo['engine_models_version'] ?? ''}';
    final installedEngineVersion =
        '${_engineInfo['installed_engine_version'] ?? ''}';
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
                    if (installedEngineVersion.isNotEmpty &&
                        installedEngineVersion != '$engineVersion')
                      _line(
                        tr('enginePendingLine', {
                          'v': fa(installedEngineVersion),
                        }),
                        size: 13,
                      ),
                    if (engineModelsVersion.isNotEmpty &&
                        engineModelsVersion != '$engineVersion' &&
                        engineModelsVersion != installedEngineVersion)
                      _line(
                        tr('engineModelsVersionLine', {
                          'v': fa(engineModelsVersion),
                        }),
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
                    if (_downloadingApp) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: _appProgress,
                          minHeight: 6,
                          color: t.accent,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton(
                          onPressed: (_checkingApp || _downloadingApp)
                              ? null
                              : _checkAppUpdates,
                          child: Text(tr('checkAppUpdate')),
                        ),
                        if (_stagedAppVersion != null)
                          FilledButton(
                            onPressed: _downloadingApp
                                ? null
                                : () => _promptStagedAppUpdate(
                                    context,
                                    widget.backend,
                                    _stagedAppVersion!,
                                    widget.showError,
                                  ),
                            child: Text(tr('restartNow')),
                          )
                        else if (_appUpdateAvailable && _appAsset != null)
                          FilledButton(
                            onPressed: _downloadingApp
                                ? null
                                : () => _downloadAppUpdate(
                                    _appAsset!,
                                    _appUpdateVersion ?? '',
                                  ),
                            child: Text(tr('installAppUpdate')),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _line(
                      tr('repoLine', {'repo': widget.ping['repo']}),
                      size: 12,
                    ),
                    // ---- app log ----
                    _section(tr('logSection')),
                    _line(tr('logHint'), size: 13),
                    Row(
                      children: [
                        FilledButton(
                          onPressed: () => _showLogDialog(
                            context,
                            widget.backend,
                            t,
                            widget.showError,
                          ),
                          child: Text(tr('viewLog')),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () async {
                            // Mailto with version + log tail so Mori
                            // sees exactly where it broke. Cap body
                            // length: mailto URLs break when huge.
                            var body =
                                'OCR by Mori v${widget.ping['app_version']}\n\n';
                            try {
                              final r = await widget.backend
                                  .call('get_logs', {'lines': 200});
                              body += '${r['text'] ?? ''}';
                            } catch (_) {}
                            if (body.length > 6000) {
                              body = body.substring(body.length - 6000);
                            }
                            final url = Uri(
                              scheme: 'mailto',
                              path: '${widget.ping['support_email']}',
                              queryParameters: {
                                'subject': tr('logEmailSubject'),
                                'body': body,
                              },
                            ).toString();
                            await widget.backend
                                .call('open_url', {'url': url});
                          },
                          child: Text(tr('sendLogToDev')),
                        ),
                      ],
                    ),
                    // ---- license (v0.9.7) ----
                    _section(tr('licenseSection')),
                    _LicenseSection(backend: widget.backend, tokens: t),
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


/// License status + HWID + .lic install (v0.9.7). Trial 30 days,
/// then the user emails the device code and installs the one-year
/// activation file Mori sends back. Fully offline check.
class _LicenseSection extends StatefulWidget {
  final BackendClient backend;
  final Tokens tokens;
  const _LicenseSection({required this.backend, required this.tokens});
  @override
  State<_LicenseSection> createState() => _LicenseSectionState();
}

class _LicenseSectionState extends State<_LicenseSection> {
  Map<String, dynamic> _status = {};
  String _note = '';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final r = await widget.backend.call('license_status');
      if (mounted) setState(() => _status = r);
    } catch (_) {}
  }

  String get _line {
    final days = fa(_status['days_left'] ?? 0);
    return switch ('${_status['status']}') {
      'trial' => tr('licenseTrial', {'n': days}),
      'active' => tr('licenseActive', {'n': days}),
      'grace' => tr('licenseGrace', {'n': days}),
      _ => tr('licenseExpired'),
    };
  }

  Future<void> _install() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['lic'],
      lockParentWindow: true,
    );
    final path = picked?.files.single.path;
    if (path == null) return;
    try {
      final r = await widget.backend.call('license_install', {'path': path});
      if (!mounted) return;
      setState(() {
        _status = r;
        _note = r['installed'] == true
            ? tr('licenseInstalled')
            : tr('licenseFailed');
      });
    } catch (_) {
      if (mounted) setState(() => _note = tr('licenseFailed'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final hwid = '${_status['hwid'] ?? ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_line, style: TextStyle(fontSize: 14, color: t.textBody)),
        if (_status['warning'] != null)
          Text(
            tr('licenseWarn', {'n': fa(_status['warning'])}),
            style: const TextStyle(fontSize: 13, color: Colors.orange),
          ),
        const SizedBox(height: 6),
        Text(
          tr('licenseHwid'),
          style: TextStyle(fontSize: 13, color: t.textMuted),
        ),
        Row(
          children: [
            Expanded(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SelectableText(
                  hwid,
                  style: TextStyle(fontSize: 14, color: t.textBody),
                ),
              ),
            ),
            TextButton(
              onPressed: hwid.isEmpty
                  ? null
                  : () => Clipboard.setData(ClipboardData(text: hwid)),
              child: Text(tr('copyHwid')),
            ),
          ],
        ),
        Text(
          '${tr('licenseEmailHint')} ${_status['support_email'] ?? ''}',
          style: TextStyle(fontSize: 13, color: t.textMuted),
        ),
        const SizedBox(height: 6),
        FilledButton(
          onPressed: _install,
          child: Text(tr('licenseInstall')),
        ),
        if (_note.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(_note, style: TextStyle(fontSize: 13, color: t.textBody)),
        ],
      ],
    );
  }
}

/// App log viewer (Settings «لاگ برنامه»): tail of app.log +
/// transfer.log + apply-update.log from the backend, monospace LTR
/// selectable text, refresh / copy / clear. Mori asked for a log
/// section so a failure shows exactly where it broke (2026-12-15).
Future<void> _showLogDialog(
  BuildContext context,
  BackendClient backend,
  Tokens t,
  void Function(String) showError,
) async {
  var text = '';
  var loading = true;
  var copied = false;
  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        Future<void> load() async {
          setState(() => loading = true);
          try {
            final r = await backend.call('get_logs', {'lines': 300});
            text = '${r['text'] ?? ''}';
          } catch (e) {
            text = tr('logLoadFailed', {'e': e});
          }
          if (context.mounted) setState(() => loading = false);
        }

        if (loading && text.isEmpty) {
          unawaited(load());
        }
        return Directionality(
          textDirection: L10n.dir,
          child: AlertDialog(
            title: Text(
              tr('logSection'),
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: t.textPrimary,
              ),
            ),
            content: SizedBox(
              width: 720,
              height: MediaQuery.sizeOf(context).height * 0.62,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: t.fieldBg,
                  border: Border.all(color: t.fieldBorder),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: loading
                    ? const Center(child: CircularProgressIndicator())
                    : Directionality(
                        // Log lines are timestamps/paths: always LTR.
                        textDirection: TextDirection.ltr,
                        child: SingleChildScrollView(
                          child: SelectableText(
                            text.isEmpty ? tr('logEmpty') : text,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontFamilyFallback: const [
                                'Courier New',
                                'monospace',
                              ],
                              fontSize: 12,
                              height: 1.5,
                              color: t.textBody,
                            ),
                          ),
                        ),
                      ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: loading ? null : load,
                child: Text(tr('refresh')),
              ),
              TextButton(
                onPressed: loading || text.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: text));
                        if (context.mounted) {
                          setState(() => copied = true);
                        }
                      },
                child: Text(copied ? tr('logCopied') : tr('copyLog')),
              ),
              TextButton(
                onPressed: loading
                    ? null
                    : () async {
                        try {
                          await backend.call('clear_logs');
                        } catch (e) {
                          showError(tr('logLoadFailed', {'e': e}));
                        }
                        copied = false;
                        await load();
                      },
                child: Text(tr('clearLog')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('close')),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// Blue gradient button with a lively hover: lifts, brightens and
/// deepens its shadow under the mouse (Mori: blue buttons felt dead).
/// Magnifier inside the search field: grows and tilts on hover,
/// click runs the search (same as pressing Enter).
/// Header logo with a crystal shine: on hover a diagonal light band
/// sweeps across the letters once, with a slight scale-up.
