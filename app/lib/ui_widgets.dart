part of 'main.dart';

// Motion (m&mac spirit): Apple-like easing + soft spring, used by the
// existing hover/selection animations and the card entrance below.
// Layout, sizes and colors are untouched — effects only.
const Curve _appleEase = Cubic(0.22, 1, 0.36, 1);
const Curve _springEase = Cubic(0.34, 1.35, 0.64, 1);

/// Card/list entrance: staggered fade + rise with a soft spring.
/// Transform/opacity only, so nothing reflows and text cannot spill
/// out of its frame.
class _RiseIn extends StatelessWidget {
  final int index;
  final Widget child;
  const _RiseIn({required this.index, required this.child});

  @override
  Widget build(BuildContext context) {
    final delay = (index % 8) * 45;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 430 + delay),
      curve: _springEase,
      builder: (context, v, child) => Opacity(
        opacity: v.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - v.clamp(0.0, 1.0))),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Number that rolls/counts to its new value (percent, counts).
class _RollingNumber extends StatelessWidget {
  final int value;
  final TextStyle style;
  final String suffix;
  const _RollingNumber({
    required this.value,
    required this.style,
    this.suffix = '',
  });

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<int>(
      tween: IntTween(begin: 0, end: value),
      duration: const Duration(milliseconds: 650),
      curve: _appleEase,
      builder: (context, v, _) => Text(
        '${fa(v)}$suffix',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
  }
}

// Result card + shared widgets — split from main.dart for v0.8.1.

/// Frosted liquid-glass card used across the home screen in both
/// themes: translucent gradient fill, 1px border, soft shadow and a
/// crisp specular highlight line along the top edge (v1.0.2).
class _GlassCard extends StatelessWidget {
  final Tokens tokens;
  final Widget child;
  final double radius;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;
  final double? blur;
  const _GlassCard({
    required this.tokens,
    required this.child,
    this.radius = 16,
    this.selected = false,
    this.onTap,
    this.onDoubleTap,
    this.padding,
    this.width,
    this.height,
    this.blur,
  });

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final shape = BorderRadius.circular(radius);
    Widget inner = Padding(
      padding: padding ?? EdgeInsets.zero,
      child: child,
    );
    inner = ClipRRect(
      borderRadius: shape,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          inner,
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
    );
    final card = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: selected ? t.selectedGradient : t.cardGradient,
        ),
        borderRadius: shape,
        border: Border.all(
          color: selected ? t.accent : t.cardBorder,
          width: selected ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: t.dark
                ? (selected
                      ? const Color.fromRGBO(16, 185, 129, 0.26)
                      : const Color.fromRGBO(0, 0, 0, 0.35))
                : (selected
                      ? const Color.fromRGBO(37, 99, 235, 0.22)
                      : t.glassShadow),
            blurRadius: selected ? 22 : (t.dark ? 14 : 18),
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: shape,
        child: onTap == null && onDoubleTap == null
            ? inner
            : InkWell(
                borderRadius: shape,
                onTap: onTap,
                onDoubleTap: onDoubleTap,
                child: inner,
              ),
      ),
    );
    if (blur == null) return card;
    return ClipRRect(
      borderRadius: shape,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: blur!, sigmaY: blur!),
        child: card,
      ),
    );
  }
}

/// v1.0.2 in-app logo: glossy 3D glass scan orb beside real Flutter
/// typography — big bold «OCR» and smaller baseline-aligned «by Mori».
/// Dark: emerald-tinted orb + pearlescent white OCR + luminous emerald
/// «by Mori». Light: sky-blue orb + slate-navy OCR + sapphire «by Mori».
class _GlassLogo extends StatefulWidget {
  final bool dark;
  const _GlassLogo({required this.dark});
  @override
  State<_GlassLogo> createState() => _GlassLogoState();
}

