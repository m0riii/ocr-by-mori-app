part of 'main.dart';

// File transfer page (v0.9): send + receive on the LAN, LocalSend
// protocol. Approved mockup: button top of home, two panels, fixed
// editable network name with a pencil, save folder at the bottom.

String _fmtSize(int bytes) {
  if (bytes < 1024) return '${fa(bytes)} B';
  if (bytes < 1024 * 1024) return '${fa((bytes / 1024).toStringAsFixed(1))} KB';
  return '${fa((bytes / 1024 / 1024).toStringAsFixed(1))} MB';
}

class _TransferDialog extends StatefulWidget {
  final BackendClient backend;
  final Tokens tokens;
  // Preloaded single PDF page (from the text viewer's «ارسال فایل»):
  // sent via localsend_send with page, backend extracts that page.
  final String? pageFilePath;
  final int? pageNumber;
  const _TransferDialog({
    required this.backend,
    required this.tokens,
    this.pageFilePath,
    this.pageNumber,
  });
  @override
  State<_TransferDialog> createState() => _TransferDialogState();
}

class _TransferDialogState extends State<_TransferDialog> {
  Tokens get t => widget.tokens;
  Map<String, dynamic> _status = {};
  List<Map<String, dynamic>> _devices = [];
  final List<String> _files = [];
  bool _searching = false;
  bool _scanning = false;
  bool _sending = false;
  double? _sendPercent;
  double? _receivePercent;
  String _message = '';
  String? _lastReceived;
  final _manualIpController = TextEditingController();
  final _scrollController = ScrollController();
  StreamSubscription<BackendEvent>? _sub;
  Timer? _discoverTimer;
  final Map<String, DateTime> _deviceSeen = {};

  @override
  void initState() {
    super.initState();
    _sub = widget.backend.events.listen(_onEvent);
    _load();
    // Continuous discovery while the dialog is open: a phone that
    // opens LocalSend later (or after a VPN toggle) must appear
    // without closing/reopening the app. Backend scan takes a few
    // seconds; _discover() guards against overlap.
    _discoverTimer = Timer.periodic(
      const Duration(seconds: 4),
      (_) => unawaited(_discover()),
    );
  }

