part of 'main.dart';

// Text viewer dialog — split from main.dart for v0.8.1.

/// Top-level so Flutter's compute() can decode a large page preview
/// on a background isolate without janking the UI thread (v1.0.2).
Uint8List _decodeBase64Bytes(String b64) => base64Decode(b64);

class _TextViewerDialog extends StatefulWidget {
  final Tokens tokens;
  final BackendClient backend;
  final int fileId;
  final String filePath;
  final String title;
  final List<Map<String, dynamic>> pages;
  final int initialPage;
  final String query;
  final ValueChanged<int> onOpenFile;
  final ValueChanged<int>? onSendFile;
  final bool layoutMode;
  const _TextViewerDialog({
    required this.tokens,
    required this.backend,
    required this.fileId,
    required this.filePath,
    required this.title,
    required this.pages,
    required this.initialPage,
    required this.query,
    required this.onOpenFile,
    this.onSendFile,
    this.layoutMode = false,
  });
  @override
  State<_TextViewerDialog> createState() => _TextViewerDialogState();
}

class _TextViewerDialogState extends State<_TextViewerDialog> {
  // Fixed final size from the start (980 wide, 500 preview): Mori
  // 2026-12-15 — the dialog used to open small (680) and grow on
  // zoom, which felt unstable («حس ناامنی بده»). Zoom now happens
  // only inside the preview; the dialog never resizes.
  final _pageKeys = <int, GlobalKey>{};
  final _listKey = GlobalKey();
  final _scrollController = ScrollController();
  bool _copyFlash = false; // copy button briefly shows the green check
  // App-level preview cache (survives dialog close/reopen, so a
  // reopened viewer shows previews instantly) + in-flight dedupe.
  // v1.0.2: true LRU eviction — inserting past the cap drops the
  // least-recently-used key instead of clearing the whole cache.
  static final _previewCache = <String, Uint8List>{};
  static const int _previewCacheMax = 60;
  static final _previewInFlight = <String, Future<Uint8List?>>{};

  static Uint8List? _previewCacheGet(String key) {
    final value = _previewCache.remove(key);
    if (value != null) _previewCache[key] = value; // mark most recent
    return value;
  }

  static void _previewCachePut(String key, Uint8List bytes) {
    _previewCache.remove(key);
    _previewCache[key] = bytes;
    while (_previewCache.length > _previewCacheMax) {
      _previewCache.remove(_previewCache.keys.first);
    }
  }
  // Own messenger so the export snackbar renders above the dialog
  // barrier instead of dimmed on the home scaffold behind it.
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  final _exportingPages = <int>{};
  late int _currentPage;
  late bool _layoutMode;
  // Mutable copy: lazy layout backfill fills pages in as the
  // backend returns them (pre-v0.9.7 indexes have layout=null).
  late final List<Map<String, dynamic>> _pages;
  final _layoutLoading = <int>{};
  final _layoutFailed = <int>{};

  bool get _isPdf => widget.filePath.toLowerCase().endsWith('.pdf');
  bool get _isExcel => isExcelPath(widget.filePath);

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

  // Memoized per page: a fresh Future on every build made
  // FutureBuilder drop back to waiting, unmounting the preview and
  // resetting its zoom state on any parent rebuild.
  final _previewFutures = <int, Future<Uint8List?>>{};
  // Neighbor previews wait until the target page is shown, so the
  // serialized backend renders the page Mori asked for first
  // instead of every page built while seeking to it.
  final _targetShown = Completer<void>();
  // v1.0.2: high-res page cache capped at 15 pages with LRU eviction.
  final _hiRes = <int, Uint8List>{};
  static const int _hiResMax = 15;
  final _hiResInFlight = <int>{};

  void _hiResPut(int page, Uint8List bytes) {
    _hiRes.remove(page);
    _hiRes[page] = bytes;
    while (_hiRes.length > _hiResMax) {
      _hiRes.remove(_hiRes.keys.first);
    }
  }

