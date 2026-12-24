part of 'main.dart';

// Result card + shared widgets — split from main.dart for v0.8.1.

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
    final active = widget.selected || _expanded;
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
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          color: t.dark ? null : (widget.selected ? t.selectedBg : t.cardBg),
          gradient: t.dark
              ? LinearGradient(
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                  colors: widget.selected
                      ? t.selectedGradient
                      : t.cardGradient,
                )
              : null,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: active ? t.accent : t.cardBorder,
            width: active ? 1.5 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: t.dark
                  ? (active
                        ? const Color.fromRGBO(16, 185, 129, 0.28)
                        : const Color.fromRGBO(0, 0, 0, 0.35))
                  : Colors.black.withValues(alpha: 0.05),
              blurRadius: t.dark ? (active ? 24 : 14) : 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: widget.onSelect,
            onDoubleTap: widget.onOpen,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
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
        style: t.dark
            ? TextStyle(
                backgroundColor: t.highlightBg,
                color: const Color(0xFFF4FBF8),
                fontWeight: FontWeight.w700,
              )
            : TextStyle(backgroundColor: t.highlightBg),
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

class _ShineLogo extends StatefulWidget {
  final String asset;
  final bool dark;
  const _ShineLogo({required this.asset, this.dark = false});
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
                    child: _image(
                      color: widget.dark
                          ? const Color(0xFF34D399)
                          : const Color(0xFF7CC4FF),
                    ),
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
  final Tokens tokens;
  const _BlueButton({
    required this.label,
    required this.onTap,
    required this.tokens,
  });
  @override
  State<_BlueButton> createState() => _BlueButtonState();
}

class _BlueButtonState extends State<_BlueButton> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final enabled = widget.onTap != null;
    final hover = _hover && enabled;
    final colors = !enabled
        ? t.accentDisabledGradient
        : hover
        ? t.accentHoverGradient
        : t.accentGradient;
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
            colors: colors,
          ),
          borderRadius: BorderRadius.circular(12),
          border: t.dark
              ? Border.all(
                  color: enabled
                      ? t.accentBorder
                      : const Color.fromRGBO(167, 243, 208, 0.12),
                )
              : null,
          boxShadow: [
            BoxShadow(
              color: t.accentShadow.withValues(alpha: hover ? 0.55 : 0.35),
              blurRadius: hover ? 16 : 10,
              offset: Offset(0, hover ? 6 : 4),
            ),
            if (t.dark && enabled)
              const BoxShadow(
                color: Color.fromRGBO(190, 255, 230, 0.16),
                blurRadius: 10,
                spreadRadius: 1,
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
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    shadows: t.dark
                        ? const [
                            Shadow(
                              color: Color(0x66002218),
                              blurRadius: 8,
                              offset: Offset(0, 1),
                            ),
                          ]
                        : null,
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
  final Tokens tokens;
  final VoidCallback onRemove;
  const _FolderChip({
    required this.name,
    required this.path,
    required this.tokens,
    required this.onRemove,
  });
  @override
  State<_FolderChip> createState() => _FolderChipState();
}

class _FolderChipState extends State<_FolderChip> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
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
            colors: _hover ? t.accentHoverGradient : t.accentGradient,
          ),
          borderRadius: BorderRadius.circular(12),
          border: t.dark ? Border.all(color: t.accentBorder) : null,
          boxShadow: [
            BoxShadow(
              color: t.accentShadow.withValues(alpha: _hover ? 0.55 : 0.35),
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
      color: t.dark ? const Color(0xFF081C16) : const Color(0xFFE6EEF6),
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
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: widget.tokens.accentGradient,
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
                              ? widget.tokens.accentHoverGradient
                              : widget.tokens.accentGradient,
                        ),
                        borderRadius: BorderRadius.circular(12),
                        border: widget.tokens.dark
                            ? Border.all(color: widget.tokens.accentBorder)
                            : null,
                        boxShadow: [
                          BoxShadow(
                            color: widget.tokens.accentShadow.withValues(
                              alpha: _hover ? 0.55 : 0.35,
                            ),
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
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: widget.tokens.dark
                                    ? const Color(0xFF047857)
                                    : const Color(0xFF2563EB),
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
