/// OCR by Mori v0.8.1 — Flutter UI (Windows), Python backend sidecar.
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
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'backend_client.dart';

part 'ui_home.dart';
part 'ui_text_viewer.dart';
part 'ui_settings.dart';
part 'ui_widgets.dart';
part 'ui_transfer.dart';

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

/// Excel workbooks are indexed per sheet (sheet = page, no preview).
bool isExcelPath(Object? path) {
  final p = '${path ?? ''}'.toLowerCase();
  return p.endsWith('.xlsx') || p.endsWith('.xlsm');
}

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
    'sheets': '{n} شیت',
    'sheet': 'شیت: {name}',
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
    'exportPagePdf': 'خروجی PDF',
    'sendFile': 'ارسال فایل',
    'sendPageLabel': 'صفحهٔ {n} از {name}',
    'pagePdfSaved': 'صفحه ذخیره شد ✓ {path}',
    'pagePdfExportFailed': 'خروجی PDF ناموفق بود: {e}',
    'zoomIn': 'بزرگ‌نمایی',
    'zoomOut': 'کوچک‌نمایی',
    'zoomReset': 'بازنشانی بزرگ‌نمایی',
    'zoomHint':
        'بزرگ‌نمایی: Ctrl + چرخ موس یا دوبار کلیک؛ برای جابه‌جایی بکشید',
    'openLargePreview': 'نمایش بزرگ',
    'downloadingEnginePct': 'در حال دانلود موتور… {n}٪',
    'downloadingUpdatePct': 'در حال دانلود به‌روزرسانی… {n}٪',
    'appUpdateUnavailable':
        'به‌روزرسانی برنامه فعلاً در دسترس نیست (مخزن خصوصی است)',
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
    'engineModelsVersionLine': 'مدل‌های موتور: نسخهٔ {v}',
    'checkEngineUpdate': 'بررسی آپدیت موتور',
    'updateEngine': 'آپدیت موتور',
    'restartTitle': 'آپدیت آماده است',
    'restartBody':
        'آپدیت آماده است، برای اعمال برنامه را دوباره راه‌اندازی کنید.',
    'restartNow': 'راه‌اندازی مجدد',
    'restartLater': 'بعداً',
    'appUpdateReadyLine': 'نسخهٔ {v} دانلود شده و آمادهٔ نصب است.',
    'installAppUpdate': 'دانلود و نصب به‌روزرسانی',
    'appUpdateRestartBody':
        'نسخهٔ {v} برنامه دانلود شد. برای نصب، برنامه بسته و دوباره باز می‌شود.',
    'appUpdateInstallFailed': 'نصب به‌روزرسانی شروع نشد: {e}',
    'enginePendingLine':
        'موتور دانلودشده: نسخهٔ {v} (بعد از راه‌اندازی مجدد فعال می‌شود)',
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
    'sendTo': 'ارسال به',
    'sendTitle': 'ارسال به کامپیوتر بغلی',
    'sendWholeFile': 'کل فایل',
    'sendOnlyPage': 'فقط صفحهٔ {n}',
    'sendPageNumber': 'شمارهٔ صفحه',
    'searchingDevices': 'در حال پیدا کردن دستگاه‌ها…',
    'noDevicesFound':
        'دستگاهی پیدا نشد. مطمئن شوید LocalSend روی دستگاه مقصد باز است و هر دو روی یک شبکه‌اند.',
    'refresh': 'تازه‌سازی',
    'manualIpHint': 'اگه دستگاه پیدا نشد، IP اون رو دستی وارد کن',
    'manualIpPlaceholder': '192.168.1.5',
    'invalidIp': 'IP درست نیست؛ مثل 192.168.1.5 وارد کن',
    'yourIp': 'IP شما: {ip}',
    'yourNetworks': 'شبکه‌های شما:',
    'lanNetwork': 'شبکه داخلی',
    'vpnNetwork': 'VPN',
    'otherNetwork': 'شبکه دیگر',
    'sendingPct': 'در حال ارسال… {n}٪',
    'sentOk': 'ارسال شد ✓',
    'sendFailed': 'ارسال ناموفق بود: {e}',
    'pinHint': 'PIN دستگاه مقصد',
    'pinRequired':
        'دستگاه مقصد PIN می‌خواهد؛ PIN را وارد کنید و دوباره بفرستید.',
    'sendRejected': 'دستگاه مقصد ارسال را رد کرد.',
    'sendBusy': 'دستگاه مقصد مشغول دریافت دیگری است.',
    'sendUnreachable':
        'به دستگاه مقصد وصل نشد؛ مطمئن شوید LocalSend روی آن باز است و هر دو روی یک شبکه‌اند.',
    'yourName': 'نام شما: {name}',
    'editYourName': 'ویرایش نام شما',
    'yourNameHint': 'نامی که دستگاه‌های دیگر می‌بینند',
    'save': 'ذخیره',
    'cancel': 'انصراف',
    'directLink': 'لینک مستقیم (بدون نصب برنامه)',
    'directLinkHint':
        'طرف مقابل این لینک را در مرورگرش باز می‌کند و فایل را دانلود می‌کند؛ هر دو باید روی یک شبکه باشید. لینک بعد از دانلود یا ۱۰ دقیقه خودکار بسته می‌شود.',
    'createLink': 'ساختن لینک',
    'copyLink': 'کپی لینک',
    'linkCopied': 'لینک کپی شد ✓',
    'linkFailed': 'لینک مستقیم ساخته نشد: {e}',
    'transfer': 'انتقال فایل',
    'transferSub': 'بدون اینترنت، فقط توی شبکه داخلی شرکت یا خونه',
    'sendFiles': 'ارسال فایل',
    'receiveFiles': 'دریافت فایل',
    'dropFilesHere': 'فایل‌ها رو بکش و اینجا رها کن\nیا کلیک کن و انتخاب کن',
    'readyToReceive': 'آماده دریافت',
    'receiverOff': 'دریافت خاموش است؛ برنامه دیگری پورت شبکه را گرفته است',
    'yourNetworkName': 'اسم شما توی شبکه: {name}',
    'editName': 'ویرایش',
    'askBeforeReceive': 'وقتی کسی فایل بفرسته، اول از شما اجازه می‌گیره',
    'saveFolderLine': 'فایل‌های دریافتی اینجا ذخیره می‌شن:',
    'changeFolder': 'تغییر پوشه',
    'localsendInstallTitle': 'برنامه LocalSend نداری؟',
    'localsendInstallSub': 'با گوشی اسکن کن و نصبش کن، بعد فایل بفرست',
    'androidLabel': 'اندروید',
    'iphoneLabel': 'آیفون',
    'pickSaveFolder': 'پوشه ذخیره فایل‌های دریافتی را انتخاب کنید',
    'incomingTitle': 'فایل جدید رسید',
    'incomingFrom': 'از: {name}',
    'whereSave': 'کجا ذخیره بشه؟',
    'pickOtherFolder': 'انتخاب پوشه دیگر',
    'alwaysSaveHere': 'همیشه توی همین پوشه ذخیره کن، دیگه نپرس',
    'acceptSave': 'قبول و ذخیره',
    'reject': 'رد کردن',
    'receivingPct': 'در حال دریافت… {n}٪',
    'receivedOk': 'دریافت شد ✓ {name}',
    'lastReceived': 'آخرین دریافت: {name}',
    'filesSelected': '{n} فایل انتخاب شد',
    'clearSelection': 'پاک کردن انتخاب',
    'whatsNewTitle': 'قابلیت‌های نسخه {v}',
    'whatsNew09':
        '⇄ اضافه شدن قابلیت ارسال و دریافت فایل توی شبکه داخلی\n⚡ سریع‌تر و روان‌تر شدن برنامه\n🛠 رفع باگ‌های جزئی',
    'whatsNew091': '🛠 رفع باگ‌های جزئی و روان‌تر شدن برنامه',
    'whatsNew092':
        '⇄ بهتر شدن پیدا کردن دستگاه‌ها توی شبکه داخلی\n🛠 رفع باگ‌های جزئی',
    'whatsNew093': '🛠 رفع باگ‌های جزئی و روان‌تر شدن برنامه',
    'whatsNew094': '⇄ درست شدن ارسال فایل به گوشی\n📊 جستجو توی فایل‌های اکسل\n🛠 رفع باگ‌های جزئی',
    'whatsNew095': '🛠 رفع باگ‌های جزئی و روان‌تر شدن برنامه',
    'whatsNew096': '🛠 رفع باگ‌های جزئی و روان‌تر شدن برنامه',
    'whatsNew097':
        '🗂 نمایش متن با چیدمان اصلی فایل\n🔑 فعال‌سازی یک‌ساله بعد از ۳۰ روز رایگان\n🛠 رفع باگ‌های جزئی',
    'whatsNew100':
        '🎉 نسخهٔ رسمی ۱٫۰\n🗂 نمایش متن با چیدمان اصلی فایل\n🛠 رفع باگ‌های جزئی و روان‌تر شدن برنامه',
    'whatsNew101':
        '🎨 تم تیرهٔ زمردی-شیشه‌ای تازه\n📦 یک راه‌انداز تمیز با پوشهٔ مخفیِ فایل‌ها\n🛠 رفع باگ‌های جزئی',
    'whatsNew102':
        '💎 تم روشنِ شیشه‌ای آبی-سفید تازه + لوگوی براق جدید\n🗂 کتابخانهٔ مرتب با نمای کارتی، فیلتر و برچسب خودکار اسناد\n🔵 نشان زندهٔ وضعیت با گوی شیشه‌ای سه‌بعدی\n⚡ رفع باگ جستجو، کش روان‌تر و فعال‌سازی مطمئن‌تر\n🖼 آیکون جدید ویندوز برای نوار وظیفه',
    'whatsNew103':
        '🧩 برگشتن همهٔ آیکون‌های برنامه (رفع مربّع‌های □)\n⬇️ درست شدن نصب خودکار به‌روزرسانی درون‌برنامه‌ای\n✨ فاصله‌گذاری تمیزتر نوار فیلتر و سربرگ PDFها',
    'docTypeAuto': 'خودکار',
    'docTypeNone': 'بدون برچسب',
    'docTypeElectricityBill': 'قبض برق',
    'docTypeUtilityBill': 'قبض',
    'docTypeInvoice': 'فاکتور',
    'docTypeContract': 'قرارداد',
    'docTypeBankReceipt': 'رسید بانکی',
    'docTypeMenuTitle': 'برچسب سند',
    'docTypeFilterAll': 'همهٔ برچسب‌ها',
    'filterAll': 'همه',
    'filterPdf': 'PDF',
    'filterImage': 'عکس',
    'filterExcel': 'اکسل',
    'sortNewest': 'جدیدترین',
    'sortName': 'نام',
    'sortType': 'نوع',
    'sortSize': 'حجم',
    'viewGrid': 'نمای کارتی',
    'viewList': 'نمای فهرست',
    'groupPdf': 'PDFها',
    'groupImages': 'تصاویر',
    'groupExcel': 'اکسل',
    'groupOther': 'سایر',
    'readingProgress': 'در حال خواندن متن... {page} از {pages} صفحه',
    'editedToday': 'ویرایش شده: امروز',
    'editedYesterday': 'ویرایش شده: دیروز',
    'editedOn': 'ویرایش شده: {date}',
    'failedIndex': 'خطا در نمایه‌سازی',
    'archiveCount': '{n} فایل',
    'layoutView': 'چیدمان اصلی',
    'plainView': 'متن ساده',
    'layoutLoading': 'در حال ساخت چیدمان این صفحه…',
    'layoutUnavailable': 'چیدمان این صفحه ساخته نشد.',
    'retry': 'تلاش دوباره',
    'licenseSection': 'فعال‌سازی برنامه',
    'licenseTrial': 'دورهٔ رایگان: {n} روز مانده',
    'licenseActive': 'برنامه فعال است — {n} روز مانده',
    'licenseGrace': 'مهلت تمدید: فقط {n} روز فرصت مانده',
    'licenseExpired': 'دورهٔ استفاده تمام شده است',
    'licenseWarn': 'فقط {n} روز تا پایان فعال‌سازی مانده',
    'licenseHwid': 'کد دستگاه شما:',
    'licenseEmailHint': 'برای خرید یا تمدید، کد دستگاه را به این ایمیل بفرستید:',
    'licenseInstall': 'نصب فایل فعال‌سازی',
    'licenseInstalled': 'فعال‌سازی انجام شد ✓',
    'licenseFailed': 'فایل فعال‌سازی معتبر نیست',
    'copyHwid': 'کپی کد دستگاه',
    'languageSection': 'زبان / Language',
    'logSection': 'لاگ برنامه',
    'logHint': 'اگه هنگ کرد و خطا دیدی بفرست واسه برنامه‌نویس',
    'sendLogToDev': 'ارسال به برنامه‌نویس',
    'logEmailSubject': 'لاگ OCR by Mori',
    'viewLog': 'دیدن لاگ',
    'copyLog': 'کپی لاگ',
    'logCopied': 'لاگ کپی شد ✓',
    'clearLog': 'پاک کردن',
    'logCleared': 'لاگ پاک شد ✓',
    'logEmpty': 'لاگی ثبت نشده است.',
    'logLoadFailed': 'لاگ خوانده نشد: {e}',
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
    'sheets': '{n} sheets',
    'sheet': 'Sheet: {name}',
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
    'exportPagePdf': 'Export PDF',
    'sendFile': 'Send file',
    'sendPageLabel': 'Page {n} of {name}',
    'pagePdfSaved': 'Page saved ✓ {path}',
    'pagePdfExportFailed': 'PDF export failed: {e}',
    'zoomIn': 'Zoom in',
    'zoomOut': 'Zoom out',
    'zoomReset': 'Reset zoom',
    'zoomHint': 'Zoom: Ctrl + mouse wheel or double-click; drag to pan',
    'openLargePreview': 'Open large preview',
    'downloadingEnginePct': 'Downloading engine… {n}%',
    'downloadingUpdatePct': 'Downloading update… {n}%',
    'appUpdateUnavailable':
        'App update is not available right now (the repository is private)',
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
    'engineModelsVersionLine': 'Engine models: version {v}',
    'checkEngineUpdate': 'Check for engine updates',
    'updateEngine': 'Update engine',
    'restartTitle': 'Update ready',
    'restartBody': 'The update is ready. Restart the app to apply it.',
    'restartNow': 'Restart now',
    'restartLater': 'Later',
    'appUpdateReadyLine': 'Version {v} is downloaded and ready to install.',
    'installAppUpdate': 'Download and install update',
    'appUpdateRestartBody':
        'Version {v} has been downloaded. The app will close and reopen to install it.',
    'appUpdateInstallFailed': 'Could not start installing the update: {e}',
    'enginePendingLine':
        'Downloaded engine: version {v} (active after restart)',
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
    'sendTo': 'Send to',
    'sendTitle': 'Send to a nearby device',
    'sendWholeFile': 'Whole file',
    'sendOnlyPage': 'Only page {n}',
    'sendPageNumber': 'Page number',
    'searchingDevices': 'Looking for devices…',
    'noDevicesFound':
        'No device found. Make sure LocalSend is open on the other device and both are on the same network.',
    'refresh': 'Refresh',
    'manualIpHint': 'Device not found? Enter its IP manually',
    'manualIpPlaceholder': '192.168.1.5',
    'invalidIp': 'That IP does not look right; e.g. 192.168.1.5',
    'yourIp': 'Your IP: {ip}',
    'yourNetworks': 'Your networks:',
    'lanNetwork': 'Local network',
    'vpnNetwork': 'VPN',
    'otherNetwork': 'Other network',
    'sendingPct': 'Sending… {n}%',
    'sentOk': 'Sent ✓',
    'sendFailed': 'Sending failed: {e}',
    'pinHint': 'PIN of the other device',
    'pinRequired': 'The other device asks for a PIN; enter it and send again.',
    'sendRejected': 'The other device declined the transfer.',
    'sendBusy': 'The other device is busy receiving something else.',
    'sendUnreachable':
        'Could not reach the other device; make sure LocalSend is open on it and both are on the same network.',
    'yourName': 'Your name: {name}',
    'editYourName': 'Edit your name',
    'yourNameHint': 'The name other devices see',
    'save': 'Save',
    'cancel': 'Cancel',
    'directLink': 'Direct link (no app install needed)',
    'directLinkHint':
        'The other person opens this link in their browser and downloads the file; you must both be on the same network. The link closes automatically after the download or 10 minutes.',
    'createLink': 'Create link',
    'copyLink': 'Copy link',
    'linkCopied': 'Link copied ✓',
    'linkFailed': 'Could not create the direct link: {e}',
    'transfer': 'File transfer',
    'transferSub': 'No internet — only your office or home network',
    'sendFiles': 'Send files',
    'receiveFiles': 'Receive files',
    'dropFilesHere': 'Drag files here\nor click to choose',
    'readyToReceive': 'Ready to receive',
    'receiverOff': 'Receiving is off; another app owns the network port',
    'yourNetworkName': 'Your network name: {name}',
    'editName': 'Edit',
    'askBeforeReceive': 'You will be asked before anything is received',
    'saveFolderLine': 'Received files are saved here:',
    'changeFolder': 'Change folder',
    'localsendInstallTitle': "Don't have LocalSend?",
    'localsendInstallSub': 'Scan with your phone to install it, then send files',
    'androidLabel': 'Android',
    'iphoneLabel': 'iPhone',
    'pickSaveFolder': 'Choose where received files are saved',
    'incomingTitle': 'New file received',
    'incomingFrom': 'From: {name}',
    'whereSave': 'Where should it be saved?',
    'pickOtherFolder': 'Choose another folder',
    'alwaysSaveHere': 'Always save here, do not ask again',
    'acceptSave': 'Accept and save',
    'reject': 'Reject',
    'receivingPct': 'Receiving… {n}%',
    'receivedOk': 'Received ✓ {name}',
    'lastReceived': 'Last received: {name}',
    'filesSelected': '{n} files selected',
    'clearSelection': 'Clear selection',
    'whatsNewTitle': "What's new in {v}",
    'whatsNew09':
        '⇄ Added file sending and receiving on the local network\n⚡ Faster and smoother app\n🛠 Minor bug fixes',
    'whatsNew091': '🛠 Minor bug fixes and a smoother app',
    'whatsNew092':
        '⇄ Better device discovery on the local network\n🛠 Minor bug fixes',
    'whatsNew093': '🛠 Minor bug fixes and a smoother app',
    'whatsNew094': '⇄ Fixed sending files to your phone\n📊 Search inside Excel files\n🛠 Minor bug fixes',
    'whatsNew095': '🛠 Minor bug fixes and a smoother app',
    'whatsNew096': '🛠 Minor bug fixes and a smoother app',
    'whatsNew097':
        '🗂 Text view with the original file layout\n🔑 One-year activation after 30 free days\n🛠 Minor bug fixes',
    'whatsNew100':
        '🎉 Official version 1.0\n🗂 Text view with the original file layout\n🛠 Minor bug fixes and a smoother app',
    'whatsNew101':
        '🎨 Fresh emerald liquid-glass dark theme\n📦 One clean launcher with a hidden app-files folder\n🛠 Minor fixes',
    'whatsNew102':
        '💎 Fresh liquid-glass blue-white light theme + new glossy logo\n🗂 Organized library: grid, filters, sorting and offline auto-tags\n🔵 Live 3D glass-orb status pill\n⚡ Search race fix, smoother caches and sturdier activation\n🖼 New Windows taskbar icon',
    'whatsNew103':
        '🧩 All app icons restored (fixes the □ boxes)\n⬇️ In-app auto-update now launches correctly\n✨ Cleaner spacing in the filter bar and PDF section header',
    'docTypeAuto': 'Auto',
    'docTypeNone': 'No tag',
    'docTypeElectricityBill': 'Electricity bill',
    'docTypeUtilityBill': 'Utility bill',
    'docTypeInvoice': 'Invoice',
    'docTypeContract': 'Contract',
    'docTypeBankReceipt': 'Bank receipt',
    'docTypeMenuTitle': 'Document tag',
    'docTypeFilterAll': 'All tags',
    'filterAll': 'All',
    'filterPdf': 'PDF',
    'filterImage': 'Images',
    'filterExcel': 'Excel',
    'sortNewest': 'Newest',
    'sortName': 'Name',
    'sortType': 'Type',
    'sortSize': 'Size',
    'viewGrid': 'Card view',
    'viewList': 'List view',
    'groupPdf': 'PDFs',
    'groupImages': 'Images',
    'groupExcel': 'Excel',
    'groupOther': 'Other',
    'readingProgress': 'Reading text… page {page} of {pages}',
    'editedToday': 'Edited: today',
    'editedYesterday': 'Edited: yesterday',
    'editedOn': 'Edited: {date}',
    'failedIndex': 'Indexing error',
    'archiveCount': '{n} files',
    'layoutView': 'Original layout',
    'plainView': 'Plain text',
    'layoutLoading': 'Building this page layout…',
    'layoutUnavailable': 'Could not build this page layout.',
    'retry': 'Retry',
    'licenseSection': 'App activation',
    'licenseTrial': 'Free trial: {n} days left',
    'licenseActive': 'Activated — {n} days left',
    'licenseGrace': 'Renewal grace: only {n} days left',
    'licenseExpired': 'Your usage period has ended',
    'licenseWarn': 'Only {n} days of activation left',
    'licenseHwid': 'Your device code:',
    'licenseEmailHint': 'To buy or renew, email your device code to:',
    'licenseInstall': 'Install activation file',
    'licenseInstalled': 'Activation complete ✓',
    'licenseFailed': 'Activation file is not valid',
    'copyHwid': 'Copy device code',
    'languageSection': 'زبان / Language',
    'logSection': 'App log',
    'logHint': 'If it hangs or you see an error, send it to the developer',
    'sendLogToDev': 'Send to developer',
    'logEmailSubject': 'OCR by Mori log',
    'viewLog': 'View log',
    'copyLog': 'Copy log',
    'logCopied': 'Log copied ✓',
    'clearLog': 'Clear',
    'logCleared': 'Log cleared ✓',
    'logEmpty': 'No log recorded yet.',
    'logLoadFailed': 'Could not read the log: {e}',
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