  @override
  void dispose() {
    _discoverTimer?.cancel();
    _sub?.cancel();
    _manualIpController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onEvent(BackendEvent e) {
    if (!mounted) return;
    switch (e.name) {
      case 'transfer_send_progress':
      case 'localsend_progress':
        setState(() => _sendPercent = (e.data['percent'] as num?)?.toDouble());
      case 'transfer_receive_progress':
        setState(
          () => _receivePercent = (e.data['percent'] as num?)?.toDouble(),
        );
      case 'transfer_received':
        setState(() {
          _receivePercent = null;
          _lastReceived = '${e.data['fileName'] ?? ''}';
          _message = tr('receivedOk', {'name': _lastReceived});
        });
    }
  }

  Future<void> _load() async {
    try {
      final s = await widget.backend.call('transfer_status');
      if (mounted) setState(() => _status = s);
    } catch (_) {}
    unawaited(_discover());
  }

  Future<void> _discover() async {
    if (_scanning) return;
    _scanning = true;
    // Spinner only until first devices appear; background rescans
    // must not flicker the UI every few seconds.
    if (_devices.isEmpty) setState(() => _searching = true);
    try {
      final r = await widget.backend.call('localsend_discover', {
        'timeout': 3.5,
      });
      if (!mounted) return;
      final now = DateTime.now();
      final found = (r['devices'] as List).cast<Map<String, dynamic>>();
      setState(() {
        // Merge, never replace with an empty result: keep devices
        // seen recently, drop only ones unseen for >20 s.
        final byIp = {for (final d in _devices) '${d['ip']}': d};
        for (final d in found) {
          byIp['${d['ip']}'] = d;
          _deviceSeen['${d['ip']}'] = now;
        }
        byIp.removeWhere((ip, _) {
          final seen = _deviceSeen[ip];
          return seen == null ||
              now.difference(seen) > const Duration(seconds: 20);
        });
        _devices = byIp.values.toList()
          ..sort(
            (a, b) => '${a['alias']}'.toLowerCase().compareTo(
              '${b['alias']}'.toLowerCase(),
            ),
          );
      });
    } catch (_) {
    } finally {
      _scanning = false;
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _pickFiles() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: tr('pickFile'),
      allowMultiple: true,
    );
    if (picked == null) return;
    setState(() {
      for (final f in picked.files) {
        if (f.path != null && !_files.contains(f.path)) _files.add(f.path!);
      }
    });
  }

  bool get _hasPage => widget.pageFilePath != null && widget.pageNumber != null;
  bool get _hasPayload => _files.isNotEmpty || _hasPage;

  Future<void> _sendTo(Map<String, dynamic> device) async {
    if (!_hasPayload || _sending) return;
    setState(() {
      _sending = true;
      _sendPercent = 0;
      _message = '';
    });
    try {
      // Page mode sends the single shown page as its own PDF
      // (backend extracts it); file mode sends picked files.
      final r = _hasPage && _files.isEmpty
          ? await widget.backend.call('localsend_send', {
              'ip': device['ip'],
              'port': device['port'],
              'protocol': device['protocol'],
              'path': widget.pageFilePath,
              'page': widget.pageNumber,
            })
          : await widget.backend.call('transfer_send_files', {
              'ip': device['ip'],
              'port': device['port'],
              'protocol': device['protocol'],
              'paths': _files,
            });
      if (!mounted) return;
      setState(() {
        _message = r['sent'] == true
            ? tr('sentOk')
            : tr('sendFailed', {'e': r['error'] ?? ''});
        if (r['sent'] == true) _files.clear();
      });
    } catch (e) {
      if (mounted) setState(() => _message = tr('sendFailed', {'e': '$e'}));
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _sendPercent = null;
        });
      }
    }
  }

  /// Fallback when discovery finds nothing (VPN/firewall): send
  /// straight to a typed IP. Protocol '' lets the backend try
  /// https then http.
  Future<void> _sendToManualIp() async {
    final ip = _manualIpController.text.trim();
    final parts = ip.split('.');
    final valid =
        parts.length == 4 &&
        parts.every((x) {
          final n = int.tryParse(x);
          return n != null && n >= 0 && n <= 255;
        });
    if (!valid) {
      setState(() => _message = tr('invalidIp'));
      return;
    }
    await _sendTo({'ip': ip, 'port': 53317, 'protocol': ''});
  }

  Future<void> _editName() async {
    final controller = TextEditingController(text: '${_status['alias'] ?? ''}');
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: L10n.dir,
        child: AlertDialog(
          backgroundColor: t.dialogBg,
          title: Text(
            tr('editYourName'),
            style: TextStyle(color: t.textPrimary),
          ),
          content: TextField(
            controller: controller,
            autofocus: true,
            style: TextStyle(color: t.textPrimary),
            decoration: InputDecoration(hintText: tr('yourNameHint')),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: Text(tr('save')),
            ),
          ],
        ),
      ),
    );
    if (saved == null) return;
    final r = await widget.backend.call('set_settings', {
      'patch': {'localsend_alias': saved},
    });
    if (!mounted) return;
    setState(() => _status = {..._status, 'alias': r['localsend_alias']});
  }

  Future<void> _changeFolder() async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: tr('pickSaveFolder'),
    );
    if (path == null) return;
    await widget.backend.call('set_settings', {
      'patch': {'transfer_save_dir': path, 'transfer_save_asked': true},
    });
    if (mounted) setState(() => _status = {..._status, 'save_dir': path});
  }

  Widget _panel(String title, List<Widget> children) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: t.cardGradient,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: t.cardBorder),
        boxShadow: [BoxShadow(color: t.glassShadow, blurRadius: 16, offset: const Offset(0, 5))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: t.textPrimary,
            ),
          ),
          const SizedBox(height: 16),
          ...children,
        ],
      ),
    );
  }

  // LocalSend install QR strip (Mori 2026-12-16, approved mockup):
  // real QR codes for the official store links, decode-verified.
  // iOS: apps.apple.com/us/app/localsend/id1661733229
  // Android: play.google.com/store/apps/details?id=org.localsend.localsend_app
  Widget _qrCard(String asset, IconData icon, Color iconColor,
      String label, String store) {
    return Container(
      width: 150,
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: t.cardBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 20, color: iconColor),
              const SizedBox(width: 6),
              Text(label,
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, color: Color(0xFF2E3440))),
            ],
          ),
          const SizedBox(height: 8),
          Image.asset(asset, width: 118, height: 118, filterQuality: FilterQuality.none),
          const SizedBox(height: 6),
          Text(store,
              style: const TextStyle(fontSize: 12, color: Color(0xFF6B7A90))),
        ],
      ),
    );
  }

  Widget _localsendInstallStrip() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: t.cardGradient,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.cardBorder),
        boxShadow: [BoxShadow(color: t.glassShadow, blurRadius: 12, offset: const Offset(0, 4))],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('localsendInstallTitle'),
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: t.textPrimary)),
                const SizedBox(height: 4),
                Text(tr('localsendInstallSub'),
                    style: TextStyle(color: t.textMuted)),
              ],
            ),
          ),
          const SizedBox(width: 16),
          _qrCard('assets/qr_localsend_android.png', Icons.android,
              const Color(0xFF3DDC84), tr('androidLabel'), 'Google Play'),
          const SizedBox(width: 14),
          _qrCard('assets/qr_localsend_ios.png', Icons.apple,
              const Color(0xFF111111), tr('iphoneLabel'), 'App Store'),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final listening = _status['listening'] == true;
    final okColor = t.dark
        ? const Color(0xFFD1FAE5)
        : const Color(0xFF1E3A8A);
    return Directionality(
      textDirection: L10n.dir,
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        child: Container(
          width: 980,
          constraints: const BoxConstraints(maxHeight: 760),
          padding: const EdgeInsets.all(26),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: t.bgGradient,
            ),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: t.dark
                  ? const Color.fromRGBO(52, 211, 153, 0.25)
                  : t.cardBorder,
            ),
            boxShadow: [
              BoxShadow(
                color: t.dark
                    ? const Color.fromRGBO(16, 185, 129, 0.16)
                    : t.glassShadow,
                blurRadius: 40,
                spreadRadius: 2,
              ),
            ],
          ),
          // Explicit scrollbar with a gutter on its side (end: left
          // in RTL fa, right in LTR en) so it never sits on the
          // panels/text (Mori 2026-12-16). scrollbars:false only
          // suppresses the automatic desktop scrollbar.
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
              child: SingleChildScrollView(
                controller: _scrollController,
                padding: const EdgeInsetsDirectional.only(end: 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '⇄ ${tr('transfer')}',
                                style: TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.w900,
                                  color: t.textPrimary,
                                ),
                              ),
                              Text(
                                tr('transferSub'),
                                style: TextStyle(color: t.textMuted),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(context),
                          icon: Icon(Icons.close, color: t.iconColor),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: _panel('📤 ${tr('sendFiles')}', [
                            DropTarget(
                              onDragDone: (detail) => setState(() {
                                for (final f in detail.files) {
                                  if (!_files.contains(f.path)) {
                                    _files.add(f.path);
                                  }
                                }
                              }),
                              child: InkWell(
                                onTap: _pickFiles,
                                borderRadius: BorderRadius.circular(16),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 30,
                                    horizontal: 16,
                                  ),
                                  decoration: BoxDecoration(
                                    color: t.fieldBg,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(color: t.accent),
                                  ),
                                  child: Text(
                                    _files.isEmpty && _hasPage
                                        ? tr('sendPageLabel', {
                                            'n': fa(widget.pageNumber!),
                                            'name': widget.pageFilePath!
                                                .split(RegExp(r'[\\/]'))
                                                .last,
                                          })
                                        : _files.isEmpty
                                        ? tr('dropFilesHere')
                                        : '${tr('filesSelected', {'n': fa(_files.length)})}\n${_files.map((p) => p.split(RegExp(r'[\\/]')).last).join('، ')}',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 16,
                                      color: t.textBody,
                                      height: 1.8,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (_files.isNotEmpty)
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: TextButton(
                                  onPressed: () => setState(_files.clear),
                                  child: Text(tr('clearSelection')),
                                ),
                              ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _searching
                                        ? tr('searchingDevices')
                                        : (_devices.isEmpty
                                              ? tr('noDevicesFound')
                                              : ''),
                                    style: TextStyle(color: t.textMuted),
                                  ),
                                ),
                                if (_searching)
                                  const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.5,
                                    ),
                                  ),
                                TextButton(
                                  onPressed: _searching ? null : _discover,
                                  child: Text(tr('refresh')),
                                ),
                              ],
                            ),
                            for (final d in _devices)
                              Container(
                                margin: const EdgeInsets.only(top: 10),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: t.fieldBg,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: t.fieldBorder),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${d['deviceType'] == 'mobile' ? '📱' : '💻'} ${d['alias']}',
                                        style: TextStyle(
                                          fontSize: 17,
                                          color: t.textPrimary,
                                        ),
                                      ),
                                    ),
                                    _BlueButton(
                                      label: tr('sendTo'),
                                      tokens: t,
                                      onTap: !_hasPayload || _sending
                                          ? null
                                          : () => unawaited(_sendTo(d)),
                                    ),
                                  ],
                                ),
                              ),
                            const SizedBox(height: 14),
                            Text(
                              tr('manualIpHint'),
                              style: TextStyle(color: t.textMuted),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: Directionality(
                                    textDirection: TextDirection.ltr,
                                    child: TextField(
                                      controller: _manualIpController,
                                      keyboardType: TextInputType.number,
                                      style: TextStyle(color: t.textPrimary),
                                      decoration: InputDecoration(
                                        hintText: tr('manualIpPlaceholder'),
                                        isDense: true,
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                      ),
                                      onSubmitted: (_) =>
                                          unawaited(_sendToManualIp()),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                _BlueButton(
                                  label: tr('sendTo'),
                                  tokens: t,
                                  onTap: !_hasPayload || _sending
                                      ? null
                                      : () => unawaited(_sendToManualIp()),
                                ),
                              ],
                            ),
                            if (_sendPercent != null) ...[
                              const SizedBox(height: 14),
                              LinearProgressIndicator(
                                value: (_sendPercent! / 100).clamp(0, 1),
                                minHeight: 8,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                tr('sendingPct', {
                                  'n': fa(_sendPercent!.toStringAsFixed(1)),
                                }),
                                style: TextStyle(color: t.textBody),
                              ),
                            ],
                          ]),
                        ),
                        const SizedBox(width: 20),
                        Expanded(
                          child: _panel('📥 ${tr('receiveFiles')}', [
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: listening
                                    ? (t.dark
                                          ? const Color.fromRGBO(16, 185, 129, 0.18)
                                          : const Color(0xFFDCEBFF))
                                    : const Color(0xFFFEE2E2),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    listening
                                        ? '🟢 ${tr('readyToReceive')}'
                                        : '🔴 ${tr('receiverOff')}',
                                    style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w700,
                                      color: okColor,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          tr('yourNetworkName', {
                                            'name': _status['alias'] ?? '…',
                                          }),
                                          style: TextStyle(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w800,
                                            color: okColor,
                                          ),
                                        ),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: _editName,
                                        icon: const Text('✏️'),
                                        label: Text(tr('editName')),
                                      ),
                                    ],
                                  ),
                                  // All PC IPs (LAN + VPN), like the
                                  // LocalSend phone app list.
                                  if ((_status['interfaces'] as List?)
                                          ?.isNotEmpty ==
                                      true) ...[
                                    const SizedBox(height: 10),
                                    Text(
                                      tr('yourNetworks'),
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: okColor,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    for (final iface
                                        in (_status['interfaces'] as List)
                                            .cast<Map<String, dynamic>>())
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Row(
                                          children: [
                                            Text(
                                              iface['kind'] == 'lan'
                                                  ? '🟢'
                                                  : '⚪',
                                            ),
                                            const SizedBox(width: 6),
                                            Directionality(
                                              textDirection: TextDirection.ltr,
                                              child: Text(
                                                '${iface['ip']}',
                                                style: TextStyle(
                                                  color: const Color(
                                                    0xFF166534,
                                                  ),
                                                  fontWeight:
                                                      iface['kind'] == 'lan'
                                                      ? FontWeight.w800
                                                      : FontWeight.normal,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              tr(
                                                iface['kind'] == 'lan'
                                                    ? 'lanNetwork'
                                                    : iface['kind'] == 'vpn'
                                                    ? 'vpnNetwork'
                                                    : 'otherNetwork',
                                              ),
                                              style: TextStyle(
                                                color: okColor,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ] else if ((_status['ips'] as List?)
                                          ?.isNotEmpty ==
                                      true) ...[
                                    const SizedBox(height: 6),
                                    Directionality(
                                      textDirection: TextDirection.ltr,
                                      child: Text(
                                        tr('yourIp', {
                                          'ip': (_status['ips'] as List).join(
                                            '  ',
                                          ),
                                        }),
                                        style: TextStyle(
                                          color: okColor,
                                        ),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  Text(
                                    tr('askBeforeReceive'),
                                    style: TextStyle(
                                      color: okColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_receivePercent != null) ...[
                              const SizedBox(height: 14),
                              LinearProgressIndicator(
                                value: (_receivePercent! / 100).clamp(0, 1),
                                minHeight: 8,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                tr('receivingPct', {
                                  'n': fa(_receivePercent!.toStringAsFixed(1)),
                                }),
                                style: TextStyle(color: t.textBody),
                              ),
                            ],
                            if (_lastReceived != null) ...[
                              const SizedBox(height: 14),
                              Text(
                                '✅ ${tr('lastReceived', {'name': _lastReceived})}',
                                style: TextStyle(color: t.textBody),
                              ),
                            ],
                          ]),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    _localsendInstallStrip(),
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: t.cardBg,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: t.cardBorder),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '📁 ${tr('saveFolderLine')}',
                                  style: TextStyle(
                                    fontSize: 16,
                                    color: t.textPrimary,
                                  ),
                                ),
                                Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: Text(
                                    '${_status['save_dir'] ?? '…'}',
                                    style: TextStyle(color: t.textMuted),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          OutlinedButton(
                            onPressed: _changeFolder,
                            child: Text(tr('changeFolder')),
                          ),
                        ],
                      ),
                    ),
                    if (_message.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      // Full error text, selectable for reporting —
                      // never truncated (Mori 2026-12-15).
                      SelectableText(
                        _message,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: t.textPrimary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Incoming-file dialog (first receive also asks where to save).
Future<void> _showTransferRequest(
  BuildContext context,
  BackendClient backend,
  Tokens t,
  Map<String, dynamic> data,
) async {
  final sender = (data['sender'] as Map?)?.cast<String, dynamic>() ?? {};
  final files = (data['files'] as List? ?? []).cast<Map<String, dynamic>>();
  var saveDir = '${data['save_dir'] ?? ''}';
  final askSaveDir = data['ask_save_dir'] == true;
  var remember = true;
  final totalSize = files.fold<int>(
    0,
    (sum, f) => sum + ((f['size'] as num?)?.toInt() ?? 0),
  );

  final decision = await showDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => Directionality(
        textDirection: L10n.dir,
        child: AlertDialog(
          backgroundColor: t.dialogBg,
          title: Text(
            '📥 ${tr('incomingTitle')}',
            style: TextStyle(color: t.textPrimary),
          ),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('incomingFrom', {'name': sender['alias'] ?? ''}),
                  style: TextStyle(fontSize: 17, color: t.textPrimary),
                ),
                const SizedBox(height: 10),
                for (final f in files)
                  Text(
                    '${f['fileName']}  (${_fmtSize((f['size'] as num?)?.toInt() ?? 0)})',
                    style: TextStyle(color: t.textBody),
                  ),
                if (files.length > 1)
                  Text(
                    _fmtSize(totalSize),
                    style: TextStyle(color: t.textMuted),
                  ),
                if (askSaveDir) ...[
                  const SizedBox(height: 18),
                  Text(
                    tr('whereSave'),
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: t.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: t.fieldBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: const Color(0xFFF59E0B),
                        width: 2,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              saveDir,
                              style: TextStyle(color: t.textBody),
                            ),
                          ),
                        ),
                        OutlinedButton(
                          onPressed: () async {
                            final path = await FilePicker.platform
                                .getDirectoryPath(
                                  dialogTitle: tr('pickSaveFolder'),
                                );
                            if (path != null) {
                              setLocal(() => saveDir = path);
                            }
                          },
                          child: Text(tr('pickOtherFolder')),
                        ),
                      ],
                    ),
                  ),
                  CheckboxListTile(
                    value: remember,
                    onChanged: (v) => setLocal(() => remember = v ?? true),
                    title: Text(
                      tr('alwaysSaveHere'),
                      style: TextStyle(color: t.textBody),
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, {'accept': false}),
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFFDC2626),
              ),
              child: Text('✖ ${tr('reject')}'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, {
                'accept': true,
                'save_dir': saveDir,
                'remember': askSaveDir && remember,
              }),
              child: Text('✅ ${tr('acceptSave')}'),
            ),
          ],
        ),
      ),
    ),
  );
  await backend.call('transfer_decide', {
    'request_id': data['request_id'],
    'accept': decision?['accept'] == true,
    'save_dir': decision?['save_dir'] ?? saveDir,
    'remember': decision?['remember'] == true,
  });
}
