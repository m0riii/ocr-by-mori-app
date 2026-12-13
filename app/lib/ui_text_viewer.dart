part of 'main.dart';

// Text viewer dialog — split from main.dart for v0.8.1.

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
  // Own messenger so the export snackbar renders above the dialog
  // barrier instead of dimmed on the home scaffold behind it.
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  final _exportingPages = <int>{};
  late int _currentPage;

  bool get _isPdf => widget.filePath.toLowerCase().endsWith('.pdf');

  void _showSnack(String message, {bool error = false}) {
    _messengerKey.currentState?.showSnackBar(
      SnackBar(
        content: Text(message, maxLines: 2, overflow: TextOverflow.ellipsis),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: error ? 8 : 6),
        backgroundColor: error ? Colors.red.shade800 : null,
      ),
    );
  }

  /// Export this page alone as a PDF: save dialog picks the path,
  /// backend extracts the page and writes it there.
  Future<void> _exportPagePdf(int page) async {
    if (_exportingPages.contains(page)) return;
    final base = widget.filePath.split(RegExp(r'[\\/]')).last;
    final stem = base.toLowerCase().endsWith('.pdf')
        ? base.substring(0, base.length - 4)
        : base;
    // Windows forbids these in file names; the save dialog throws
    // on them, so strip before offering the default name.
    final safeStem = stem.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final outPath = await FilePicker.platform.saveFile(
      dialogTitle: tr('exportPagePdf'),
      fileName: '$safeStem-page-$page.pdf',
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      lockParentWindow: true,
    );
    if (outPath == null || !mounted) return; // user cancelled
    setState(() => _exportingPages.add(page));
    try {
      final r = await widget.backend.call('export_page_pdf', {
        'path': widget.filePath,
        'page': page,
        'out_path': outPath,
      });
      if (!mounted) return;
      if (r['exported'] == true) {
        _showSnack(tr('pagePdfSaved', {'path': '${r['path']}'}));
      } else {
        _showSnack(
          tr('pagePdfExportFailed', {'e': '${r['error'] ?? ''}'}),
          error: true,
        );
      }
    } catch (e) {
      if (mounted) {
        _showSnack(tr('pagePdfExportFailed', {'e': e}), error: true);
      }
    } finally {
      if (mounted) setState(() => _exportingPages.remove(page));
    }
  }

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
            SizedBox(
              width: 920,
              child: _ZoomablePreview(
                key: ValueKey('large-${widget.filePath}#$page'),
                tokens: widget.tokens,
                bytes: bytes,
                page: page,
                height: 640,
              ),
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
          child: _ZoomablePreview(
            // Keyed per page: zoom resets when the page changes.
            key: ValueKey('${widget.filePath}#$page'),
            tokens: t,
            bytes: bytes,
            page: page,
            height: _previewHeight,
            onExpand: () => _showPreviewLarge(page, bytes),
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
    // Transparent scaffold + own messenger: export snackbars show
    // above the dialog instead of behind its barrier.
    return ScaffoldMessenger(
      key: _messengerKey,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Directionality(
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
                      final key = _pageKeys.putIfAbsent(
                        page,
                        () => GlobalKey(),
                      );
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
                              // Per-page export: this page alone as PDF.
                              if (_isPdf)
                                TextButton.icon(
                                  onPressed: _exportingPages.contains(page)
                                      ? null
                                      : () => _exportPagePdf(page),
                                  icon: _exportingPages.contains(page)
                                      ? const SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.picture_as_pdf_outlined,
                                          size: 15,
                                        ),
                                  label: Text(
                                    tr('exportPagePdf'),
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
                            textAlign: L10n.en
                                ? TextAlign.left
                                : TextAlign.right,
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
                  final text = widget.pages
                      .map((p) => '${p['text']}')
                      .join('\n\n');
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
        ),
      ),
    );
  }
}

/// Zoomable page preview, fixed height (scrollbar fix: item height
/// never changes). Ctrl+mouse-wheel zooms at the cursor (plain wheel
/// still scrolls the page list), +/- buttons step, double-click
/// toggles 1x/2.5x, drag pans while zoomed. Keyed per page by the
/// caller, so zoom resets when the page changes.
class _ZoomablePreview extends StatefulWidget {
  final Tokens tokens;
  final Uint8List bytes;
  final int page;
  final double height;
  final VoidCallback? onExpand;
  const _ZoomablePreview({
    super.key,
    required this.tokens,
    required this.bytes,
    required this.page,
    required this.height,
    this.onExpand,
  });
  @override
  State<_ZoomablePreview> createState() => _ZoomablePreviewState();
}