/// Theme tokens: light blue (unchanged) and dark emerald liquid glass
/// matching the approved v1.0.1 design preview (`#030a08`/`#071611`
/// obsidian-emerald base, `#10b981`/`#34d399` glossy accent, frosted
/// emerald-tinted glass panels with thin `rgba(52,211,153,0.22)`
/// specular borders, `#f4fbf8` text and `#9bb5aa` muted mint-gray).
class Tokens {
  final bool dark;
  const Tokens(this.dark);
  // v1.0.2: Light theme is a frosted liquid-glass blue-white finish
  // matching jacobism.loc.cc day mode (#f8fbff → #d5e5f8, #2563eb/
  // #0ea5e9 accents, #1e293b navy text, zero green). Dark stays the
  // emerald liquid-glass theme.
  List<Color> get bgGradient => dark
      ? const [Color(0xFF030A08), Color(0xFF05120D), Color(0xFF071611)]
      : const [Color(0xFFF8FBFF), Color(0xFFEAF3FE), Color(0xFFD5E5F8)];
  Color get textPrimary =>
      dark ? const Color(0xFFF4FBF8) : const Color(0xFF1E293B);
  Color get textBody =>
      dark ? const Color(0xFFD3E9DF) : const Color(0xFF334155);
  Color get textMuted =>
      dark ? const Color(0xFF9BB5AA) : const Color(0xFF64748B);
  Color get accent => dark ? const Color(0xFF34D399) : const Color(0xFF2563EB);
  Color get fieldBg => dark
      ? const Color.fromRGBO(16, 56, 44, 0.55)
      : const Color.fromRGBO(255, 255, 255, 0.66);
  Color get fieldBorder => dark
      ? const Color.fromRGBO(52, 211, 153, 0.22)
      : const Color.fromRGBO(255, 255, 255, 0.92);
  // Frosted glass fills for both themes (top light -> bottom deep).
  List<Color> get fieldGradient => dark
      ? const [
          Color.fromRGBO(22, 66, 52, 0.62),
          Color.fromRGBO(8, 28, 22, 0.72),
        ]
      : const [
          Color.fromRGBO(255, 255, 255, 0.90),
          Color.fromRGBO(226, 238, 252, 0.78),
        ];
  Color get chipBg => dark
      ? const Color.fromRGBO(16, 52, 41, 0.55)
      : const Color.fromRGBO(255, 255, 255, 0.62);
  Color get chipBorder => dark
      ? const Color.fromRGBO(52, 211, 153, 0.20)
      : const Color.fromRGBO(37, 99, 235, 0.16);
  Color get cardBg => dark
      ? const Color.fromRGBO(11, 36, 28, 0.58)
      : const Color.fromRGBO(255, 255, 255, 0.66);
  Color get cardBorder => dark
      ? const Color.fromRGBO(52, 211, 153, 0.22)
      : const Color.fromRGBO(255, 255, 255, 0.92);
  List<Color> get cardGradient => dark
      ? const [
          Color.fromRGBO(18, 58, 46, 0.62),
          Color.fromRGBO(7, 25, 20, 0.74),
        ]
      : const [
          Color.fromRGBO(255, 255, 255, 0.86),
          Color.fromRGBO(219, 234, 254, 0.62),
        ];
  Color get selectedBg => dark
      ? const Color(0xFF0E3327)
      : const Color.fromRGBO(219, 234, 254, 0.90);
  List<Color> get selectedGradient => dark
      ? const [
          Color.fromRGBO(22, 84, 64, 0.78),
          Color.fromRGBO(9, 40, 31, 0.86),
        ]
      : const [
          Color.fromRGBO(224, 242, 254, 0.94),
          Color.fromRGBO(186, 220, 254, 0.78),
        ];
  Color get highlightBg =>
      dark ? const Color.fromRGBO(16, 185, 129, 0.42) : const Color(0xFFBFDBFE);
  Color get iconBtnBg => dark
      ? const Color.fromRGBO(16, 52, 41, 0.55)
      : const Color.fromRGBO(255, 255, 255, 0.66);
  Color get iconColor => dark ? const Color(0xFFE8FFF6) : const Color(0xFF1E293B);
  // Solid bg for floating controls over the page image. cardBg is
  // translucent; a near-white pill with white icons was Mori's zoom
  // bug (v0.9.7).
  Color get floatingBg => dark
      ? const Color(0xF20A211B)
      : const Color.fromRGBO(240, 247, 255, 0.95);
  // Dialog surface: deep emerald glass in dark, frosted white-blue in light.
  Color get dialogBg => dark
      ? const Color(0xF2091D17)
      : const Color.fromRGBO(240, 247, 255, 0.97);
  // Glossy emerald accent gradients in dark, glossy blue in light.
  List<Color> get accentGradient =>
      dark ? const [Color(0xFF34D399), Color(0xFF0B9E72)] : blueGradient;
  List<Color> get accentHoverGradient => dark
      ? const [Color(0xFF63EBBE), Color(0xFF10B981)]
      : const [Color(0xFF3B82F6), Color(0xFF38BDF8)];
  List<Color> get accentDisabledGradient => dark
      ? const [Color(0xFF1F6B55), Color(0xFF175244)]
      : const [Color(0xFF93C5FD), Color(0xFFBAE6FD)];
  Color get accentShadow =>
      dark ? const Color(0xFF10B981) : const Color(0xFF2563EB);
  Color get accentBorder => dark
      ? const Color.fromRGBO(167, 243, 208, 0.42)
      : const Color.fromRGBO(255, 255, 255, 0.55);
  // 1px specular highlight strip along the top edge of glass surfaces.
  Color get specular =>
      dark ? const Color.fromRGBO(190, 255, 230, 0.34) : const Color(0xFFFFFFFF);
  // Soft glass drop shadow (emerald glow in dark, blue-tinted in light).
  Color get glassShadow => dark
      ? const Color.fromRGBO(0, 0, 0, 0.35)
      : const Color.fromRGBO(37, 99, 235, 0.12);
  static const blueGradient = [Color(0xFF2563EB), Color(0xFF0EA5E9)];
}

/// Small pill shown next to a section (or on the settings gear) when an
/// app/engine update is available: «جدید» / "NEW". Blue in light mode,
/// emerald in the dark theme.
class _NewBadge extends StatelessWidget {
  final bool compact;
  final bool dark;
  const _NewBadge({this.compact = false, this.dark = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 8,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF10B981) : const Color(0xFF3B82F6),
        borderRadius: BorderRadius.circular(999),
        border: compact ? Border.all(color: Colors.white, width: 1.2) : null,
        boxShadow: [
          BoxShadow(
            color: dark ? const Color(0x5510B981) : const Color(0x553B82F6),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Text(
        tr('newBadge'),
        style: TextStyle(
          color: dark ? const Color(0xFF03261C) : Colors.white,
          fontSize: compact ? 8 : 11,
          fontWeight: FontWeight.w800,
          height: 1.25,
        ),
      ),
    );
  }
}
