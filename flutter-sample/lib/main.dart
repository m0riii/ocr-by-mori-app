// OCR by Mori — Flutter look-and-feel sample (main screen only, static data).
// No OCR engine, no real functionality. Run with `--dark` for dark theme.
import 'package:flutter/material.dart';

void main(List<String> args) {
  runApp(OcrSampleApp(startDark: args.contains('--dark')));
}

class OcrSampleApp extends StatefulWidget {
  final bool startDark;
  const OcrSampleApp({super.key, required this.startDark});

  @override
  State<OcrSampleApp> createState() => _OcrSampleAppState();
}

class _OcrSampleAppState extends State<OcrSampleApp> {
  late bool _dark;

  @override
  void initState() {
    super.initState();
    _dark = widget.startDark;
  }

  // ---- Theme tokens (from the approved v0.5 mockups) ----
  // Light: soft lavender gradient; Dark: deep navy gradient.
  List<Color> get _bgGradient => _dark
      ? const [Color(0xFF0B1220), Color(0xFF1E293B), Color(0xFF1E1B4B)]
      : const [Color(0xFFDBEAFE), Color(0xFFE0E7FF), Color(0xFFEDE9FE)];

  Color get _textPrimary => _dark ? Colors.white : const Color(0xFF0F172A);
  Color get _textBody => _dark ? const Color(0xFFCBD5E1) : const Color(0xFF374151);
  Color get _textMuted => _dark ? const Color(0xFF94A3B8) : const Color(0xFF6B7280);
  Color get _accent => _dark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);
  Color get _fieldBg =>
      _dark ? const Color.fromRGBO(255, 255, 255, 0.08) : Colors.white;
  Color get _fieldBorder => _dark
      ? const Color.fromRGBO(255, 255, 255, 0.16)
      : const Color(0xFFBFDBFE);
  Color get _chipBg =>
      _dark ? const Color.fromRGBO(255, 255, 255, 0.08) : Colors.white;
  Color get _chipBorder => _dark
      ? const Color.fromRGBO(255, 255, 255, 0.14)
      : const Color(0xFFE5E7EB);
  Color get _cardBg =>
      _dark ? const Color.fromRGBO(255, 255, 255, 0.07) : Colors.white;
  Color get _cardBorder => _dark
      ? const Color.fromRGBO(255, 255, 255, 0.14)
      : const Color(0xFFBFDBFE);
  Color get _highlightBg => _dark
      ? const Color.fromRGBO(251, 191, 36, 0.35)
      : const Color(0xFFFDE68A);
  Color get _iconBtnBg =>
      _dark ? const Color.fromRGBO(255, 255, 255, 0.08) : Colors.white;
  Color get _iconColor => _dark ? Colors.white : const Color(0xFF374151);

  static const List<Color> _blueGradient = [
    Color(0xFF2563EB),
    Color(0xFF3B82F6),
  ];

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'OCR by Mori',
      theme: ThemeData(
        fontFamily: 'Vazirmatn',
        useMaterial3: true,
      ),
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: _bgGradient,
              ),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1040),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _header(),
                      const SizedBox(height: 14),
                      _searchField(),
                      const SizedBox(height: 16),
                      _historyRow(),
                      const SizedBox(height: 14),
                      _toolbarRow(),
                      const SizedBox(height: 16),
                      _resultCard(
                        title: 'صورتحساب بانک پارسیان مرکزی',
                        page: 'صفحه ۲۲',
                        snippet:
                            'مبلغ ۱۰۰,۰۰۰,۰۰۰ ریال به حساب بانک پارسیان مرکزی واریز شد و رسید آن در بخش گزارش‌ها قابل مشاهده است. این تراکنش مربوط به تراکنش ۱۴۰۳/۰۵ می‌باشد و وضعیت آن تکمیل است. موجودی نقد و بانک در پایان دوره مالی ۱۴۰۳ مبلغ ۳۲,۴۵۶,۰۰۰ ریال می‌باشد.',
                        strongBorder: true,
                      ),
                      const SizedBox(height: 14),
                      _resultCard(
                        title: 'گزارش موجودی نقد و بانک',
                        page: 'صفحه ۸',
                        snippet:
                            'موجودی نقد و بانک در پایان دوره مالی ۱۴۰۳ مبلغ ۳۲,۴۵۶,۰۰۰ ریال می‌باشد که شامل موجودی نقد نزد بانک پارسیان است و در ترازنامه پایان سال ثبت شده است.',
                      ),
                      const SizedBox(height: 14),
                      _resultCard(
                        title: 'صورتحساب بانک ملی ایران',
                        page: 'صفحه ۱۵',
                        snippet:
                            'مبلغ ۵۰,۰۰۰,۰۰۰ ریال بابت خرید تجهیزات به حساب بانک ملی ایران واریز شد و فاکتور آن در بایگانی مالی ثبت گردید. این پرداخت مربوط به قرارداد خرید تجهیزات اداری می‌باشد.',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---- Header: logo left, theme + settings icons right (as in mockup) ----
  Widget _header() {
    return Directionality(
      textDirection: TextDirection.ltr, // logo row is LTR in the mockup
      child: Row(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                'OCR',
                style: TextStyle(
                  fontFamily: 'ArchivoBlack',
                  fontSize: 28,
                  color: _textPrimary,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'by Mori',
                style: TextStyle(
                  fontFamily: 'Vazirmatn',
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: _accent,
                ),
              ),
            ],
          ),
          const Spacer(),
          _iconButton(
            _dark ? Icons.wb_sunny_outlined : Icons.dark_mode_outlined,
            onTap: () => setState(() => _dark = !_dark),
          ),
          const SizedBox(width: 8),
          _iconButton(Icons.settings_outlined, onTap: () {}),
        ],
      ),
    );
  }

  Widget _iconButton(IconData icon, {required VoidCallback onTap}) {
    return Material(
      color: _iconBtnBg,
      borderRadius: BorderRadius.circular(12),
      elevation: 1,
      shadowColor: Colors.black.withValues(alpha: 0.08),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Icon(icon, size: 22, color: _iconColor),
        ),
      ),
    );
  }

  // ---- Big search field ----
  Widget _searchField() {
    return Container(
      height: 56,
      decoration: BoxDecoration(
        color: _fieldBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _fieldBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: TextField(
        controller: TextEditingController(text: 'بانک'),
        textAlign: TextAlign.right,
        textDirection: TextDirection.rtl,
        style: TextStyle(fontSize: 17, color: _textPrimary),
        decoration: InputDecoration(
          hintText: 'جستجو در همه فایل‌ها...',
          hintStyle: TextStyle(color: _textMuted, fontSize: 17),
          hintTextDirection: TextDirection.rtl,
          border: InputBorder.none,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          suffixIcon:
              Icon(Icons.search, color: _textMuted, size: 24),
        ),
      ),
    );
  }

  // ---- History row ----
  Widget _historyRow() {
    const terms = ['بانک', 'پول', 'صورتحساب', 'حقوق پرسنل', 'ترازنامه'];
    return Row(
      children: [
        Text(
          'تاریخچه',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: _textPrimary,
          ),
        ),
        const SizedBox(width: 10),
        ...terms.map((t) => Padding(
              padding: const EdgeInsets.only(left: 8),
              child: _historyChip(t, active: t == 'بانک'),
            )),
        const Spacer(),
        _clearAllButton(),
      ],
    );
  }

  Widget _historyChip(String term, {bool active = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: _chipBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: active ? _accent : _chipBorder,
          width: active ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.history, size: 15, color: _textMuted),
          const SizedBox(width: 6),
          Text(term, style: TextStyle(fontSize: 14, color: _textPrimary)),
        ],
      ),
    );
  }

  Widget _clearAllButton() {
    final red = _dark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: _dark
            ? const Color.fromRGBO(254, 202, 202, 0.12)
            : const Color(0xFFFEE2E2),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: red),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.delete_outline, size: 15, color: red),
          const SizedBox(width: 6),
          Text(
            'پاک کردن همه',
            style: TextStyle(
              fontSize: 14,
              color: red,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  // ---- Toolbar row: Archive / convert file / + folder ----
  Widget _toolbarRow() {
    return Row(
      children: [
        _blueButton(
          label: 'Archive',
          icon: Icons.folder_outlined,
          trailingIcon: Icons.close,
        ),
        const SizedBox(width: 10),
        _blueButton(label: 'تبدیل فایل'),
        const SizedBox(width: 10),
        _blueButton(label: '+ پوشه'),
      ],
    );
  }

  Widget _blueButton({
    required String label,
    IconData? icon,
    IconData? trailingIcon,
  }) {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: _blueGradient,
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
          if (icon != null) ...[
            Icon(icon, size: 19, color: Colors.white),
            const SizedBox(width: 8),
          ],
          Text(
            label,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          if (trailingIcon != null) ...[
            const SizedBox(width: 8),
            Icon(trailingIcon, size: 18, color: Colors.white),
          ],
        ],
      ),
    );
  }

  // ---- Result card: title + page + 3-line snippet with highlight ----
  Widget _resultCard({
    required String title,
    required String page,
    required String snippet,
    bool strongBorder = false,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: strongBorder ? _accent : _cardBorder,
          width: strongBorder ? 1.5 : 1,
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
          Text(
            title,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: _textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            page,
            textAlign: TextAlign.right,
            style: TextStyle(fontSize: 13, color: _textMuted),
          ),
          const SizedBox(height: 8),
          _highlightedSnippet(snippet),
        ],
      ),
    );
  }

  Widget _highlightedSnippet(String text) {
    // Highlight every occurrence of «بانک» like the mockup does.
    const needle = 'بانک';
    final spans = <TextSpan>[];
    var rest = text;
    while (true) {
      final i = rest.indexOf(needle);
      if (i < 0) {
        spans.add(TextSpan(text: rest));
        break;
      }
      if (i > 0) spans.add(TextSpan(text: rest.substring(0, i)));
      spans.add(TextSpan(
        text: needle,
        style: TextStyle(backgroundColor: _highlightBg),
      ));
      rest = rest.substring(i + needle.length);
    }
    return RichText(
      textAlign: TextAlign.right,
      textDirection: TextDirection.rtl,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      text: TextSpan(
        style: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 15,
          height: 1.9,
          color: _textBody,
        ),
        children: spans,
      ),
    );
  }
}