class _ZoomablePreviewState extends State<_ZoomablePreview> {
  static const _minScale = 1.0;
  static const _maxScale = 5.0;
  final _controller = TransformationController();
  double _scale = 1.0;
  Offset _doubleTapPos = Offset.zero;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTransform);
  }

  @override
  void didUpdateWidget(_ZoomablePreview old) {
    super.didUpdateWidget(old);
    if (old.page != widget.page) _reset();
  }

  @override
  void dispose() {
    _controller.removeListener(_onTransform);
    _controller.dispose();
    super.dispose();
  }

  void _onTransform() {
    final s = _controller.value.getMaxScaleOnAxis();
    if ((s - _scale).abs() > 0.001 && mounted) {
      setState(() => _scale = s);
    }
  }

  bool get _zoomed => _scale > 1.01;

  void _reset() => _controller.value = Matrix4.identity();

  /// Zoom by [factor] keeping [focal] (local coords) under cursor.
  void _zoomAt(Offset focal, double factor) {
    final target = (_scale * factor).clamp(_minScale, _maxScale);
    if (target <= _minScale + 0.001) {
      _reset();
      return;
    }
    final ratio = target / _scale;
    final m = Matrix4.identity()
      ..translateByDouble(focal.dx, focal.dy, 0, 1)
      ..scaleByDouble(ratio, ratio, 1, 1)
      ..translateByDouble(-focal.dx, -focal.dy, 0, 1);
    _controller.value = m * _controller.value;
  }

  void _zoomStep(double factor) {
    final box = context.findRenderObject() as RenderBox?;
    final size = box?.size ?? Size(600, widget.height);
    _zoomAt(Offset(size.width / 2, size.height / 2), factor);
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (!HardwareKeyboard.instance.isControlPressed) return;
    // Claim the scroll signal so the page list does not also
    // scroll; plain wheel (no Ctrl) never reaches here and keeps
    // scrolling the list as before.
    GestureBinding.instance.pointerSignalResolver.register(event, (e) {
      final dy = (e as PointerScrollEvent).scrollDelta.dy;
      if (dy == 0) return;
      _zoomAt(e.localPosition, dy < 0 ? 1.15 : 1 / 1.15);
    });
  }

  Widget _controlButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    final t = widget.tokens;
    return IconButton(
      icon: Icon(icon, size: 17),
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(5),
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      color: t.iconColor,
      disabledColor: t.textMuted.withValues(alpha: 0.4),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: widget.height,
        width: double.infinity,
        decoration: BoxDecoration(
          border: Border.all(color: t.cardBorder),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: Listener(
                onPointerSignal: _onPointerSignal,
                child: MouseRegion(
                  cursor: _zoomed
                      ? SystemMouseCursors.grab
                      : SystemMouseCursors.zoomIn,
                  child: GestureDetector(
                    onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
                    onDoubleTap: () {
                      if (_zoomed) {
                        _reset();
                      } else {
                        _zoomAt(_doubleTapPos, 2.5);
                      }
                    },
                    child: InteractiveViewer(
                      transformationController: _controller,
                      minScale: _minScale,
                      maxScale: _maxScale,
                      // Pan only while zoomed, so drags at 1x still
                      // scroll/select as before. Scale gestures off:
                      // Ctrl+wheel, buttons and double-click zoom.
                      panEnabled: _zoomed,
                      scaleEnabled: false,
                      child: SizedBox(
                        width: double.infinity,
                        height: widget.height,
                        child: Image.memory(
                          widget.bytes,
                          fit: BoxFit.contain,
                          cacheWidth: 1400,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            PositionedDirectional(
              end: 8,
              bottom: 8,
              child: Material(
                color: t.cardBg.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: t.cardBorder),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _controlButton(
                        icon: Icons.remove,
                        tooltip: tr('zoomOut'),
                        onPressed: _zoomed ? () => _zoomStep(1 / 1.3) : null,
                      ),
                      Tooltip(
                        message: tr('zoomHint'),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: _zoomed ? _reset : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 6,
                            ),
                            child: Text(
                              '${fa((_scale * 100).round())}${L10n.en ? '%' : '٪'}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: t.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      _controlButton(
                        icon: Icons.add,
                        tooltip: tr('zoomIn'),
                        onPressed: _scale < _maxScale - 0.01
                            ? () => _zoomStep(1.3)
                            : null,
                      ),
                      if (widget.onExpand != null)
                        _controlButton(
                          icon: Icons.fullscreen,
                          tooltip: tr('openLargePreview'),
                          onPressed: widget.onExpand,
                        ),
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
}

/// Settings: two separate update sections — app version (GitHub
/// releases) and Ketab OCR engine core («موتور کتاب») — plus support,
/// appearance.