  void _upgradePreview(int page) {
    if (_hiRes.containsKey(page) || !_hiResInFlight.add(page)) return;
    widget.backend
        .call('page_preview', {
          'path': widget.filePath,
          'page': page,
          'width': 1600,
        })
        .timeout(const Duration(seconds: 20))
        .then((r) async {
          final b64 = r['image_base64'] as String?;
          if (b64 != null && b64.isNotEmpty) {
            final bytes = await compute(_decodeBase64Bytes, b64);
            if (mounted) setState(() => _hiResPut(page, bytes));
          }
        })
        .catchError((_) {})
        .whenComplete(() => _hiResInFlight.remove(page));
  }

  Future<Uint8List?> _previewFor(int page) {
    return _previewFutures.putIfAbsent(page, () async {
      if (page != widget.initialPage) {
        await _targetShown.future;
        final dist = (page - widget.initialPage).abs();
        if (dist > 1) {
          await Future<void>.delayed(
            Duration(milliseconds: (dist * 120).clamp(0, 900)),
          );
        }
        if (!mounted) return null;
      }
      final key = '${widget.filePath}#$page';
      final cached = _previewCacheGet(key);
      if (cached != null) return cached;
      final bytes = await _previewInFlight.putIfAbsent(key, () async {
        try {
          final r = await widget.backend
              .call('page_preview', {'path': widget.filePath, 'page': page})
              .timeout(const Duration(seconds: 20));
          final b64 = r['image_base64'] as String?;
          if (b64 == null || b64.isEmpty) return null;
          // Decode off the main isolate: large scanned pages no
          // longer block scrolling and animations.
          final bytes = await compute(_decodeBase64Bytes, b64);
          _previewCachePut(key, bytes);
          return bytes;
        } catch (_) {
          return null; // best-effort; retry placeholder shown
        } finally {
          _previewInFlight.remove(key);
        }
      });
      // Failed: forget the future so the retry tap refetches.
      if (bytes == null) _previewFutures.remove(page);
      if (page == widget.initialPage && !_targetShown.isCompleted) {
        _targetShown.complete();
      }
      return bytes;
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
              width: 980,
              child: _ZoomablePreview(
                key: ValueKey('large-${widget.filePath}#$page'),
                tokens: widget.tokens,
                bytes: bytes,
                page: page,
                height: 720,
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

  // Fixed preview height (the old fully-zoomed height):
  // placeholder and loaded image occupy the exact same space, so
  // item heights never jump while scrolling or zooming.
  static const _previewHeight = 500.0;

  Widget _pagePreview(int page) {
    final t = widget.tokens;
    return FutureBuilder<Uint8List?>(
      future: _previewFor(page),
      builder: (ctx, snap) {
        // Show the image whenever we have it, even if a rebuild put
        // the snapshot back to waiting — unmounting here would
        // dispose the preview and reset its zoom.
        if (!snap.hasData && snap.connectionState != ConnectionState.done) {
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
        final bytes = _hiRes[page] ?? snap.data;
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
            onExpand: () {
              _upgradePreview(page);
              _showPreviewLarge(page, bytes);
            },
            onZoomChanged: (scale) {
              if (scale > 1.4) _upgradePreview(page);
            },
          ),
        );
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _currentPage = widget.initialPage;
    _layoutMode = widget.layoutMode;
    _pages = widget.pages.map((p) => Map<String, dynamic>.from(p)).toList();
    _scrollController.addListener(_trackVisiblePage);
    Future<void>.delayed(const Duration(seconds: 6), () {
      if (!_targetShown.isCompleted) _targetShown.complete();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _seekInitialPage(0);
      _ensureLayout(_currentPage);
    });
  }

  /// Ask the backend for this page's layout when missing.
  /// Pre-v0.9.7 indexes store no layout and scans have no embedded
  /// text, so the backend re-runs OCR on this one page and caches
  /// it; until it returns, the sheet area shows a loading state
  /// instead of silently identical plain text.
  void _ensureLayout(int page, {bool retry = false}) {
    if (!_layoutMode || _layoutLoading.contains(page)) return;
    if (_layoutFailed.contains(page) && !retry) return;
    final idx = _pages.indexWhere((p) => (p['page'] as num).toInt() == page);
    if (idx < 0 || _pages[idx]['layout'] is Map) return;
    _layoutFailed.remove(page);
    setState(() => _layoutLoading.add(page));
    widget.backend
        .call('ensure_page_layout', {'file_id': widget.fileId, 'page': page})
        .then((r) {
          if (!mounted) return;
          setState(() {
            _layoutLoading.remove(page);
            if (r['layout'] is Map) {
              _pages[idx]['layout'] = r['layout'];
            } else {
              _layoutFailed.add(page);
            }
          });
        })
        .catchError((_) {
          if (!mounted) return;
          setState(() {
            _layoutLoading.remove(page);
            _layoutFailed.add(page);
          });
        });
  }

  /// ListView.builder only builds pages near the viewport, so a far
  /// initial page (e.g. search hit on page 101) has no context and
  /// ensureVisible silently does nothing. Seek iteratively: measure
  /// built page heights, jump by the estimated distance to the
  /// target, repeat until the target is built, then align it.
  void _seekInitialPage(int attempt) {
    if (!mounted || attempt > 40) return;
    final targetCtx = _pageKeys[widget.initialPage]?.currentContext;
    if (targetCtx != null) {
      Scrollable.ensureVisible(
        targetCtx,
        alignment: 0.02,
        duration: Duration.zero,
      );
      // One verification pass: if layout shifted, align again.
      if (attempt < 40) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final ctx = _pageKeys[widget.initialPage]?.currentContext;
          final listCtx = _listKey.currentContext;
          if (ctx == null || listCtx == null) return;
          final box = ctx.findRenderObject() as RenderBox?;
          final listBox = listCtx.findRenderObject() as RenderBox?;
          if (box == null || listBox == null) return;
          final dy =
              box.localToGlobal(Offset.zero).dy -
              listBox.localToGlobal(Offset.zero).dy;
          if (dy.abs() > 120) {
            Scrollable.ensureVisible(
              ctx,
              alignment: 0.02,
              duration: Duration.zero,
            );
          }
        });
      }
      return;
    }
    if (!_scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _seekInitialPage(attempt + 1),
      );
      return;
    }
    final targetIdx = _pages.indexWhere(
      (p) => (p['page'] as num).toInt() == widget.initialPage,
    );
    if (targetIdx <= 0) return;
    // Built page indices + average built height.
    var minBuilt = 1 << 30;
    var maxBuilt = -1;
    var heightSum = 0.0;
    var heightCount = 0;
    for (var i = 0; i < _pages.length; i++) {
      final page = (_pages[i]['page'] as num).toInt();
      final ctx = _pageKeys[page]?.currentContext;
      if (ctx == null) continue;
      if (i < minBuilt) minBuilt = i;
      if (i > maxBuilt) maxBuilt = i;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        heightSum += box.size.height;
        heightCount++;
      }
    }
    if (maxBuilt < 0 || heightCount == 0) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _seekInitialPage(attempt + 1),
      );
      return;
    }
    final avg = heightSum / heightCount;
    final pos = _scrollController.position;
    double next;
    if (targetIdx > maxBuilt) {
      next = pos.pixels + (targetIdx - maxBuilt) * avg;
    } else if (targetIdx < minBuilt) {
      next = pos.pixels - (minBuilt - targetIdx) * avg;
    } else {
      // Inside built range but context missing (shouldn't happen):
      // nudge and retry.
      next = pos.pixels + avg;
    }
    _scrollController.jumpTo(next.clamp(0.0, pos.maxScrollExtent));
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _seekInitialPage(attempt + 1),
    );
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
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _ensureLayout(best!),
      );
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
              width: 980,
              // Tall enough that several lines of OCR text below the
              // preview stay readable without scrolling first
              // (Mori); capped to the window on short screens.
              height: ((MediaQuery.sizeOf(context).height * 0.84) - 120).clamp(
                600.0,
                760.0,
              ),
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
                    scrollCacheExtent: const ScrollCacheExtent.pixels(2000),
                    // Gutter so text never sits under the thumb.
                    padding: const EdgeInsetsDirectional.only(end: 18),
                    itemCount: _pages.length,
                    itemBuilder: (ctx, i) {
                      final p = _pages[i];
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
                                (p['label'] as String?)?.isNotEmpty == true
                                    ? tr('sheet', {'name': p['label']})
                                    : tr('page', {'n': fa(page)}),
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
                          // Excel sheets have no page image; the
                          // sheet text itself is the preview.
                          if (!_isExcel) ...[
                            _pagePreview(page),
                            const SizedBox(height: 10),
                          ],
                          Padding(
                            padding: const EdgeInsets.only(bottom: 18),
                            child: _layoutMode && p['layout'] is Map
                                ? _LayoutSheet(
                                    tokens: t,
                                    layout: (p['layout'] as Map)
                                        .cast<String, dynamic>(),
                                    terms: _terms,
                                  )
                                : _layoutMode && _layoutLoading.contains(page)
                                ? Container(
                                    height: 220,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      border: Border.all(
                                        color: const Color(0xFFD5D9E0),
                                      ),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const CircularProgressIndicator(),
                                        const SizedBox(height: 12),
                                        Text(
                                          tr('layoutLoading'),
                                          style: const TextStyle(
                                            color: Color(0xFF202124),
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                : _layoutMode && _layoutFailed.contains(page)
                                ? Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              tr('layoutUnavailable'),
                                              style: TextStyle(
                                                color: t.textMuted,
                                              ),
                                            ),
                                          ),
                                          TextButton(
                                            onPressed: () =>
                                                _ensureLayout(page, retry: true),
                                            child: Text(tr('retry')),
                                          ),
                                        ],
                                      ),
                                      SelectableText.rich(
                                        _pageText('${p['text']}'),
                                        textAlign: L10n.en
                                            ? TextAlign.left
                                            : TextAlign.right,
                                        textDirection: L10n.dir,
                                      ),
                                    ],
                                  )
                                : SelectableText.rich(
                                    _pageText('${p['text']}'),
                                    textAlign: L10n.en
                                        ? TextAlign.left
                                        : TextAlign.right,
                                    textDirection: L10n.dir,
                                  ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
            actions: [
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: true,
                    label: Text(tr('layoutView')),
                  ),
                  ButtonSegment(
                    value: false,
                    label: Text(tr('plainView')),
                  ),
                ],
                selected: {_layoutMode},
                onSelectionChanged: (sel) {
                  setState(() => _layoutMode = sel.first);
                  if (sel.first) _ensureLayout(_currentPage);
                  unawaited(
                    widget.backend.call('set_settings', {
                      'patch': {
                        'text_view_mode_v2': sel.first ? 'layout' : 'plain',
                      },
                    }).catchError((_) => <String, dynamic>{}),
                  );
                },
              ),
              TextButton(
                onPressed: () {
                  _trackVisiblePage();
                  widget.onOpenFile(_currentPage);
                },
                child: Text(tr('openFile')),
              ),
              if (_isPdf && widget.onSendFile != null)
                TextButton.icon(
                  onPressed: () {
                    _trackVisiblePage();
                    widget.onSendFile!(_currentPage);
                  },
                  icon: const Icon(Icons.send_outlined, size: 16),
                  label: Text(tr('sendFile')),
                ),
              TextButton(
                onPressed: () async {
                  final text = _pages
                      .map((p) => '${p['text']}')
                      .join('\n\n');
                  await Clipboard.setData(ClipboardData(text: text));
                  if (!mounted) return;
                  setState(() => _copyFlash = true);
                  Timer(const Duration(milliseconds: 1600), () {
                    if (mounted) setState(() => _copyFlash = false);
                  });
                },
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 320),
                  switchInCurve: _springEase,
                  switchOutCurve: _appleEase,
                  transitionBuilder: (child, anim) => ScaleTransition(
                    scale: anim,
                    child: FadeTransition(opacity: anim, child: child),
                  ),
                  child: Text(
                    _copyFlash ? tr('textCopied') : tr('copyText'),
                    key: ValueKey(_copyFlash),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _copyFlash
                        ? const TextStyle(
                            color: Color(0xFF1E9D70),
                            fontWeight: FontWeight.w800,
                          )
                        : null,
                  ),
                ),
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