class _GlassLogoState extends State<_GlassLogo> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark;
    final ocrColor = dark ? const Color(0xFFF8FFFC) : const Color(0xFF1E293B);
    final byColor = dark ? const Color(0xFF34D399) : const Color(0xFF2563EB);
    return MouseRegion(
      cursor: SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedScale(
        scale: _hover ? 1.02 : 1.0,
        duration: const Duration(milliseconds: 180),
        curve: _appleEase,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 40,
              height: 40,
              child: CustomPaint(painter: _LogoOrbPainter(dark: dark)),
            ),
            const SizedBox(width: 9),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: 'OCR',
                    style: TextStyle(
                      fontFamily: 'ArchivoBlack',
                      fontSize: 27,
                      letterSpacing: 0.5,
                      color: ocrColor,
                      shadows: [
                        Shadow(
                          color: (dark
                                  ? const Color(0xFF34D399)
                                  : const Color(0xFF1D4ED8))
                              .withValues(alpha: _hover ? 0.55 : 0.25),
                          blurRadius: _hover ? 16 : 8,
                        ),
                      ],
                    ),
                  ),
                  TextSpan(
                    text: ' by Mori',
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.1,
                      color: byColor,
                      shadows: [
                        Shadow(
                          color: byColor.withValues(alpha: dark ? 0.55 : 0.22),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LogoOrbPainter extends CustomPainter {
  final bool dark;
  const _LogoOrbPainter({required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    final glowColor = dark ? const Color(0xFF34D399) : const Color(0xFF38BDF8);
    // Soft halo behind the glass sphere.
    canvas.drawCircle(
      c,
      r * 0.92,
      Paint()
        ..color = glowColor.withValues(alpha: 0.38)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.24),
    );
    final rect = Rect.fromCircle(center: c, radius: r * 0.92);
    // Sphere body: light top-left -> deep glass bottom-right.
    final sphere = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.38, -0.42),
        radius: 1.05,
        colors: dark
            ? const [
                Color(0xFFEFFFF8),
                Color(0xFF34D399),
                Color(0xFF047857),
              ]
            : const [
                Color(0xFFE0F2FE),
                Color(0xFF38BDF8),
                Color(0xFF1D4ED8),
              ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(rect);
    canvas.drawCircle(c, r * 0.92, sphere);
    // Inner rim for that liquid-glass depth.
    canvas.drawCircle(
      c,
      r * 0.88,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.05
        ..color = Colors.white.withValues(alpha: dark ? 0.50 : 0.75),
    );
    // Specular highlight.
    canvas.drawOval(
      Rect.fromCenter(
        center: c + Offset(-r * 0.30, -r * 0.46),
        width: r * 0.70,
        height: r * 0.32,
      ),
      Paint()..color = Colors.white.withValues(alpha: dark ? 0.48 : 0.70),
    );
    // Document glyph inside the orb.
    final docRect = Rect.fromCenter(
      center: c + Offset(0, r * 0.04),
      width: r * 0.74,
      height: r * 0.90,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(docRect, Radius.circular(r * 0.12)),
      Paint()..color = Colors.white.withValues(alpha: dark ? 0.88 : 0.94),
    );
    final linePaint = Paint()
      ..color = (dark ? const Color(0xFF0F766E) : const Color(0xFF3B82F6))
          .withValues(alpha: 0.55)
      ..strokeWidth = r * 0.065
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 3; i++) {
      final y = docRect.top + docRect.height * (0.30 + i * 0.20);
      canvas.drawLine(
        Offset(docRect.left + docRect.width * 0.16, y),
        Offset(docRect.right - docRect.width * 0.16, y),
        linePaint,
      );
    }
    // Glowing scan line across the document.
    final scanY = c.dy + r * 0.02;
    canvas.drawLine(
      Offset(c.dx - r * 0.66, scanY),
      Offset(c.dx + r * 0.66, scanY),
      Paint()
        ..color = (dark ? const Color(0xFF34D399) : const Color(0xFF0EA5E9))
            .withValues(alpha: 0.95)
        ..strokeWidth = r * 0.085
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _LogoOrbPainter oldDelegate) =>
      oldDelegate.dark != dark;
}

/// Animated 3D liquid-glass status orb: rotating specular sweep over a
/// glossy sphere wrapped in a concentric progress ring. Runs at 60fps
/// with a single lightweight CustomPainter + AnimationController.
class _LiveGlassOrb extends StatefulWidget {
  final Tokens tokens;
  final double progress;
  final double size;
  final bool active;
  const _LiveGlassOrb({
    required this.tokens,
    required this.progress,
    this.size = 48,
    this.active = true,
  });
  @override
  State<_LiveGlassOrb> createState() => _LiveGlassOrbState();
}

class _LiveGlassOrbState extends State<_LiveGlassOrb>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );

  @override
  void initState() {
    super.initState();
    if (widget.active) _spin.repeat();
  }

  @override
  void didUpdateWidget(_LiveGlassOrb old) {
    super.didUpdateWidget(old);
    if (widget.active && !_spin.isAnimating) {
      _spin.repeat();
    } else if (!widget.active && _spin.isAnimating) {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _spin,
        builder: (context, _) => CustomPaint(
          painter: _LiveGlassOrbPainter(
            tokens: widget.tokens,
            progress: widget.progress.clamp(0.0, 1.0),
            phase: _spin.value,
          ),
        ),
      ),
    );
  }
}