/// Layout-preserving sheet (v0.9.7): ONE CustomPaint for the whole
/// page (never a widget per word — that hangs on dense pages).
/// Items are normalized word boxes; text sits in its original
/// place. Table lines/logo are not in the data, so this is a clean
/// sheet, not a photocopy. Search terms get a highlight rect.
class _LayoutSheet extends StatelessWidget {
  final Tokens tokens;
  final Map<String, dynamic> layout;
  final List<String> terms;
  const _LayoutSheet({
    required this.tokens,
    required this.layout,
    required this.terms,
  });

  @override
  Widget build(BuildContext context) {
    final items = (layout['items'] as List?) ?? const [];
    if (items.isEmpty) return const SizedBox.shrink();
    final aspect = (layout['aspect'] as num?)?.toDouble() ?? 0.707;
    return Container(
      decoration: BoxDecoration(
        // Always a white sheet like the approved mockup, even in
        // dark theme, so the page reads like paper.
        color: Colors.white,
        border: Border.all(color: const Color(0xFFD5D9E0)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: AspectRatio(
        aspectRatio: aspect.clamp(0.3, 3.0),
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _LayoutPainter(
              items: items,
              terms: terms,
              textColor: const Color(0xFF202124),
              highlight: const Color(0xFFF2DFA7),
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _LayoutPainter extends CustomPainter {
  final List<dynamic> items;
  final List<String> terms;
  final Color textColor;
  final Color highlight;
  const _LayoutPainter({
    required this.items,
    required this.terms,
    required this.textColor,
    required this.highlight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final hlPaint = Paint()..color = highlight;
    for (final raw in items.take(2500)) {
      if (raw is! List || raw.length < 5) continue;
      final x = (raw[0] as num).toDouble() * size.width;
      final y = (raw[1] as num).toDouble() * size.height;
      final w = (raw[2] as num).toDouble() * size.width;
      final h = (raw[3] as num).toDouble() * size.height;
      final text = '${raw[4]}';
      if (w <= 1 || h <= 1 || text.isEmpty) continue;
      if (terms.any((t) => t.isNotEmpty && text.contains(t))) {
        canvas.drawRect(Rect.fromLTWH(x, y, w, h), hlPaint);
      }
      // Fit font to the box by measured size (no 5px floor: on a
      // dense voucher that floor made neighbours overlap), then
      // anchor the RIGHT edge to the box right edge — painting RTL
      // text at the box left edge shifted every word right.
      var fontSize = (h * 0.9).clamp(3.0, 42.0);
      TextPainter? painter;
      for (var attempt = 0; attempt < 4; attempt++) {
        painter = TextPainter(
          text: TextSpan(
            text: text,
            style: TextStyle(
              fontFamily: 'Vazirmatn',
              fontSize: fontSize,
              color: textColor,
              height: 1.0,
            ),
          ),
          textDirection: TextDirection.rtl,
          textAlign: TextAlign.right,
          maxLines: 1,
        )..layout();
        final scaleW = painter.width > 0 ? (w * 1.02) / painter.width : 1.0;
        final scaleH = painter.height > 0 ? h / painter.height : 1.0;
        final scale = scaleW < scaleH ? scaleW : scaleH;
        if (scale >= 0.995 || fontSize <= 3.1) break;
        fontSize *= scale.clamp(0.3, 0.99);
      }
      if (painter != null) {
        painter.paint(
          canvas,
          Offset(x + w - painter.width, y + (h - painter.height) / 2),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_LayoutPainter old) =>
      old.items != items || old.terms != terms;
}

/// Zoomable page preview, fixed height (scrollbar fix: item height
/// never changes). Ctrl+mouse-wheel zooms at the cursor (plain wheel
/// still scrolls the page list), +/- buttons step, double-click
/// toggles 1x/2.5x, drag pans while zoomed. Keyed per page by the
/// caller, so zoom resets when the page changes.
///
/// Pan/zoom are hand-rolled on a plain Transform instead of
/// InteractiveViewer: its scale-gesture arena against the page
/// ListView, boundary clamping and end-of-drag inertia could snap
/// the image back to its initial position mid-drag (Mori's bug).
/// Here a pan recognizer (only while zoomed) moves the transform
/// directly, clamped to the box, with no inertia.
class _ZoomablePreview extends StatefulWidget {
  final Tokens tokens;
  final Uint8List bytes;
  final int page;
  final double height;
  final VoidCallback? onExpand;

  /// Reports zoom scale (hi-res upgrade trigger only; the box
  /// size itself never changes).
  final ValueChanged<double>? onZoomChanged;
  const _ZoomablePreview({
    super.key,
    required this.tokens,
    required this.bytes,
    required this.page,
    required this.height,
    this.onExpand,
    this.onZoomChanged,
  });
  @override
  State<_ZoomablePreview> createState() => _ZoomablePreviewState();
}

class _ZoomablePreviewState extends State<_ZoomablePreview>
    with AutomaticKeepAliveClientMixin {
  static const _minScale = 1.0;
  static const _maxScale = 5.0;
  final _controller = TransformationController();
  double _scale = 1.0;
  Offset _doubleTapPos = Offset.zero;

  // Keep a zoomed preview alive when the page list scrolls it out
  // of the cache extent, so scrolling back doesn't reset the zoom.
  @override
  bool get wantKeepAlive => _zoomed;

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
    // Rebuild on every transform change: the plain Transform below
    // reads the controller in build (no InteractiveViewer listening
    // for us), and pan moves translation without changing scale.
    final s = _controller.value.getMaxScaleOnAxis();
    final wasZoomed = _zoomed;
    _scale = s;
    widget.onZoomChanged?.call(s);
    if (wasZoomed != _zoomed) updateKeepAlive();
    if (mounted) setState(() {});
  }

  bool get _zoomed => _scale > 1.01;

  void _reset() => _controller.value = Matrix4.identity();

  /// Clamp translation so the visible scene never leaves the box:
  /// at scale s the translation must stay in [size - s*size, 0] per
  /// axis. Applied on zoom too, so the first pan never snaps.
  Matrix4 _clamped(Matrix4 m) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return m;
    final s = m.getMaxScaleOnAxis();
    final t = m.getTranslation();
    final size = box.size;
    final dx = t.x.clamp(size.width - s * size.width, 0.0);
    final dy = t.y.clamp(size.height - s * size.height, 0.0);
    if (dx == t.x && dy == t.y) return m;
    return m.clone()
      ..storage[12] = dx
      ..storage[13] = dy;
  }

  /// Drag pan while zoomed: move the transform by the pointer
  /// delta, clamped. No inertia, so release leaves it in place.
  void _onPanUpdate(DragUpdateDetails details) {
    final m = _controller.value.clone();
    final t = m.getTranslation();
    m.storage[12] = t.x + details.delta.dx;
    m.storage[13] = t.y + details.delta.dy;
    _controller.value = _clamped(m);
  }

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
    _controller.value = _clamped(m * _controller.value);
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
    super.build(context); // AutomaticKeepAliveClientMixin
    final t = widget.tokens;
    final boxHeight = widget.height;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: boxHeight,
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
                    // Pan only while zoomed, so drags at 1x still
                    // scroll the page list as before. The pan
                    // recognizer is innermost, so it wins the arena
                    // against the list's vertical-drag recognizer.
                    onPanUpdate: _zoomed ? _onPanUpdate : null,
                    child: ClipRect(
                      child: Transform(
                        transform: _controller.value,
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                          width: double.infinity,
                          height: boxHeight,
                          child: Image.memory(
                            widget.bytes,
                            // Contain: page starts small/whole like
                            // before; zoom scales it to the edges.
                            fit: BoxFit.contain,
                            alignment: Alignment.center,
                            cacheWidth: 1400,
                          ),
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
                color: t.floatingBg,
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