class _LiveGlassOrbPainter extends CustomPainter {
  final Tokens tokens;
  final double progress;
  final double phase;
  const _LiveGlassOrbPainter({
    required this.tokens,
    required this.progress,
    required this.phase,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final dark = tokens.dark;
    final c = Offset(size.width / 2, size.height / 2);
    final outerR = size.width / 2;
    final orbR = outerR * 0.74;
    final ac1 = dark ? const Color(0xFF34D399) : const Color(0xFF38BDF8);
    final ac2 = dark ? const Color(0xFFA7F3D0) : const Color(0xFF2563EB);
    // Soft outer glow.
    canvas.drawCircle(
      c,
      orbR * 1.02,
      Paint()
        ..color = ac1.withValues(alpha: 0.34)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, outerR * 0.22),
    );
    // Concentric progress ring track.
    canvas.drawCircle(
      c,
      outerR * 0.90,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = outerR * 0.10
        ..color = tokens.textBody.withValues(alpha: dark ? 0.16 : 0.14),
    );
    if (progress > 0.001) {
      final rect = Rect.fromCircle(center: c, radius: outerR * 0.90);
      final arc = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = outerR * 0.115
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: -1.5708,
          endAngle: -1.5708 + 6.2832 * progress,
          colors: [ac2, ac1],
        ).createShader(rect);
      canvas.drawArc(rect, -1.5708, 6.2832 * progress, false, arc);
    }
    // Glass sphere body.
    final orbRect = Rect.fromCircle(center: c, radius: orbR);
    final body = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.38, -0.42),
        radius: 1.0,
        colors: dark
            ? const [
                Color(0xFFEFFFF8),
                Color(0xFF34D399),
                Color(0xFF064E3B),
              ]
            : const [
                Color(0xFFEFF9FF),
                Color(0xFF7DD3FC),
                Color(0xFF1D4ED8),
              ],
        stops: const [0.0, 0.5, 1.0],
      ).createShader(orbRect);
    canvas.save();
    canvas.clipPath(Path()..addOval(orbRect));
    canvas.drawCircle(c, orbR, body);
    // Rotating specular sweep across the glass surface.
    final sweep = Paint()
      ..shader = SweepGradient(
        colors: [
          Colors.transparent,
          Colors.white.withValues(alpha: dark ? 0.42 : 0.58),
          Colors.transparent,
          ac1.withValues(alpha: 0.35),
          Colors.transparent,
        ],
        stops: const [0.0, 0.16, 0.34, 0.78, 1.0],
        transform: GradientRotation(phase * 6.2832),
      ).createShader(orbRect);
    canvas.drawCircle(c, orbR, sweep);
    // Top specular highlight.
    canvas.drawOval(
      Rect.fromCenter(
        center: c + Offset(-orbR * 0.30, -orbR * 0.42),
        width: orbR * 0.80,
        height: orbR * 0.36,
      ),
      Paint()..color = Colors.white.withValues(alpha: dark ? 0.42 : 0.66),
    );
    // Soft caustic glow at the bottom of the sphere.
    canvas.drawOval(
      Rect.fromCenter(
        center: c + Offset(orbR * 0.18, orbR * 0.52),
        width: orbR * 0.72,
        height: orbR * 0.28,
      ),
      Paint()
        ..color = ac1.withValues(alpha: 0.36)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, orbR * 0.16),
    );
    canvas.restore();
    // Bright glass rim.
    canvas.drawCircle(
      c,
      orbR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = outerR * 0.05
        ..color = Colors.white.withValues(alpha: dark ? 0.45 : 0.78),
    );
  }

  @override
  bool shouldRepaint(covariant _LiveGlassOrbPainter old) =>
      old.progress != progress ||
      old.phase != phase ||
      old.tokens.dark != tokens.dark;
}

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
          gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: widget.selected ? t.selectedGradient : t.cardGradient,
          ),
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
                  : (active
                        ? const Color.fromRGBO(37, 99, 235, 0.22)
                        : t.glassShadow),
              blurRadius: active ? 24 : (t.dark ? 14 : 18),
              offset: const Offset(0, 6),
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
              curve: _appleEase,
              child: AnimatedRotation(
                turns: _hover ? -0.035 : 0,
                duration: const Duration(milliseconds: 140),
                curve: _appleEase,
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
        curve: _appleEase,
        transform: Matrix4.translationValues(0, hover ? -1.5 : 0, 0),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: colors,
          ),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: enabled
                ? t.accentBorder
                : (t.dark
                      ? const Color.fromRGBO(167, 243, 208, 0.12)
                      : const Color.fromRGBO(255, 255, 255, 0.30)),
          ),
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
        curve: _appleEase,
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
          border: Border.all(color: t.accentBorder),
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
                curve: _appleEase,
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
      color: t.dark ? const Color(0xFF081C16) : t.dialogBg,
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
      curve: _appleEase,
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
                      curve: _appleEase,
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
