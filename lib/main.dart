import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:flutter_poolakey/flutter_poolakey.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

late SharedPreferences prefs;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  prefs = await SharedPreferences.getInstance();
  runApp(const App());
}

// نام برنامه پایین هر صفحه‌ی PDF و Word (کنار لوگو)
const kSignature = 'آزمون بساز';

Future<Uint8List?> loadLogo() async {
  try {
    return (await rootBundle.load('assets/logo.png')).buffer.asUint8List();
  } catch (_) {
    return null;
  }
}

const kBlue = Color(0xFF1565C0);
const kLabels = ['الف', 'ب', 'ج', 'د'];
const kLatin = ['A', 'B', 'C', 'D'];
const kCm = 28.3465; // هر سانتی‌متر چند پوینت

// ---------------- اعداد ----------------
// ارقام فارسی/عربی → لاتین برای PDF. جدول cmap مکِ فونت B Nazanin ارقام فارسی را ندارد
// و کتابخانه‌ی pdf آن را اشتباه می‌خواند؛ رقم لاتین در فونت همان شکل فارسی را دارد.
String pdfNum(String s) {
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  const ar = '٠١٢٣٤٥٦٧٨٩';
  final b = StringBuffer();
  for (final ch in s.split('')) {
    var i = fa.indexOf(ch);
    if (i < 0) i = ar.indexOf(ch);
    b.write(i < 0 ? ch : '$i');
  }
  return b.toString().replaceAll('٫', '/');
}

String fa(String s) {
  const e = '0123456789';
  const f = '۰۱۲۳۴۵۶۷۸۹';
  for (var i = 0; i < 10; i++) {
    s = s.replaceAll(e[i], f[i]);
  }
  return s;
}

// نقطه اعشار به اسلش تبدیل می‌شود: ۲/۵
String num2(double p) {
  final r = (p * 100).round() / 100; // حذف خطای اعشاری جمع نمرات
  final t = r % 1 == 0
      ? r.toInt().toString()
      : r.toString().replaceFirst(RegExp(r'0+$'), '');
  return fa(t).replaceAll('.', '/');
}

String toEn(String s) {
  const f = '۰۱۲۳۴۵۶۷۸۹';
  const a = '٠١٢٣٤٥٦٧٨٩';
  for (var i = 0; i < 10; i++) {
    s = s.replaceAll(f[i], '$i').replaceAll(a[i], '$i');
  }
  return s
      .replaceAll('٫', '.')
      .replaceAll('/', '.')
      .replaceAll(',', '.')
      .replaceAll('،', '.');
}

// جهت متن: فارسی/عربی راست‌به‌چپ، انگلیسی چپ‌به‌راست
bool isRtl(String s) {
  for (final r in s.runes) {
    if ((r >= 0x0600 && r <= 0x06FF) ||
        (r >= 0x0750 && r <= 0x077F) ||
        (r >= 0xFB50 && r <= 0xFDFF) ||
        (r >= 0xFE70 && r <= 0xFEFF)) {
      return true;
    }
    if ((r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A)) return false;
  }
  return true;
}

// ---------------- محدودیت رایگان و خرید از کافه‌بازار ----------------
const kFreeExams = 5;
// حالت تست: true = محدودیت ۳ ساخت رایگان برداشته می‌شود. قبل از انتشار false کنید.
const kTestMode = false;
const kProductId = 'premium_full';
const kBazaarKey =
    'MIHNMA0GCSqGSIb3DQEBAQUAA4G7ADCBtwKBrwC20MJaoLt95AGylGqEsm4zPphkWjbOAV3+M7Dft1cXEgrcIOz/awkVP3archjfG+ub9plvQLfstgLqttR3Zw5bP/e2ibmM8mFxrE+jWsm/sCJ6Gs1lyZ/S8BuYdzPoZRUfpNas1Avsn0FTGBmVLR3fSG3uWbxPLjMUeIencsOs67Jsgsv2Ew4mZMz4X9+/1CrTtNVZyIZsIW/UuyCPv8OC4S/cJA6FmCQavTC/tn0CAwEAAQ==';

class Lic {
  static const _kPrem = 'is_premium';
  static const _kUsed = 'used_exams';

  static bool get premium =>
      prefs.getString('session') == 'owner' || (prefs.getBool(_kPrem) ?? false);
  static Set<String> _used() => (prefs.getStringList(_kUsed) ?? []).toSet();
  static int get usedCount => _used().length;
  static int get left => math.max(0, kFreeExams - usedCount);

  // هر خروجی (PDF یا Word) یک ساخت حساب می‌شود، حتی اگر آزمون تکراری باشد
  static bool canExport(String id) =>
      kTestMode || premium || usedCount < kFreeExams;

  static Future<void> register(String id) async {
    if (premium) return;
    final u = _used()..add('$id|${DateTime.now().microsecondsSinceEpoch}');
    await prefs.setStringList(_kUsed, u.toList());
  }

  static Future<bool> _connect() async {
    final c = Completer<bool>();
    // فراخوانی connect را await نمی‌کنیم تا اگر کافه‌بازار پاسخ نداد، برنامه گیر نکند
    try {
      FlutterPoolakey.connect(
        kBazaarKey,
        onSucceed: () {
          if (!c.isCompleted) c.complete(true);
        },
        onFailed: () {
          if (!c.isCompleted) c.complete(false);
        },
        onDisconnected: () {},
      ).then<void>((_) {}, onError: (Object _) {
        if (!c.isCompleted) c.complete(false);
      });
    } catch (_) {
      return false;
    }
    return c.future.timeout(const Duration(seconds: 12), onTimeout: () => false);
  }

  static Future<void> _disconnect() async {
    try {
      await FlutterPoolakey.disconnect();
    } catch (_) {}
  }

  // null یعنی خرید موفق بود؛ در غیر این صورت متن خطا
  static Future<String?> buy() async {
    if (!await _connect()) {
      return 'اتصال به کافه‌بازار برقرار نشد. کافه‌بازار باید نصب، به‌روز و با حساب شما وارد شده باشد و برنامه با همان نام بسته و امضای نسخه‌ی آپلودشده در پیشخان نصب شده باشد.';
    }
    try {
      await FlutterPoolakey.purchase(kProductId);
      await prefs.setBool(_kPrem, true);
      return null;
    } catch (e) {
      // اگر قبلاً خریده شده باشد، خرید دوباره خطا می‌دهد؛ مالکیت را بررسی می‌کنیم
      try {
        final p = await FlutterPoolakey.queryPurchasedProduct(kProductId);
        if (p != null) {
          await prefs.setBool(_kPrem, true);
          return null;
        }
      } catch (_) {}
      return 'خرید کامل نشد (لغو شد یا محصول «$kProductId» در کافه‌بازار فعال نیست).';
    } finally {
      await _disconnect();
    }
  }

  static Future<bool> restore() async {
    if (!await _connect()) return false;
    try {
      final p = await FlutterPoolakey.queryPurchasedProduct(kProductId);
      if (p != null) {
        await prefs.setBool(_kPrem, true);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      await _disconnect();
    }
  }
}

// ---------------- حساب کاربری ----------------
const kSalt = 'azmoon-besaz|';
const kAdminEmailHash =
    '7d1d80643d8c7ef1e91ea9240b7ac321524c1231e357c08ef04d5108c13aff18';
const kAdminPassHash =
    '8c55c67afba77902ef01876e781c027ba8559f5ad0185346a7efd321f8c72341';

const kOwnerUserHash =
    'a3eef4c63c2730a3775b80757a7a1b62aecadba47f2a68fee5f0c63bb5628a4a';
const kOwnerPassHash =
    '8c55c67afba77902ef01876e781c027ba8559f5ad0185346a7efd321f8c72341';

String sha(String s) => sha256.convert(utf8.encode('$kSalt$s')).toString();

class AppUser {
  String first, last, username, mobile, email, salt, hash, created;
  AppUser({
    required this.first,
    required this.last,
    required this.username,
    required this.mobile,
    required this.email,
    required this.salt,
    required this.hash,
    required this.created,
  });
  String get full => '$first $last';
  Map<String, dynamic> toJson() => {
        'first': first,
        'last': last,
        'username': username,
        'mobile': mobile,
        'email': email,
        'salt': salt,
        'hash': hash,
        'created': created,
      };
  factory AppUser.fromJson(Map<String, dynamic> j) => AppUser(
        first: j['first'] ?? '',
        last: j['last'] ?? '',
        username: j['username'] ?? '',
        mobile: j['mobile'] ?? '',
        email: j['email'] ?? '',
        salt: j['salt'] ?? '',
        hash: j['hash'] ?? '',
        created: j['created'] ?? '',
      );
}

List<AppUser> loadUsers() {
  final raw = prefs.getString('users');
  if (raw == null) return [];
  return (jsonDecode(raw) as List).map((e) => AppUser.fromJson(e)).toList();
}

void saveUsers(List<AppUser> l) =>
    prefs.setString('users', jsonEncode(l.map((e) => e.toJson()).toList()));

Future<void> openUrl(BuildContext c, String url) async {
  try {
    final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    if (!ok) throw Exception('x');
  } catch (_) {
    if (c.mounted) {
      ScaffoldMessenger.of(c)
          .showSnackBar(const SnackBar(content: Text('باز کردن لینک ممکن نشد')));
    }
  }
}

// ---------------- انتخاب تصویر (هر فرمتی) ----------------
Future<String?> pickImage() async {
  final x = await ImagePicker()
      .pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 85);
  if (x == null) return null;
  Uint8List bytes = await x.readAsBytes();
  var ext = 'png';
  final isJpg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8;
  final isPng = bytes.length > 3 && bytes[0] == 0x89 && bytes[1] == 0x50;
  if (isJpg) {
    ext = 'jpg';
  } else if (!isPng) {
    final im = await decodeImageFromList(bytes);
    final bd = await im.toByteData(format: ui.ImageByteFormat.png);
    if (bd == null) return null;
    bytes = bd.buffer.asUint8List();
  }
  final dir = await getApplicationDocumentsDirectory();
  final path = '${dir.path}/img_${DateTime.now().microsecondsSinceEpoch}.$ext';
  await File(path).writeAsBytes(bytes, flush: true);
  return path;
}

Future<Size?> imgSize(String path) async {
  try {
    final im = await decodeImageFromList(await File(path).readAsBytes());
    return Size(im.width.toDouble(), im.height.toDouble());
  } catch (_) {
    return null;
  }
}

class Fx {
  final Uint8List bytes;
  final double w, h;
  final bool rtl; // خط حاوی فارسی است → راست‌چین
  Fx(this.bytes, this.w, this.h, {this.rtl = false});
}

class QFx {
  final List<Fx> formulas; // فرمول‌های جداگانه‌ی قدیمی
  final Map<int, Fx> lines; // خطوط متن سؤال که فرمول درون‌خطی دارند
  QFx(this.formulas, this.lines);
}

const kFxScale = 13 / 30;

// ---------------- فرمول درون‌خطی و متن فارسی ----------------
const kFxFont = 'FxFont';
Future<void>? _fxFontFuture;
Future<void> ensureFxFont() => _fxFontFuture ??= _loadFxFont();

Future<void> _loadFxFont() async {
  final loader = FontLoader(kFxFont);
  var ok = false;
  for (final a in ['assets/fonts/BNazanin.ttf', 'assets/fonts/Vazir.ttf']) {
    try {
      final d = await rootBundle.load(a);
      loader.addFont(Future.value(d));
      ok = true;
      break;
    } catch (_) {}
  }
  if (ok) {
    try {
      await loader.load();
    } catch (_) {}
  }
}

final _faRun = RegExp(
    r'[\u0600-\u06FF\u200c\u200f]+(?:[ \u00a0]+[\u0600-\u06FF\u200c\u200f]+)*');

bool hasPersian(String s) => RegExp(r'[\u0600-\u06FF]').hasMatch(s);

// جداسازی متن سؤال به بخش‌های عادی و فرمول ($...$)
List<(bool, String)> splitDollar(String s) {
  final out = <(bool, String)>[];
  var i = 0;
  while (i < s.length) {
    final a = s.indexOf(r'$', i);
    if (a < 0) break;
    final b = s.indexOf(r'$', a + 1);
    if (b < 0) break;
    out.add((false, s.substring(i, a)));
    out.add((true, s.substring(a + 1, b)));
    i = b + 1;
  }
  out.add((false, s.substring(i)));
  return out.where((e) => e.$2.trim().isNotEmpty).toList();
}

bool hasMathMark(String line) => splitDollar(line).any((e) => e.$1);

bool lineRtl(String line) =>
    isRtl(splitDollar(line).where((e) => !e.$1).map((e) => e.$2).join(' '));

// ساخت ویجت یک خط: کلمات فارسی با متن عادی (راست‌چین و متصل)، فرمول‌ها با Math
Widget fxLineWidget(String src,
    {required bool textMode,
    double fs = 30,
    double? maxW,
    bool justify = false,
    double? boxW}) {
  if (justify && textMode) {
    final cells = splitCells(src);
    if (cells.length > 1) {
      return Directionality(
        textDirection: lineRtl(src) ? TextDirection.rtl : TextDirection.ltr,
        child: SizedBox(
          width: boxW ?? 1100,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final c in cells) fxLineWidget(c, textMode: true, fs: fs)
            ],
          ),
        ),
      );
    }
  }
  final parts = textMode ? splitDollar(src) : <(bool, String)>[(true, src)];
  final rtl = textMode ? lineRtl(src) : hasPersian(src);
  final kids = <Widget>[];

  Widget mathW(String t) => Directionality(
        textDirection: TextDirection.ltr,
        child: Math.tex(t, textStyle: TextStyle(fontSize: fs, color: Colors.black)),
      );

  void word(String w) => kids.add(Text(w,
      textDirection: isRtl(w) ? TextDirection.rtl : TextDirection.ltr,
      style: TextStyle(
          fontSize: fs,
          color: Colors.black,
          fontFamily: kFxFont,
          height: 1.2,
          decoration: TextDecoration.none)));

  void words(String t) {
    // فاصله‌های پشت‌سرهم (دو اسپیس یا Tab) به صورت فضای خالی حفظ می‌شوند
    for (final m in RegExp(r'[^ \u00a0\t]+|[ \u00a0\t]+').allMatches(t)) {
      final tok = m.group(0)!;
      final c0 = tok[0];
      if (c0 == ' ' || c0 == '\u00a0' || c0 == '\t') {
        var units = 0;
        for (final ch in tok.split('')) {
          units += ch == '\t' ? 4 : 1;
        }
        if (units >= 2) kids.add(SizedBox(width: fs * 0.3 * (units - 1)));
      } else {
        word(tok);
      }
    }
  }

  void mathSeg(String m) {
    if (!m.contains(r'\')) {
      // فرمول ساده (بدون LaTeX) با رندر اختصاصی
      kids.add(mathLinear(m.trim(), fs));
      return;
    }
    var last = 0;
    for (final mt in _faRun.allMatches(m)) {
      final pre = m.substring(last, mt.start).trim();
      if (pre.isNotEmpty) kids.add(mathW(pre));
      words(mt.group(0)!);
      last = mt.end;
    }
    final tail = m.substring(last).trim();
    if (tail.isNotEmpty) kids.add(mathW(tail));
  }

  for (final p in parts) {
    if (p.$1) {
      mathSeg(p.$2);
    } else {
      words(p.$2);
    }
  }

  if (kids.isEmpty) return const SizedBox.shrink();
  Widget child;
  if (kids.length == 1) {
    child = kids.first;
  } else {
    child = Wrap(
      spacing: fs * 0.3,
      runSpacing: fs * 0.2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: kids,
    );
    if (maxW != null) child = ConstrainedBox(constraints: BoxConstraints(maxWidth: maxW), child: child);
  }
  return Directionality(
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr, child: child);
}

// ==================== فرمول ساده (بدون کد LaTeX) ====================
// کسر: a/b یا (x+1)/(2)   توان: x^2 یا x^(n+1)   اندیس: x_1   ریشه: √(x)
// نمادها (≤ ≥ < > ∈ ∪ ...) و کروشه [ ] و آکولاد { } همان‌طور که نوشته می‌شوند؛
// کلمات فارسی هم در هر جای فرمول (حتی صورت و مخرج کسر) مجازند.
abstract class MNode {}

class MText extends MNode {
  final String s;
  MText(this.s);
}

class MFrac extends MNode {
  final List<MNode> a, b;
  MFrac(this.a, this.b);
}

class MSqrt extends MNode {
  final List<MNode> a;
  MSqrt(this.a);
}

class MGroup extends MNode {
  final String o, c;
  final List<MNode> a;
  MGroup(this.o, this.c, this.a);
}

class MScript extends MNode {
  final MNode base;
  List<MNode>? sup;
  List<MNode>? sub;
  MScript(this.base);
}

const _mSupMap = {
  '⁰': '0', '¹': '1', '²': '2', '³': '3', '⁴': '4', '⁵': '5', '⁶': '6',
  '⁷': '7', '⁸': '8', '⁹': '9', '⁺': '+', '⁻': '-', 'ⁿ': 'n',
};
const _mSubMap = {
  '₀': '0', '₁': '1', '₂': '2', '₃': '3', '₄': '4', '₅': '5', '₆': '6',
  '₇': '7', '₈': '8', '₉': '9',
};

// تبدیل بالانویس/زیرنویس یونیکد (x² ، x₁) به ^( ) و _( )
String _mPre(String s) {
  final b = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final ch = s[i];
    if (_mSupMap.containsKey(ch)) {
      final t = StringBuffer();
      while (i < s.length && _mSupMap.containsKey(s[i])) {
        t.write(_mSupMap[s[i]]);
        i++;
      }
      b.write('^($t)');
    } else if (_mSubMap.containsKey(ch)) {
      final t = StringBuffer();
      while (i < s.length && _mSubMap.containsKey(s[i])) {
        t.write(_mSubMap[s[i]]);
        i++;
      }
      b.write('_($t)');
    } else {
      b.write(ch);
      i++;
    }
  }
  return b.toString();
}

class _MP {
  final String s;
  int i = 0;
  _MP(this.s);

  static const _open = {'(': ')', '[': ']', '{': '}'};
  static final _opRun = RegExp(r'[0-9A-Za-z\u0600-\u06FF.]');
  static final _trailRun = RegExp(r'[0-9A-Za-z\u0600-\u06FF.]+$');
  static final _digit = RegExp(r'[0-9\u06F0-\u06F9\u0660-\u0669]');
  static final _baseTail = RegExp(r'[0-9\u06F0-\u06F9\u0660-\u0669]+$|\S$');

  List<MNode> parseSeq([String? closer]) {
    final out = <MNode>[];
    final buf = StringBuffer();
    void flush() {
      if (buf.isNotEmpty) {
        out.add(MText(buf.toString()));
        buf.clear();
      }
    }

    while (i < s.length) {
      final c = s[i];
      if (closer != null && c == closer) break;
      if (_open.containsKey(c)) {
        flush();
        i++;
        final close = _open[c]!;
        final inner = parseSeq(close);
        if (i < s.length && s[i] == close) i++;
        out.add(MGroup(c, close, inner));
        continue;
      }
      if (c == '|' && s.indexOf('|', i + 1) >= 0) {
        // قدر مطلق: |x|
        flush();
        i++;
        final inner = parseSeq('|');
        if (i < s.length && s[i] == '|') i++;
        out.add(MGroup('|', '|', inner));
        continue;
      }
      if (c == '√') {
        flush();
        i++;
        out.add(MSqrt(parseOperand()));
        continue;
      }
      if (c == '/') {
        flush();
        List<MNode>? numer;
        if (out.isNotEmpty) {
          final last = out.last;
          if (last is MText) {
            final m = _trailRun.firstMatch(last.s);
            if (m != null) {
              out.removeLast();
              final head = last.s.substring(0, m.start);
              if (head.isNotEmpty) out.add(MText(head));
              numer = [MText(m.group(0)!)];
            }
          } else if (last is MGroup && last.o == '(') {
            out.removeLast();
            numer = last.a;
          } else {
            out.removeLast();
            numer = [last];
          }
        }
        i++;
        if (numer == null) {
          out.add(MText('/'));
          continue;
        }
        out.add(MFrac(numer, parseOperand()));
        continue;
      }
      if (c == '^' || c == '_') {
        flush();
        MNode base = MText('');
        if (out.isNotEmpty) {
          final last = out.last;
          if (last is MText) {
            final m = _baseTail.firstMatch(last.s);
            if (m != null) {
              out.removeLast();
              final head = last.s.substring(0, m.start);
              if (head.isNotEmpty) out.add(MText(head));
              base = MText(m.group(0)!);
            }
          } else {
            out.removeLast();
            base = last;
          }
        }
        out.add(applyScripts(base));
        continue;
      }
      buf.write(c);
      i++;
    }
    flush();
    return out;
  }

  // یک «عملوند»: گروه پرانتزی، یا دنباله‌ای از حرف/رقم/کلمه
  List<MNode> parseOperand() {
    if (i >= s.length) return [];
    final c = s[i];
    if (c == '(') {
      i++;
      final inner = parseSeq(')');
      if (i < s.length && s[i] == ')') i++;
      if (i < s.length && (s[i] == '^' || s[i] == '_')) {
        return [applyScripts(MGroup('(', ')', inner))];
      }
      return inner;
    }
    if (_open.containsKey(c)) {
      i++;
      final close = _open[c]!;
      final inner = parseSeq(close);
      if (i < s.length && s[i] == close) i++;
      return [applyScripts(MGroup(c, close, inner))];
    }
    if (c == '|' && s.indexOf('|', i + 1) >= 0) {
      i++;
      final inner = parseSeq('|');
      if (i < s.length && s[i] == '|') i++;
      return [applyScripts(MGroup('|', '|', inner))];
    }
    final b = StringBuffer();
    while (i < s.length && _opRun.hasMatch(s[i])) {
      b.write(s[i]);
      i++;
    }
    if (b.isEmpty) return [];
    return [applyScripts(MText(b.toString()))];
  }

  MNode applyScripts(MNode base) {
    MScript? sc = base is MScript ? base : null;
    while (i < s.length && (s[i] == '^' || s[i] == '_')) {
      final isSup = s[i] == '^';
      i++;
      final arg = parseScriptArg();
      sc ??= MScript(base);
      if (isSup) {
        sc.sup = arg;
      } else {
        sc.sub = arg;
      }
    }
    return sc ?? base;
  }

  List<MNode> parseScriptArg() {
    if (i >= s.length) return [];
    if (s[i] == '(') {
      i++;
      final inner = parseSeq(')');
      if (i < s.length && s[i] == ')') i++;
      return inner;
    }
    final b = StringBuffer();
    if (s[i] == '-' || s[i] == '+') {
      b.write(s[i]);
      i++;
    }
    if (i < s.length && _digit.hasMatch(s[i])) {
      while (i < s.length && _digit.hasMatch(s[i])) {
        b.write(s[i]);
        i++;
      }
    } else if (i < s.length && RegExp(r'[A-Za-z\u0621-\u064A]').hasMatch(s[i])) {
      b.write(s[i]);
      i++;
    }
    return b.isEmpty ? [] : [MText(b.toString())];
  }
}

// کلمات فارسی (با حروف؛ ارقام جزو آن نیستند تا فرمول‌های عددی تکه‌تکه نشوند)
final _mFa = RegExp(
    r'[\u0621-\u064A\u066E-\u06D5\u06FA-\u06FF\u200c]+(?:[ \u00a0]+[\u0621-\u064A\u066E-\u06D5\u06FA-\u06FF\u200c]+)*');

class _RadPainter extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    final p = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeJoin = StrokeJoin.miter;
    final w = s.width, h = s.height;
    final path = Path()
      ..moveTo(0, h * 0.62)
      ..lineTo(w * 0.28, h * 0.55)
      ..lineTo(w * 0.62, h - 1)
      ..lineTo(w, 1.0);
    c.drawPath(path, p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

TextStyle _mStyle(double fs) => TextStyle(
    fontSize: fs,
    color: Colors.black,
    fontFamily: kFxFont,
    height: 1.2,
    decoration: TextDecoration.none);

// نمایش بخش غیرفارسی فرمول با همان فونت ریاضی (KaTeX)؛
// ارقام فارسی (مثلاً ۲x+۳) جدا و با فونت فارسی چاپ می‌شوند و بقیه با KaTeX
final _mNum = RegExp(
    r'[\u06F0-\u06F9\u0660-\u0669]+(?:[.\u066B][\u06F0-\u06F9\u0660-\u0669]+)?');

Widget _mTexPlain(String t, double fs, {bool pad = false}) {
  if (t.trim().isEmpty) return SizedBox(width: fs * 0.3);
  final tex = t
      .trim()
      .replaceAll('{', r'\{')
      .replaceAll('}', r'\}')
      .replaceAll('%', r'\%')
      .replaceAll('#', r'\#')
      .replaceAll('&', r'\&');
  final w = Directionality(
    textDirection: TextDirection.ltr,
    child: Math.tex(
      tex,
      textStyle: TextStyle(fontSize: fs, color: Colors.black),
      onErrorFallback: (_) =>
          Text(t.trim(), style: _mStyle(fs), textDirection: TextDirection.ltr),
    ),
  );
  return pad ? Padding(padding: EdgeInsets.symmetric(horizontal: fs * 0.1), child: w) : w;
}

Widget _mTex(String t, double fs) {
  if (t.trim().isEmpty) return SizedBox(width: fs * 0.3);
  if (!_mNum.hasMatch(t)) return _mTexPlain(t, fs);
  final kids = <Widget>[];
  var last = 0;
  for (final m in _mNum.allMatches(t)) {
    if (m.start > last) {
      kids.add(_mTexPlain(t.substring(last, m.start), fs, pad: true));
    }
    kids.add(Text(m.group(0)!,
        style: _mStyle(fs), textDirection: TextDirection.ltr));
    last = m.end;
  }
  if (last < t.length) kids.add(_mTexPlain(t.substring(last), fs, pad: true));
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: kids),
  );
}

Widget _mSlot(List<MNode> n, double fs) => n.isEmpty
    ? SizedBox(width: fs * 0.5, height: fs * 0.9)
    : _mSeq(n, fs);

Widget _mNode(MNode n, double fs) {
  if (n is MFrac) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: fs * 0.12),
      child: IntrinsicWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: _mSlot(n.a, fs)),
            Container(
                height: 1.4,
                margin: const EdgeInsets.symmetric(vertical: 2),
                color: Colors.black),
            Center(child: _mSlot(n.b, fs)),
          ],
        ),
      ),
    );
  }
  if (n is MSqrt) {
    return IntrinsicHeight(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: fs * 0.55, child: CustomPaint(painter: _RadPainter())),
          Container(
            padding: const EdgeInsets.fromLTRB(3, 2, 3, 0),
            decoration: const BoxDecoration(
                border: Border(top: BorderSide(width: 1.4, color: Colors.black))),
            child: _mSlot(n.a, fs),
          ),
        ],
      ),
    );
  }
  if (n is MGroup && n.o == '|') {
    // قدر مطلق: خط‌های عمودی به اندازه‌ی ارتفاع محتوا
    Widget bar() => Container(
        width: 1.4,
        margin: EdgeInsets.symmetric(horizontal: fs * 0.05),
        color: Colors.black);
    return IntrinsicHeight(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          bar(),
          Padding(
              padding: EdgeInsets.symmetric(horizontal: fs * 0.08, vertical: 1),
              child: _mSlot(n.a, fs)),
          bar(),
        ],
      ),
    );
  }
  if (n is MGroup) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _mTex(n.o, fs),
      if (n.a.isNotEmpty) _mSeq(n.a, fs),
      _mTex(n.c, fs),
    ]);
  }
  if (n is MScript) {
    final small = fs * 0.7;
    final gap = fs * 0.55;
    final side = <Widget>[];
    if (n.sup != null) side.add(_mSeq(n.sup!, small));
    if (n.sup != null && n.sub != null) {
      side.add(SizedBox(height: fs * 0.1));
    } else {
      side.add(SizedBox(height: n.sup != null ? gap : 0));
    }
    if (n.sub != null) {
      if (n.sup == null) side.add(SizedBox(height: gap));
      side.add(_mSeq(n.sub!, small));
    }
    // اگر پایه خالی باشد (مثل ^14_6C) بالانویس/زیرنویس سمت چپ نماد قرار می‌گیرد
    final pre = n.base is MText && (n.base as MText).s.isEmpty;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (!pre) _mNode(n.base, fs),
        Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment:
                pre ? CrossAxisAlignment.end : CrossAxisAlignment.center,
            children: side),
      ],
    );
  }
  return _mTex((n as MText).s, fs);
}

// ساخت یک دنباله: بخش‌های فرمولی چپ‌به‌راست، کلمات فارسی راست‌به‌چپ
Widget _mSeq(List<MNode> nodes, double fs) {
  final units = <(bool, Widget)>[]; // (فارسی؟، ویجت)
  var hasFa = false;
  for (final n in nodes) {
    if (n is MText) {
      var last = 0;
      for (final m in _mFa.allMatches(n.s)) {
        if (m.start > last) {
          units.add((false, _mTex(n.s.substring(last, m.start), fs)));
        }
        units.add((true, Text(m.group(0)!.trim(),
            style: _mStyle(fs), textDirection: TextDirection.rtl)));
        hasFa = true;
        last = m.end;
      }
      if (last < n.s.length) {
        units.add((false, _mTex(n.s.substring(last), fs)));
      }
    } else {
      units.add((false, _mNode(n, fs)));
    }
  }
  Widget ltrRow(List<Widget> w) => Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: w),
      );
  if (!hasFa) return ltrRow([for (final u in units) u.$2]);
  // گروه‌بندی بخش‌های غیرفارسیِ پشت‌سرهم در یک ردیف چپ‌به‌راست
  final out = <Widget>[];
  var run = <Widget>[];
  void endRun() {
    if (run.isNotEmpty) {
      out.add(ltrRow(run));
      run = <Widget>[];
    }
  }

  for (final u in units) {
    if (u.$1) {
      endRun();
      out.add(u.$2);
    } else {
      run.add(u.$2);
    }
  }
  endRun();
  return Directionality(
    textDirection: TextDirection.rtl,
    child: Wrap(
      textDirection: TextDirection.rtl,
      spacing: fs * 0.3,
      runSpacing: fs * 0.2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: out,
    ),
  );
}

Widget mathLinear(String src, double fs) {
  final nodes = _MP(_mPre(src)).parseSeq();
  return _mSeq(nodes, fs);
}

// ---------------- قالب‌بندی متن سؤال ----------------
// بولد: **متن**   اندازه‌ی فونت: [16]   چیدمان خط: [r] راست  [c] وسط  [l] چپ  [j] پخش در عرض
// (علامت‌ها در ابتدای خط‌اند و در خروجی نمایش داده نمی‌شوند)
final _optRe = RegExp(r'^\s*(?:\[(?:\d{1,2}|[rclj])\]\s?)+');

double? lineSize(String l) {
  final m = _optRe.firstMatch(l);
  if (m == null) return null;
  final n = RegExp(r'\[(\d{1,2})\]').firstMatch(m.group(0)!);
  if (n == null) return null;
  final v = double.tryParse(n.group(1)!);
  return v == null ? null : v.clamp(8.0, 40.0).toDouble();
}

String lineAlign(String l) {
  final m = _optRe.firstMatch(l);
  if (m == null) return '';
  final a = RegExp(r'\[([rclj])\]').firstMatch(m.group(0)!);
  return a?.group(1) ?? '';
}

String stripSize(String l) => l.replaceFirst(_optRe, '');

String composeLine(String body, double? size, String align) {
  if (body.trim().isEmpty) return body;
  final p = StringBuffer();
  if (size != null) p.write('[${size.round()}] ');
  if (align.isNotEmpty) p.write('[$align] ');
  return '$p$body';
}

// جدا کردن «خانه‌ها» (مثلاً گزینه‌ها): هر جا دو فاصله یا بیشتر / Tab (بیرون از $...$)
List<String> splitCells(String s) {
  final out = <String>[];
  final cur = StringBuffer();
  var inDollar = false;
  var i = 0;
  bool isSp(String c) => c == ' ' || c == '\t' || c == '\u00a0';
  while (i < s.length) {
    final ch = s[i];
    if (ch == r'$') {
      inDollar = !inDollar;
      cur.write(ch);
      i++;
      continue;
    }
    if (!inDollar && isSp(ch)) {
      var j = i;
      var units = 0;
      while (j < s.length && isSp(s[j])) {
        units += s[j] == '\t' ? 4 : 1;
        j++;
      }
      if (units >= 2) {
        if (cur.toString().trim().isNotEmpty) out.add(cur.toString().trim());
        cur.clear();
        i = j;
        continue;
      }
    }
    cur.write(ch);
    i++;
  }
  if (cur.toString().trim().isNotEmpty) out.add(cur.toString().trim());
  return out;
}

// جداسازی خط به بخش‌های (متن، بولد؟)
List<(String, bool)> boldSpans(String l) {
  final parts = l.split('**');
  final out = <(String, bool)>[];
  for (var i = 0; i < parts.length; i++) {
    if (parts[i].isEmpty) continue;
    out.add((parts[i], i.isOdd));
  }
  return out;
}

// متن ساده‌ی خط بدون علامت‌های قالب‌بندی
String stripFmt(String l) => stripSize(l).replaceAll('**', '');

String plainText(String t) => t.split('\n').map(stripFmt).join('\n');

// ---------------- مدل سؤال ----------------
class Q {
  String type; // mc, tf, desc
  String text;
  String formula;
  List<String> options;
  double points;
  String? image;
  double imgW;
  double imgH;
  String imgAlign; // l, c, r
  int lines; // تعداد خط پاسخ (تشریحی)
  bool imgManual; // تغییر دستی اندازه‌ی تصویرِ سؤال تصویری
  Q({
    required this.type,
    required this.text,
    this.formula = '',
    List<String>? options,
    this.points = 1,
    this.image,
    this.imgW = 10,
    this.imgH = 6,
    this.imgAlign = 'c',
    this.lines = 0,
    this.imgManual = false,
  }) : options = options ?? ['', '', '', ''];
  Map<String, dynamic> toJson() => {
        'type': type,
        'text': text,
        'formula': formula,
        'options': options,
        'points': points,
        'image': image,
        'imgW': imgW,
        'imgH': imgH,
        'imgAlign': imgAlign,
        'lines': lines,
        'imgManual': imgManual,
      };
  factory Q.fromJson(Map<String, dynamic> j) => Q(
        type: j['type'] == 'tf' ? 'desc' : j['type'],
        text: j['text'] ?? '',
        formula: j['formula'] ?? '',
        options: List<String>.from(j['options']),
        points: (j['points'] as num).toDouble(),
        image: j['image'],
        imgW: (j['imgW'] as num?)?.toDouble() ?? 10,
        imgH: (j['imgH'] as num?)?.toDouble() ?? 6,
        imgAlign: j['imgAlign'] ?? 'c',
        lines: (j['lines'] as num?)?.toInt() ?? 0,
        imgManual: j['imgManual'] == true,
      );
}

// ---------------- مدل سربرگ ----------------
const hdrLabels = {
  'bism': 'عبارت بالای برگه',
  'ministry': 'وزارت',
  'province': 'اداره کل آموزش و پرورش استان',
  'district': 'مدیریت آموزش و پرورش شهرستان',
  'school': 'نام آموزشگاه',
  'level': 'مقطع',
  'subject': 'درس',
  'grade': 'پایه',
  'teacher': 'نام دبیر',
  'round': 'نوبت امتحان',
  'date': 'تاریخ امتحان',
  'duration': 'زمان پاسخگویی (مثلاً ۶۰ دقیقه)',
  'start': 'ساعت شروع',
  'pages': 'تعداد صفحه',
};

const hdrExtraKeys = ['htype', 'logo', 'logoSize'];

const hdrDefaults = {
  'htype': 'full',
  'logoSize': '60',
  'bism': 'بسمه تعالی',
  'ministry': 'وزارت آموزش و پرورش',
  'province': 'اداره کل آموزش و پرورش استان ......',
  'district': 'مدیریت آموزش و پرورش شهرستان ......',
  'level': 'متوسطه دوره اول',
};

class Hdr {
  final Map<String, String> m;
  Hdr([Map<String, String>? v])
      : m = {
          for (final k in [...hdrLabels.keys, ...hdrExtraKeys])
            k: v?[k] ?? hdrDefaults[k] ?? ''
        };
  String operator [](String k) => m[k] ?? '';
  Map<String, dynamic> toJson() => m;
  factory Hdr.fromJson(Map<String, dynamic> j) {
    final v = <String, String>{};
    for (final k in [...hdrLabels.keys, ...hdrExtraKeys]) {
      if (j[k] is String) v[k] = j[k] as String;
    }
    if (!v.containsKey('school') && j['org'] is String) {
      v['school'] = j['org'] as String;
    }
    return Hdr(v);
  }

  String get type => ['full', 'mid', 'official', 'seal'].contains(this['htype'])
      ? this['htype']
      : 'full';
  double get logoSize =>
      (double.tryParse(this['logoSize']) ?? 60).clamp(30.0, 140.0).toDouble();

  // سربرگ میان‌ترم: دو ردیف سه‌خانه‌ای (به ترتیب از راست)
  List<List<String>> get midRows => [
        [
          'نام و نام خانوادگی: ........................',
          'مدرسه: ${this['school'].isEmpty ? '..........' : this['school']}',
          'کلاس: ${this['grade'].isEmpty ? '......' : this['grade']}',
        ],
        [
          'نام درس: ${this['subject'].isEmpty ? '..........' : this['subject']}',
          'تاریخ: ${this['date'].isEmpty ? '..........' : this['date']}',
          'دبیر: ${this['teacher'].isEmpty ? '..........' : this['teacher']}',
        ],
      ];

  List<String> get midLines => [
        this['bism'],
        this['ministry'],
        this['province'],
        this['district'],
        'آموزشگاه: ${this['school'].isEmpty ? '........' : this['school']}',
        this['level'],
        if (this['subject'].isNotEmpty) 'درس: ${this['subject']}',
      ].where((e) => e.isNotEmpty).toList();

  List<String> get rightRows => [
        'نام و نام خانوادگی: ................',
        'نام پدر: ................',
        'شماره دانش‌آموزی: ................',
        'نام کلاس: ................',
        'پایه: ${this['grade']}      نام دبیر: ${this['teacher']}',
      ];

  // ---- سربرگ با مهر آموزشگاه و کادر تصحیح ----
  List<String> sealRight() => [
        'نام :',
        'نام خانوادگی :',
        'نام پدر :',
        'نام درس : ${this['subject']}',
        'پایه : ${this['grade']}${this['level'].isEmpty ? '' : ' (${this['level']})'}',
      ];

  List<String> sealLeft(int n) => [
        'تاریخ امتحان : ${this['date']}',
        'ساعت شروع : ${this['start']}',
        'مدت امتحان : ${this['duration']}',
        'تعداد سوال : ${fa('$n')}',
        'تعداد صفحه : ${this['pages']}',
      ];

  List<String> get sealMid => [
        this['bism'],
        this['province'],
        this['district'],
        this['school'],
        this['round'],
      ];

  List<String> get leftRows => [
        'نوبت امتحان: ${this['round']}',
        'تاریخ امتحان: ${this['date']}',
        'زمان پاسخگویی: ${this['duration']}',
        'ساعت شروع: ${this['start']}',
        'تعداد صفحه: ${this['pages']}',
      ];
}

String typeName(String t) =>
    t == 'mc' ? 'چهارگزینه‌ای' : (t == 'tf' ? 'صحیح/غلط' : 'تشریحی');

// ---------------- ابزارهای Word ----------------
String esc(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

String rp(String s, {int sz = 22, bool b = false, bool rtl = true}) =>
    '<w:r><w:rPr><w:rFonts w:ascii="Tahoma" w:hAnsi="Tahoma" w:cs="Tahoma"/>'
    '${b ? '<w:b/><w:bCs/>' : ''}<w:sz w:val="$sz"/><w:szCs w:val="$sz"/>${rtl ? '<w:rtl/>' : ''}</w:rPr>'
    '<w:t xml:space="preserve">${esc(s)}</w:t></w:r>';

String pp(String inner,
        {bool center = false, bool rtl = true, String? jc}) =>
    '<w:p><w:pPr>${rtl ? '<w:bidi/>' : ''}<w:spacing w:before="40" w:after="40"/>'
    '${jc != null ? '<w:jc w:val="$jc"/>' : (center ? '<w:jc w:val="center"/>' : '')}</w:pPr>$inner</w:p>';

String ruledLine() =>
    '<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="4" w:space="1" w:color="999999"/>'
    '<w:between w:val="single" w:sz="4" w:space="1" w:color="999999"/></w:pBdr>'
    '<w:spacing w:before="200" w:after="0"/></w:pPr></w:p>';

String tcX(String inner, int w,
        {String vm = '', bool td = false, String va = 'top'}) =>
    '<w:tc><w:tcPr><w:tcW w:w="$w" w:type="dxa"/>$vm'
    '${td ? '<w:textDirection w:val="btLr"/>' : ''}<w:vAlign w:val="$va"/></w:tcPr>$inner</w:tc>';

String trX(String cells, {int h = 0}) =>
    '<w:tr>${h > 0 ? '<w:trPr><w:cantSplit/><w:trHeight w:val="$h" w:hRule="atLeast"/></w:trPr>' : ''}$cells</w:tr>';

String tblPr(int inner) =>
    '<w:tblPr><w:bidiVisual/><w:tblW w:w="11340" w:type="dxa"/><w:tblBorders>'
    '<w:top w:val="single" w:sz="18" w:space="0" w:color="000000"/>'
    '<w:left w:val="single" w:sz="18" w:space="0" w:color="000000"/>'
    '<w:bottom w:val="single" w:sz="18" w:space="0" w:color="000000"/>'
    '<w:right w:val="single" w:sz="18" w:space="0" w:color="000000"/>'
    '<w:insideH w:val="single" w:sz="$inner" w:space="0" w:color="000000"/>'
    '<w:insideV w:val="single" w:sz="$inner" w:space="0" w:color="000000"/>'
    '</w:tblBorders><w:tblLayout w:type="fixed"/></w:tblPr>';

int fitSz(String s, int sz, int n) =>
    s.length <= n ? sz : math.max(12, (sz * n / s.length).floor());

PreferredSizeWidget bar(String t, {List<Widget>? actions}) => AppBar(
      foregroundColor: Colors.white,
      title: Text(t, style: const TextStyle(fontWeight: FontWeight.bold)),
      flexibleSpace: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(colors: [Color(0xFF1E88E5), Color(0xFF0D47A1)]),
        ),
      ),
      actions: actions,
    );

Widget actBtn(IconData i, String label, VoidCallback f) => InkWell(
      onTap: f,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(i, size: 24, color: Colors.white),
            const SizedBox(height: 2),
            Text(label,
                style: const TextStyle(
                    color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );

Widget field(TextEditingController c, String label,
        {int lines = 1, TextInputType? kb, void Function(String)? onChanged}) =>
    Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: c,
        minLines: lines,
        maxLines: lines + 3,
        keyboardType: kb,
        onChanged: onChanged,
        decoration: InputDecoration(
          filled: true,
          fillColor: Colors.white,
          labelText: label,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    );

// ---------------- برنامه ----------------
class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'آزمون بساز',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: kBlue),
        scaffoldBackgroundColor: const Color(0xFFEAF2FF),
      ),
      builder: (c, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const Root(),
    );
  }
}

class Root extends StatefulWidget {
  const Root({super.key});
  @override
  State<Root> createState() => _RootState();
}

class _RootState extends State<Root> {
  String? session = prefs.getString('session');

  void login(String s) {
    prefs.setString('session', s);
    setState(() => session = s);
  }

  void logout() {
    prefs.remove('session');
    setState(() => session = null);
  }

  @override
  Widget build(BuildContext context) {
    if (session == null) return AuthScreen(onLogin: login);
    return Shell(key: ValueKey(session), session: session!, onLogout: logout);
  }
}

// ---------------- ثبت‌نام و ورود ----------------
class AuthScreen extends StatefulWidget {
  final void Function(String) onLogin;
  const AuthScreen({super.key, required this.onLogin});
  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  bool signup = false;
  bool hide = true;
  String err = '';
  final first = TextEditingController();
  final last = TextEditingController();
  final user = TextEditingController();
  final mobile = TextEditingController();
  final email = TextEditingController();
  final pass = TextEditingController();

  void doLogin() {
    final em = email.text.trim().toLowerCase();
    final pw = pass.text;
    if (em.isEmpty || pw.isEmpty) {
      setState(() => err = 'ایمیل و رمز عبور را وارد کنید');
      return;
    }
    if (sha(em) == kAdminEmailHash &&
        (sha(pw) == kAdminPassHash || sha(toEn(pw)) == kAdminPassHash)) {
      widget.onLogin('admin');
      return;
    }
    if (sha(em) == kOwnerUserHash &&
        (sha(pw) == kOwnerPassHash || sha(toEn(pw)) == kOwnerPassHash)) {
      widget.onLogin('owner');
      return;
    }
    final u = loadUsers().where((x) => x.email == em).toList();
    if (u.isNotEmpty && sha('${u.first.salt}|$pw') == u.first.hash) {
      widget.onLogin(em);
      return;
    }
    setState(() => err = 'ایمیل یا رمز عبور اشتباه است');
  }

  void doSignup() {
    final f = first.text.trim();
    final l = last.text.trim();
    final un = user.text.trim();
    final mo = toEn(mobile.text.trim()).replaceAll('.', '');
    final em = email.text.trim().toLowerCase();
    final pw = pass.text;
    if (f.isEmpty || l.isEmpty || un.isEmpty || mo.isEmpty || em.isEmpty || pw.isEmpty) {
      setState(() => err = 'همه‌ی فیلدها را پر کنید');
      return;
    }
    if (un.length < 3 || un.contains(' ')) {
      setState(() => err = 'نام کاربری حداقل ۳ حرف و بدون فاصله باشد');
      return;
    }
    if (!RegExp(r'^09\d{9}$').hasMatch(mo)) {
      setState(() => err = 'شماره موبایل باید مثل 09123456789 باشد');
      return;
    }
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(em)) {
      setState(() => err = 'ایمیل معتبر نیست');
      return;
    }
    if (pw.length < 6) {
      setState(() => err = 'رمز عبور حداقل ۶ کاراکتر باشد');
      return;
    }
    final users = loadUsers();
    if (sha(em) == kAdminEmailHash ||
        users.any((x) => x.email == em)) {
      setState(() => err = 'این ایمیل قبلاً ثبت شده است');
      return;
    }
    if (users.any((x) => x.username.toLowerCase() == un.toLowerCase())) {
      setState(() => err = 'این نام کاربری قبلاً گرفته شده است');
      return;
    }
    final rnd = math.Random.secure();
    final salt = base64Url.encode(List<int>.generate(12, (_) => rnd.nextInt(256)));
    users.add(AppUser(
      first: f,
      last: l,
      username: un,
      mobile: mo,
      email: em,
      salt: salt,
      hash: sha('$salt|$pw'),
      created: DateTime.now().toIso8601String(),
    ));
    saveUsers(users);
    widget.onLogin(em);
  }

  Widget fld(TextEditingController c, String label,
          {TextInputType? kb, bool pwd = false, bool ltr = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          keyboardType: kb,
          obscureText: pwd && hide,
          textDirection: ltr ? TextDirection.ltr : null,
          decoration: InputDecoration(
            labelText: label,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
            suffixIcon: pwd
                ? IconButton(
                    icon: Icon(hide ? Icons.visibility : Icons.visibility_off),
                    onPressed: () => setState(() => hide = !hide),
                  )
                : null,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF1E88E5), Color(0xFF0D47A1)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                const Icon(Icons.edit_note, size: 72, color: Colors.white),
                const Text('آزمون بساز',
                    style: TextStyle(
                        color: Colors.white, fontSize: 28, fontWeight: FontWeight.bold)),
                const SizedBox(height: 16),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(children: [
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('ورود')),
                          ButtonSegment(value: true, label: Text('ثبت‌نام')),
                        ],
                        selected: {signup},
                        onSelectionChanged: (s) =>
                            setState(() {
                              signup = s.first;
                              err = '';
                            }),
                      ),
                      const SizedBox(height: 16),
                      if (signup) ...[
                        fld(first, 'نام'),
                        fld(last, 'نام خانوادگی'),
                        fld(user, 'نام کاربری', ltr: true),
                        fld(mobile, 'شماره موبایل',
                            kb: TextInputType.phone, ltr: true),
                      ],
                      fld(email, 'ایمیل',
                          kb: TextInputType.emailAddress, ltr: true),
                      fld(pass, 'رمز عبور', pwd: true, ltr: true),
                      if (err.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(err,
                              style: const TextStyle(color: Colors.redAccent)),
                        ),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                              backgroundColor: kBlue,
                              padding: const EdgeInsets.all(14)),
                          onPressed: signup ? doSignup : doLogin,
                          child: Text(signup ? 'ثبت‌نام' : 'ورود',
                              style: const TextStyle(fontSize: 16)),
                        ),
                      ),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------- قاب اصلی با نوار پایین ----------------
class Shell extends StatefulWidget {
  final String session;
  final VoidCallback onLogout;
  const Shell({super.key, required this.session, required this.onLogout});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int idx = 1;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: idx, children: [
        ProfilePage(session: widget.session, onLogout: widget.onLogout),
        Home(uid: widget.session),
        const ContactPage(),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: idx,
        onDestinationSelected: (i) => setState(() => idx = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.person), label: 'پروفایل'),
          NavigationDestination(icon: Icon(Icons.home), label: 'خانه'),
          NavigationDestination(
              icon: Icon(Icons.support_agent), label: 'ارتباط با ما'),
        ],
      ),
    );
  }
}

// ---------------- پروفایل ----------------
class ProfilePage extends StatelessWidget {
  final String session;
  final VoidCallback onLogout;
  const ProfilePage({super.key, required this.session, required this.onLogout});

  @override
  Widget build(BuildContext context) {
    final admin = session == 'admin';
    AppUser? u;
    for (final x in loadUsers()) {
      if (x.email == session) u = x;
    }
    final name = admin
        ? 'مدیر سیستم'
        : (session == 'owner' ? 'Loghman' : (u?.full ?? ''));
    Widget row(IconData i, String label, String v) => Card(
          child: ListTile(
            leading: Icon(i, color: kBlue),
            title: Text(label, style: const TextStyle(fontSize: 12)),
            subtitle: Text(v, style: const TextStyle(fontSize: 16)),
          ),
        );
    return Scaffold(
      appBar: bar('پروفایل'),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Center(
          child: CircleAvatar(
            radius: 44,
            backgroundColor: kBlue,
            foregroundColor: Colors.white,
            child: Text(name.isEmpty ? '?' : name.characters.first,
                style: const TextStyle(fontSize: 36)),
          ),
        ),
        const SizedBox(height: 8),
        Center(
            child: Text(name,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
        const SizedBox(height: 16),
        if (!admin && u != null) ...[
          row(Icons.alternate_email, 'نام کاربری', u.username),
          row(Icons.phone_android, 'شماره موبایل', fa(u.mobile)),
          row(Icons.email, 'ایمیل', u.email),
        ],
        if (admin)
          Card(
            color: const Color(0xFFFFF3E0),
            child: ListTile(
              leading: const Icon(Icons.groups, color: Color(0xFFEF6C00)),
              title: const Text('کاربران ثبت‌نام‌شده'),
              subtitle: Text('تعداد: ${fa('${loadUsers().length}')}'),
              trailing: const Icon(Icons.chevron_left),
              onTap: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const UsersPage())),
            ),
          ),
        const SizedBox(height: 16),
        FilledButton.icon(
          style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent, padding: const EdgeInsets.all(14)),
          onPressed: onLogout,
          icon: const Icon(Icons.logout),
          label: const Text('خروج از حساب'),
        ),
      ]),
    );
  }
}

class UsersPage extends StatelessWidget {
  const UsersPage({super.key});
  @override
  Widget build(BuildContext context) {
    final users = loadUsers();
    return Scaffold(
      appBar: bar('کاربران ثبت‌نام‌شده'),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text(
              'این فهرست فقط کاربرانی را نشان می‌دهد که روی همین دستگاه ثبت‌نام کرده‌اند.',
              style: TextStyle(fontSize: 12, color: Colors.black54)),
        ),
        if (users.isEmpty) const Center(child: Text('هنوز کاربری ثبت‌نام نکرده است')),
        for (final u in users)
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(u.full,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text('نام کاربری: ${u.username}'),
                Text('موبایل: ${fa(u.mobile)}'),
                Text('ایمیل: ${u.email}'),
                Text(
                    'تاریخ ثبت‌نام: ${fa(u.created.length >= 10 ? u.created.substring(0, 10) : u.created)}',
                    style: const TextStyle(color: Colors.black54, fontSize: 12)),
              ]),
            ),
          ),
      ]),
    );
  }
}

// ---------------- ارتباط با ما ----------------
class ContactPage extends StatelessWidget {
  const ContactPage({super.key});
  @override
  Widget build(BuildContext context) {
    Widget btn(IconData i, String t, String sub, Color c, String url) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => openUrl(context, url),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                  color: c, borderRadius: BorderRadius.circular(16)),
              child: Row(children: [
                Icon(i, color: Colors.white, size: 30),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(t,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold)),
                    Text(sub,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(color: Colors.white70)),
                  ]),
                ),
                const Icon(Icons.chevron_left, color: Colors.white),
              ]),
            ),
          ),
        );
    return Scaffold(
      appBar: bar('ارتباط با ما'),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
                colors: [Color(0xFF1E88E5), Color(0xFF0D47A1)]),
            borderRadius: BorderRadius.circular(20),
          ),
          child: const Column(children: [
            Icon(Icons.favorite, color: Colors.white, size: 40),
            SizedBox(height: 8),
            Text('با ما در ارتباط باشید',
                style: TextStyle(
                    color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
            SizedBox(height: 8),
            Text(
              'نظرات، پیشنهادها و انتقادات ارزشمند شما، چراغ راه بهبود «آزمون بساز» است. '
              'در این بخش، دیدگاه‌های خود را با ما در میان بگذارید؛ '
              'با افتخار می‌شنویم و در اسرع وقت پاسخگوی شما هستیم.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, height: 1.8),
            ),
          ]),
        ),
        const SizedBox(height: 20),
        btn(Icons.chat, 'پیام در روبیکا', '@Veysi_ai', const Color(0xFF8E24AA),
            'https://rubika.ir/Veysi_ai'),
        btn(Icons.phone, 'تماس تلفنی', '09189301521', const Color(0xFF2E7D32),
            'tel:09189301521'),
        btn(Icons.sms, 'ارسال پیامک', '09189301521', const Color(0xFFEF6C00),
            'sms:09189301521'),
      ]),
    );
  }
}

// ---------------- خانه: ساخت آزمون ----------------
class Home extends StatefulWidget {
  final String uid;
  const Home({super.key, required this.uid});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  List<Q> qs = [];
  Hdr hdr = Hdr();
  bool useHdr = true;

  String get uid => widget.uid;

  @override
  void initState() {
    super.initState();
    var migrated = false;
    var raw = prefs.getString('qs_$uid');
    var h = prefs.getString('hdr_$uid');
    if (raw == null && prefs.getString('qs') != null) {
      raw = prefs.getString('qs');
      h ??= prefs.getString('hdr');
      prefs.remove('qs');
      prefs.remove('hdr');
      migrated = true;
    }
    if (raw != null) {
      qs = (jsonDecode(raw) as List).map((e) => Q.fromJson(e)).toList();
    }
    if (h != null) {
      hdr = Hdr.fromJson(jsonDecode(h));
    }
    useHdr = prefs.getBool('usehdr_$uid') ?? true;
    if (migrated) save();
  }

  void save() {
    prefs.setString('qs_$uid', jsonEncode(qs.map((e) => e.toJson()).toList()));
    prefs.setString('hdr_$uid', jsonEncode(hdr.toJson()));
    prefs.setBool('usehdr_$uid', useHdr);
  }

  double get total => qs.fold(0.0, (a, b) => a + b.points);

  void msg(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  String baseName() {
    final p = [hdr['subject'], hdr['grade']]
        .where((e) => e.trim().isNotEmpty)
        .join(' ');
    final s = p
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '')
        .trim()
        .replaceAll(RegExp(r'\s+'), '_');
    return s.isEmpty ? 'azmoon' : s;
  }

  // جابجایی سؤال (d = -1 بالا، +1 پایین)
  void moveQ(int i, int d) {
    final j = i + d;
    if (j < 0 || j >= qs.length) return;
    setState(() {
      final x = qs.removeAt(i);
      qs.insert(j, x);
    });
    save();
  }

  // منوی نگه‌داشتن روی سؤال
  Future<void> qMenu(int i) async {
    final act = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.arrow_upward, color: kBlue),
            title: const Text('انتقال به بالا'),
            enabled: i > 0,
            onTap: () => Navigator.pop(c, 'up'),
          ),
          ListTile(
            leading: const Icon(Icons.arrow_downward, color: kBlue),
            title: const Text('انتقال به پایین'),
            enabled: i < qs.length - 1,
            onTap: () => Navigator.pop(c, 'down'),
          ),
          ListTile(
            leading: const Icon(Icons.edit, color: kBlue),
            title: const Text('ویرایش سؤال'),
            onTap: () => Navigator.pop(c, 'edit'),
          ),
          ListTile(
            leading: const Icon(Icons.delete, color: Colors.redAccent),
            title: const Text('حذف سؤال'),
            onTap: () => Navigator.pop(c, 'del'),
          ),
        ]),
      ),
    );
    if (!mounted || act == null) return;
    if (act == 'up') moveQ(i, -1);
    if (act == 'down') moveQ(i, 1);
    if (act == 'edit') edit(i);
    if (act == 'del') {
      setState(() => qs.removeAt(i));
      save();
    }
  }

  Future<void> edit([int? i]) async {
    final r = await Navigator.push<Q>(context,
        MaterialPageRoute(builder: (_) => Editor(q: i == null ? null : qs[i])));
    if (r == null) return;
    setState(() {
      if (i == null) {
        qs.add(r);
      } else {
        qs[i] = r;
      }
    });
    save();
  }

  Future<void> editHeader() async {
    final r = await Navigator.push<Hdr>(
        context, MaterialPageRoute(builder: (_) => HeaderEditor(h: hdr)));
    if (r != null) {
      setState(() => hdr = r);
      save();
    }
  }

  // ---------------- تبدیل فرمول به تصویر ----------------
  Future<Fx?> renderFx(String tex,
      {required bool textMode, bool justify = false}) async {
    await ensureFxFont();
    final rtl = textMode ? lineRtl(tex) : hasPersian(tex);
    final key = GlobalKey();
    final entry = OverlayEntry(
      builder: (_) => Positioned(
        left: -5000,
        top: 0,
        child: UnconstrainedBox(
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: RepaintBoundary(
              key: key,
              child: Material(
                type: MaterialType.transparency,
                child: DefaultTextStyle(
                  style: const TextStyle(decoration: TextDecoration.none),
                  child: Container(
                    color: Colors.white,
                    padding: const EdgeInsets.all(4),
                    child: fxLineWidget(tex,
                        textMode: textMode,
                        maxW: 1040,
                        justify: justify,
                        boxW: 1100),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Overlay.of(context).insert(entry);
    try {
      await WidgetsBinding.instance.endOfFrame;
      await Future.delayed(const Duration(milliseconds: 150));
      await WidgetsBinding.instance.endOfFrame;
      final ro = key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (ro == null) return null;
      final im = await ro.toImage(pixelRatio: 3);
      final bd = await im.toByteData(format: ui.ImageByteFormat.png);
      if (bd == null) return null;
      return Fx(bd.buffer.asUint8List(), im.width / 3, im.height / 3, rtl: rtl);
    } catch (_) {
      return null;
    } finally {
      entry.remove();
    }
  }

  Future<List<QFx>> renderAll() async {
    final out = <QFx>[];
    for (final q in qs) {
      final fl = <Fx>[];
      for (final line in q.formula.split('\n')) {
        final s = line.trim();
        if (s.isEmpty) continue;
        final f = await renderFx(s, textMode: false);
        if (f != null) fl.add(f);
      }
      final ls = <int, Fx>{};
      final tl = q.text.split('\n');
      for (var k = 0; k < tl.length; k++) {
        final fl0 = stripFmt(tl[k]);
        if (!hasMathMark(fl0)) continue;
        final f = await renderFx(fl0.trim(),
            textMode: true, justify: lineAlign(tl[k]) == 'j');
        if (f != null) ls[k] = f;
      }
      out.add(QFx(fl, ls));
    }
    return out;
  }

  Future<void> deliver(Uint8List bytes, String name, bool pdf) async {
    await showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.download, color: kBlue),
            title: const Text('ذخیره در گوشی (دانلود مستقیم)'),
            onTap: () async {
              Navigator.pop(c);
              try {
                final p = await FlutterFileDialog.saveFile(
                    params: SaveFileDialogParams(data: bytes, fileName: name));
                if (p != null) msg('فایل ذخیره شد');
              } catch (e) {
                msg('خطا در ذخیره: $e');
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.share, color: kBlue),
            title: Text(pdf ? 'اشتراک‌گذاری / چاپ' : 'اشتراک‌گذاری'),
            onTap: () async {
              Navigator.pop(c);
              try {
                if (pdf) {
                  await Printing.sharePdf(bytes: bytes, filename: name);
                } else {
                  final dir = await getTemporaryDirectory();
                  final f = File('${dir.path}/$name');
                  await f.writeAsBytes(bytes, flush: true);
                  await Share.shareXFiles([
                    XFile(f.path,
                        mimeType:
                            'application/vnd.openxmlformats-officedocument.wordprocessingml.document')
                  ]);
                }
              } catch (e) {
                msg('خطا: $e');
              }
            },
          ),
        ]),
      ),
    );
  }

  String examId() => sha(jsonEncode(qs.map((e) => e.toJson()).toList()) +
      jsonEncode(hdr.toJson()) +
      useHdr.toString());

  // true یعنی کاربر نسخه‌ی کامل را فعال کرد و می‌تواند ادامه دهد
  Future<bool> showPaywall() async {
    final act = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('پایان آزمون‌های رایگان'),
        content: Text(
            '${fa('$kFreeExams')} آزمون رایگان شما تمام شد. برای ساخت آزمون‌های نامحدود، نسخه‌ی کامل را از کافه‌بازار بخرید. خرید فقط یک بار انجام می‌شود.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: const Text('بعداً')),
          TextButton(
            onPressed: () => Navigator.pop(c, 'restore'),
            child: const Text('بازیابی خرید'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, 'buy'),
            child: const Text('خرید نسخه‌ی کامل'),
          ),
        ],
      ),
    );
    if (act == null || !mounted) return false;
    if (act == 'restore') {
      msg('در حال بررسی خرید...');
      final ok = await Lic.restore();
      if (!mounted) return false;
      setState(() {});
      msg(ok
          ? 'خرید شما بازیابی شد'
          : 'خریدی برای این حساب کافه‌بازار پیدا نشد');
      return ok;
    }
    msg('در حال اتصال به کافه‌بازار...');
    final err = await Lic.buy();
    if (!mounted) return false;
    setState(() {});
    msg(err ?? 'خرید موفق بود. نسخه‌ی کامل فعال شد.');
    return err == null;
  }

  Future<void> exportPdf() async {
    final id = examId();
    if (qs.isNotEmpty && !Lic.canExport(id)) {
      if (!await showPaywall()) return;
    }
    final b = await buildPdf();
    if (b != null) {
      await Lic.register(id);
      if (mounted) setState(() {});
      await deliver(b, '${baseName()}.pdf', true);
    }
  }

  Future<void> exportDocx() async {
    final id = examId();
    if (qs.isNotEmpty && !Lic.canExport(id)) {
      if (!await showPaywall()) return;
    }
    final b = await buildDocx();
    if (b != null) {
      await Lic.register(id);
      if (mounted) setState(() {});
      await deliver(b, '${baseName()}.docx', false);
    }
  }

  // ---------------- ساخت PDF ----------------
  Future<Uint8List?> buildPdf() async {
    if (qs.isEmpty) {
      msg('ابتدا سؤال اضافه کنید');
      return null;
    }
    msg('در حال ساخت فایل...');
    final fxs = await renderAll();

    Future<pw.Font> lf(String a) async => pw.Font.ttf(await rootBundle.load(a));
    pw.Font fBase;
    try {
      fBase = await lf('assets/fonts/BNazanin.ttf');
    } catch (_) {
      fBase = await lf('assets/fonts/Vazir.ttf');
    }
    pw.Font fBold;
    try {
      fBold = await lf('assets/fonts/BNazaninBold.ttf');
    } catch (_) {
      fBold = fBase;
    }
    // فونت جایگزین برای حروف انگلیسی (فونت فارسی حروف لاتین ندارد)
    final fallback = <pw.Font>[];
    for (final f in ['assets/fonts/LatinSerif.ttf', 'assets/fonts/Vazir.ttf']) {
      try {
        fallback.add(await lf(f));
        break;
      } catch (_) {}
    }
    final doc = pw.Document(
        theme: pw.ThemeData.withFont(
            base: fBase, bold: fBold, fontFallback: fallback));

    pw.Widget t(String s,
            {double size = 12,
            pw.TextAlign a = pw.TextAlign.right,
            bool bold = false}) =>
        pw.Text(pdfNum(s),
            textDirection: pw.TextDirection.rtl,
            textAlign: a,
            style: pw.TextStyle(
                fontSize: size,
                fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal));

    pw.Widget qline(String s, {double size = 13}) {
      final rtl = isRtl(s);
      return pw.Align(
        alignment: rtl ? pw.Alignment.centerRight : pw.Alignment.centerLeft,
        child: pw.Text(pdfNum(s),
            textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
            textAlign: rtl ? pw.TextAlign.right : pw.TextAlign.left,
            style: pw.TextStyle(fontSize: size)),
      );
    }

    // خط سؤال با بولد و اندازه‌ی دلخواه
    pw.Widget qinner(String txt, double sz, String al) {
      final spans = boldSpans(txt);
      final plain = spans.map((e) => e.$1).join();
      final rtl = isRtl(plain);
      final ta = al == 'c'
          ? pw.TextAlign.center
          : al == 'l'
              ? pw.TextAlign.left
              : al == 'r'
                  ? pw.TextAlign.right
                  : (rtl ? pw.TextAlign.right : pw.TextAlign.left);
      final td = rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr;
      final hasBold = spans.any((e) => e.$2);
      if (!hasBold) {
        return pw.Text(pdfNum(plain),
            textDirection: td,
            textAlign: ta,
            style: pw.TextStyle(fontSize: sz));
      }
      if (spans.every((e) => e.$2)) {
        return pw.Text(pdfNum(plain),
            textDirection: td,
            textAlign: ta,
            style: pw.TextStyle(fontSize: sz, fontWeight: pw.FontWeight.bold));
      }
      return pw.RichText(
        textDirection: td,
        textAlign: ta,
        text: pw.TextSpan(children: [
          for (final sp in spans)
            pw.TextSpan(
                text: pdfNum(sp.$1),
                style: pw.TextStyle(
                    fontSize: sz,
                    fontWeight:
                        sp.$2 ? pw.FontWeight.bold : pw.FontWeight.normal)),
        ]),
      );
    }

    pw.Alignment lineAl(String al, bool rtl) => al == 'c'
        ? pw.Alignment.center
        : al == 'l'
            ? pw.Alignment.centerLeft
            : al == 'r'
                ? pw.Alignment.centerRight
                : (rtl ? pw.Alignment.centerRight : pw.Alignment.centerLeft);

    // خط سؤال با بولد، اندازه و چیدمان دلخواه
    pw.Widget qrich(String raw, {double size = 13}) {
      final sz = lineSize(raw) ?? size;
      final al = lineAlign(raw);
      final body = stripSize(raw);
      final plain = boldSpans(body).map((e) => e.$1).join();
      final rtl = isRtl(plain);
      if (al == 'j') {
        final cells = splitCells(body);
        if (cells.length > 1) {
          final ordered = rtl ? cells.reversed.toList() : cells;
          return pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [for (final c in ordered) qinner(c, sz, '')],
          );
        }
      }
      return pw.Align(alignment: lineAl(al, rtl), child: qinner(body, sz, al));
    }

    pw.Widget fit(String s,
            {double size = 12,
            bool b = false,
            pw.Alignment al = pw.Alignment.centerRight,
            pw.TextAlign ta = pw.TextAlign.right}) =>
        pw.FittedBox(
          fit: pw.BoxFit.scaleDown,
          alignment: al,
          child: pw.Padding(
            padding: const pw.EdgeInsets.symmetric(horizontal: 5),
            child: t(s, size: size, a: ta, bold: b),
          ),
        );

    // اعداد ردیف/بارم با رقم لاتین چاپ می‌شوند (فونت همان شکل فارسی را نشان می‌دهد)
    // چون رقم فارسی در متن LTR پکیج pdf گاهی اشتباه (مثلاً ۱ و ۲ به شکل ۳) رسم می‌شود
    pw.Widget numText(String s, {double size = 12, bool bold = false}) =>
        pw.Text(toEn(s).replaceAll('.', '/'),
            textDirection: pw.TextDirection.ltr,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(
                fontSize: s.length > 4 ? size - 2 : size,
                fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal));

    final side = pw.BorderSide(width: 0.8);

    pw.Widget hc(String s, {bool last = false, double h = 26}) => pw.Container(
          height: h,
          alignment: pw.Alignment.centerRight,
          padding: const pw.EdgeInsets.symmetric(horizontal: 6),
          decoration: last ? null : pw.BoxDecoration(border: pw.Border(bottom: side)),
          child: fit(s, size: 12, b: true),
        );

    final logoPath = hdr['logo'];
    pw.MemoryImage? hdrLogo;
    if (hdr.type == 'official' && logoPath.isNotEmpty) {
      try {
        hdrLogo = pw.MemoryImage(await File(logoPath).readAsBytes());
      } catch (_) {}
    }

    pw.Widget fullHeader() {
      final li = hdrLogo;
      final lines = hdr.midLines;
      final logoH = li != null ? hdr.logoSize : 0.0;
      final midH = math.max(130.0, logoH + lines.length * 15.0 + 12);
      final rowH = midH / 5;
      final mid = pw.Container(
        height: midH,
        padding: const pw.EdgeInsets.symmetric(horizontal: 4),
        decoration: pw.BoxDecoration(border: pw.Border(left: side, right: side)),
        child: pw.Column(
          mainAxisAlignment: pw.MainAxisAlignment.center,
          mainAxisSize: pw.MainAxisSize.min,
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if (li != null)
              pw.Container(
                height: logoH,
                alignment: pw.Alignment.center,
                margin: const pw.EdgeInsets.only(bottom: 3),
                child: pw.Image(li, fit: pw.BoxFit.contain),
              ),
            for (final l in lines)
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
                child: fit(l,
                    size: 11,
                    b: true,
                    al: pw.Alignment.center,
                    ta: pw.TextAlign.center),
              ),
          ],
        ),
      );
      pw.Widget colH(List<String> rows) => pw.Column(
            mainAxisSize: pw.MainAxisSize.min,
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < rows.length; i++)
                hc(rows[i], last: i == rows.length - 1, h: rowH),
            ],
          );
      return pw.Container(
        decoration: pw.BoxDecoration(border: pw.Border.all(width: 1.5)),
        child: pw.Row(children: [
          pw.Expanded(flex: 3, child: colH(hdr.leftRows)),
          pw.Expanded(flex: 4, child: mid),
          pw.Expanded(flex: 3, child: colH(hdr.rightRows)),
        ]),
      );
    }

    pw.Widget midHeader() {
      const flex = [4, 3, 3];
      final rows = hdr.midRows;
      pw.Widget cellM(String s, int j, bool firstRow) => pw.Expanded(
            flex: flex[j],
            child: pw.Container(
              height: 30,
              alignment: pw.Alignment.centerRight,
              padding: const pw.EdgeInsets.symmetric(horizontal: 6),
              decoration: (j < 2 && firstRow)
                  ? pw.BoxDecoration(
                      border: pw.Border(left: side, bottom: side))
                  : j < 2
                      ? pw.BoxDecoration(border: pw.Border(left: side))
                      : firstRow
                          ? pw.BoxDecoration(border: pw.Border(bottom: side))
                          : null,
              child: fit(s, size: 12, b: true),
            ),
          );
      return pw.Container(
        decoration: pw.BoxDecoration(border: pw.Border.all(width: 1.5)),
        child: pw.Column(children: [
          for (var r = 0; r < 2; r++)
            pw.Row(children: [
              for (var j = 2; j >= 0; j--) cellM(rows[r][j], j, r == 0),
            ]),
        ]),
      );
    }

    pw.Widget sealHeader() {
      const rowH = 26.0;
      final midL = hdr.sealMid;
      final mid = pw.Container(
        height: rowH * 5,
        decoration: pw.BoxDecoration(border: pw.Border(left: side, right: side)),
        child: pw.Column(
          mainAxisAlignment: pw.MainAxisAlignment.center,
          children: [
            for (final line in midL)
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 2.5),
                child: fit(line,
                    size: 11,
                    b: true,
                    al: pw.Alignment.center,
                    ta: pw.TextAlign.center),
              ),
          ],
        ),
      );
      pw.Widget colS(List<String> rows) => pw.Column(children: [
            for (var k = 0; k < rows.length; k++)
              hc(rows[k], last: k == rows.length - 1, h: rowH),
          ]);
      final sealCell = pw.Container(
        width: 24,
        height: rowH * 5,
        alignment: pw.Alignment.center,
        child: pw.Transform.rotateBox(
          angle: math.pi / 2,
          child: t('مهر آموزشگاه', size: 9, a: pw.TextAlign.center, bold: true),
        ),
      );
      final top = pw.Container(
        decoration: pw.BoxDecoration(border: pw.Border.all(width: 1.5)),
        child: pw.Row(children: [
          sealCell,
          pw.Expanded(
              flex: 3,
              child: pw.Container(
                  decoration: pw.BoxDecoration(border: pw.Border(left: side)),
                  child: colS(hdr.sealLeft(qs.length)))),
          pw.Expanded(flex: 4, child: mid),
          pw.Expanded(flex: 3, child: colS(hdr.sealRight())),
        ]),
      );

      pw.Widget cell2(String a, String b) => pw.Expanded(
            flex: 3,
            child: pw.Container(
              decoration: pw.BoxDecoration(border: pw.Border(left: side)),
              child: pw.Column(children: [
                pw.Container(
                    height: 22,
                    alignment: pw.Alignment.centerRight,
                    padding: const pw.EdgeInsets.symmetric(horizontal: 5),
                    decoration:
                        pw.BoxDecoration(border: pw.Border(bottom: side)),
                    child: fit(a, size: 10, b: true)),
                pw.Container(
                    height: 22,
                    alignment: pw.Alignment.centerRight,
                    padding: const pw.EdgeInsets.symmetric(horizontal: 5),
                    child: fit(b, size: 10, b: true)),
              ]),
            ),
          );
      pw.Widget group(String label) => pw.Expanded(
            child: pw.Row(children: [
              cell2('نمره به عدد :', 'نمره به حروف :'),
              cell2('نام دبیر :', 'تاریخ و امضا :'),
              pw.Container(
                width: 22,
                height: 44,
                color: PdfColors.grey300,
                alignment: pw.Alignment.center,
                child: pw.Transform.rotateBox(
                  angle: math.pi / 2,
                  child: t(label, size: 9, a: pw.TextAlign.center, bold: true),
                ),
              ),
            ]),
          );
      final grading = pw.Container(
        decoration: pw.BoxDecoration(border: pw.Border.all(width: 1.2)),
        child: pw.Row(children: [
          group('تجدید نظر'),
          pw.Container(width: 1.2, height: 44, color: PdfColors.black),
          group('تصحیح'),
        ]),
      );
      return pw.Column(children: [top, pw.SizedBox(height: 6), grading]);
    }

    final headerW = hdr.type == 'mid'
        ? midHeader()
        : (hdr.type == 'seal' ? sealHeader() : fullHeader());

    pw.Widget vcell(String s) => pw.Container(
          height: 28,
          alignment: pw.Alignment.center,
          child: pw.Transform.rotateBox(
            angle: math.pi / 2,
            child: t(s, size: 8, a: pw.TextAlign.center, bold: true),
          ),
        );

    final rows = <pw.TableRow>[
      pw.TableRow(repeat: true, children: [
        vcell('بارم'),
        pw.Container(
          height: 28,
          alignment: pw.Alignment.center,
          child: t('متن سوالات', size: 11, a: pw.TextAlign.center, bold: true),
        ),
        vcell('ردیف'),
      ]),
    ];

    for (var i = 0; i < qs.length; i++) {
      final q = qs[i];
      final content = <pw.Widget>[];
      final rtlQ = q.text.trim().isEmpty ? true : isRtl(q.text);
      final lab = rtlQ ? kLabels : kLatin;

      final qLines = q.text.split('\n');
      var firstL = qLines.indexWhere((e) => e.trim().isNotEmpty);
      var lastL = qLines.lastIndexWhere((e) => e.trim().isNotEmpty);
      for (var li = 0; li < qLines.length; li++) {
        final l = qLines[li];
        if (l.trim().isEmpty) {
          // خط خالی بین دو بخش سؤال → فاصله‌ی واقعی در خروجی
          if (li > firstL && li < lastL) content.add(pw.SizedBox(height: 15));
          continue;
        }
        final fx = fxs[i].lines[li];
        if (fx != null) {
          content.add(pw.SizedBox(height: 2));
          final fal = lineAlign(l);
          content.add(pw.Align(
            alignment: lineAl(fal == 'j' ? 'r' : fal, fx.rtl),
            child: pw.Image(pw.MemoryImage(fx.bytes),
                width: fx.w * kFxScale,
                height: fx.h * kFxScale,
                fit: pw.BoxFit.fill),
          ));
          content.add(pw.SizedBox(height: 2));
        } else {
          content.add(qrich(l, size: 13));
        }
      }
      for (final f in fxs[i].formulas) {
        content.add(pw.SizedBox(height: 3));
        content.add(pw.Align(
          alignment: f.rtl ? pw.Alignment.centerRight : pw.Alignment.centerLeft,
          child: pw.Padding(
            padding: pw.EdgeInsets.only(left: f.rtl ? 0 : 8),
            child: pw.Image(pw.MemoryImage(f.bytes),
                width: f.w * kFxScale,
                height: f.h * kFxScale,
                fit: pw.BoxFit.fill),
          ),
        ));
      }

      var hasImg = false;
      var imgOnly = false;
      if (q.image != null && File(q.image!).existsSync()) {
        final sz = await imgSize(q.image!);
        if (sz != null) {
          hasImg = true;
          imgOnly = q.text.trim().isEmpty && !q.imgManual;
          double w, h;
          pw.Alignment al;
          if (imgOnly) {
            // تصویر به جای صورت سؤال: تمام عرض سلول، چسبیده به راست
            w = 489;
            h = w * sz.height / sz.width;
            if (h > 640) {
              h = 640;
              w = h * sz.width / sz.height;
            }
            al = pw.Alignment.centerRight;
          } else {
            final bw = q.imgW * kCm;
            final bh = q.imgH * kCm;
            final s = math.min(bw / sz.width, bh / sz.height);
            w = sz.width * s;
            h = sz.height * s;
            al = q.imgAlign == 'l'
                ? pw.Alignment.centerLeft
                : (q.imgAlign == 'r'
                    ? pw.Alignment.centerRight
                    : pw.Alignment.center);
            content.add(pw.SizedBox(height: 4));
          }
          content.add(pw.Align(
            alignment: al,
            child: pw.Image(pw.MemoryImage(File(q.image!).readAsBytesSync()),
                width: w, height: h, fit: pw.BoxFit.fill),
          ));
        }
      }

      if (q.type == 'mc' && q.options.any((o) => o.isNotEmpty)) {
        content.add(pw.SizedBox(height: 4));
        final short = q.options.every((o) => o.length <= 14);
        if (short) {
          content.add(pw.Row(children: [
            for (var k = 3; k >= 0; k--)
              pw.Expanded(child: qline('${lab[k]}) ${q.options[k]}', size: 12)),
          ]));
        } else {
          for (var k = 0; k < 4; k++) {
            content.add(qline('${lab[k]}) ${q.options[k]}', size: 12));
          }
        }
      } else if (q.type == 'tf') {
        content.add(pw.SizedBox(height: 4));
        content.add(qline(
            rtlQ
                ? '(    ) صحیح          (    ) غلط'
                : '(    ) True          (    ) False',
            size: 12));
      } else if (q.type == 'desc') {
        // فضای پاسخ: به تعداد خط مشخص‌شده
        final n = math.min(30, math.max(0, q.lines));
        if (n > 0) {
          content.add(pw.SizedBox(height: 4));
          content.add(pw.SizedBox(height: 24.0 * n));
        }
      }

      rows.add(pw.TableRow(children: [
        pw.Container(
          alignment: pw.Alignment.center,
          padding: const pw.EdgeInsets.all(2),
          child: numText(num2(q.points)),
        ),
        pw.Padding(
          padding: imgOnly
              ? const pw.EdgeInsets.fromLTRB(4, 4, 6, 4)
              : const pw.EdgeInsets.all(8),
          child: pw.Column(
            mainAxisSize: pw.MainAxisSize.min,
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: content.isEmpty ? [pw.SizedBox(height: 10)] : content,
          ),
        ),
        pw.Container(
          alignment: pw.Alignment.center,
          padding: const pw.EdgeInsets.all(2),
          child: numText(fa('${i + 1}')),
        ),
      ]));
      if (hasImg) {}
    }

    // ردیف پایانی: «موفق باشید» + جمع بارم
    rows.add(pw.TableRow(children: [
      pw.Container(
        height: 30,
        alignment: pw.Alignment.center,
        padding: const pw.EdgeInsets.all(2),
        child: numText(num2(total), bold: true),
      ),
      pw.Container(
        height: 30,
        alignment: pw.Alignment.center,
        child: t('موفق باشید', size: 13, a: pw.TextAlign.center, bold: true),
      ),
      pw.Container(height: 30),
    ]));

    final table = pw.Table(
      border: pw.TableBorder.all(width: 1),
      columnWidths: {
        0: const pw.FixedColumnWidth(26),
        1: const pw.FlexColumnWidth(),
        2: const pw.FixedColumnWidth(28),
      },
      defaultVerticalAlignment: pw.TableCellVerticalAlignment.full,
      children: rows,
    );

    final logoBytes = await loadLogo();
    final logoImg = logoBytes == null ? null : pw.MemoryImage(logoBytes);
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      // حاشیه‌ی نیم‌سانتی‌متر از راست، چپ و بالا (۰٫۵ سانتی‌متر ≈ ۱۴٫۲ پوینت)
      margin: const pw.EdgeInsets.fromLTRB(14.2, 14.2, 14.2, 28),
      footer: (c) => pw.Container(
        margin: const pw.EdgeInsets.only(top: 6),
        padding: const pw.EdgeInsets.only(top: 3),
        decoration: pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(width: 0.5))),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('${c.pageNumber} / ${c.pagesCount}',
                textDirection: pw.TextDirection.ltr,
                style: pw.TextStyle(fontSize: 9)),
            pw.Row(mainAxisSize: pw.MainAxisSize.min, children: [
              if (logoImg != null) ...[
                pw.Image(logoImg, width: 14, height: 14),
                pw.SizedBox(width: 4),
              ],
              t(kSignature, size: 10, a: pw.TextAlign.center, bold: true),
            ]),
            pw.SizedBox(width: 30),
          ],
        ),
      ),
      build: (c) => [if (useHdr) headerW, table],
    ));
    return Uint8List.fromList(await doc.save());
  }

  // ---------------- ساخت Word ----------------
  Future<Uint8List?> buildDocx() async {
    if (qs.isEmpty) {
      msg('ابتدا سؤال اضافه کنید');
      return null;
    }
    msg('در حال ساخت فایل...');
    final fxs = await renderAll();
    final media = <String, List<int>>{};
    final rels = StringBuffer();
    var imgId = 0;

    String addPic(List<int> bytes, int cx, int cy, String jc, {int ind = 0}) {
      imgId++;
      final ext = (bytes.length > 1 && bytes[0] == 0x89) ? 'png' : 'jpeg';
      final name = 'image$imgId.$ext';
      media[name] = bytes;
      rels.write(
          '<Relationship Id="rIdImg$imgId" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/$name"/>');
      return '<w:p><w:pPr><w:spacing w:before="60" w:after="60"/>'
          '${ind > 0 ? '<w:ind w:left="$ind"/>' : ''}<w:jc w:val="$jc"/></w:pPr>'
          '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
          '<wp:extent cx="$cx" cy="$cy"/><wp:docPr id="$imgId" name="Picture $imgId"/>'
          '<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>'
          '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
          '<pic:pic><pic:nvPicPr><pic:cNvPr id="$imgId" name="$name"/><pic:cNvPicPr/></pic:nvPicPr>'
          '<pic:blipFill><a:blip r:embed="rIdImg$imgId"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
          '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
          '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
          '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>';
    }

    final body = StringBuffer();

    if (useHdr && hdr.type == 'mid') {
      final rows = hdr.midRows;
      const ws = [4300, 3500, 3540];
      body.write('<w:tbl>${tblPr(8)}<w:tblGrid>'
          '<w:gridCol w:w="4300"/><w:gridCol w:w="3500"/><w:gridCol w:w="3540"/></w:tblGrid>');
      for (var r = 0; r < 2; r++) {
        body.write(trX(
          [
            for (var j = 0; j < 3; j++)
              tcX(pp(rp(rows[r][j], sz: fitSz(rows[r][j], 20, 34), b: true)),
                  ws[j],
                  va: 'center'),
          ].join(),
          h: 480,
        ));
      }
      body.write('</w:tbl>');
      body.write(
          '<w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="20" w:lineRule="exact"/></w:pPr></w:p>');
    } else if (useHdr && hdr.type == 'seal') {
      final right = hdr.sealRight();
      final left = hdr.sealLeft(qs.length);
      final midL = hdr.sealMid;
      final midParas = midL
          .map((l) => pp(rp(l, sz: fitSz(l, 20, 40), b: true), center: true))
          .join();
      body.write('<w:tbl>${tblPr(8)}<w:tblGrid>'
          '<w:gridCol w:w="3200"/><w:gridCol w:w="4440"/><w:gridCol w:w="3200"/><w:gridCol w:w="500"/></w:tblGrid>');
      for (var i = 0; i < 5; i++) {
        body.write(trX(
          tcX(pp(rp(right[i], sz: fitSz(right[i], 20, 26), b: true)), 3200,
                  va: 'center') +
              (i == 0
                  ? tcX(midParas, 4440,
                      vm: '<w:vMerge w:val="restart"/>', va: 'center')
                  : tcX('<w:p/>', 4440, vm: '<w:vMerge/>')) +
              tcX(pp(rp(left[i], sz: fitSz(left[i], 20, 26), b: true)), 3200,
                  va: 'center') +
              (i == 0
                  ? tcX(pp(rp('مهر آموزشگاه', sz: 18, b: true), center: true),
                      500,
                      vm: '<w:vMerge w:val="restart"/>', td: true, va: 'center')
                  : tcX('<w:p/>', 500, vm: '<w:vMerge/>', td: true)),
          h: 420,
        ));
      }
      body.write('</w:tbl>');
      body.write(
          '<w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="120" w:lineRule="exact"/></w:pPr></w:p>');
      // کادر تصحیح و تجدید نظر
      String lab(String t) => tcX(pp(rp(t, sz: 18, b: true), center: true), 500,
          vm: '<w:vMerge w:val="restart"/>', td: true, va: 'center');
      const labC = '<w:tc><w:tcPr><w:tcW w:w="500" w:type="dxa"/><w:vMerge/><w:textDirection w:val="btLr"/></w:tcPr><w:p/></w:tc>';
      String c2(String a, int w) =>
          tcX(pp(rp(a, sz: 20, b: true)), w, va: 'center');
      body.write('<w:tbl>${tblPr(8)}<w:tblGrid>'
          '<w:gridCol w:w="500"/><w:gridCol w:w="2640"/><w:gridCol w:w="2640"/>'
          '<w:gridCol w:w="500"/><w:gridCol w:w="2530"/><w:gridCol w:w="2530"/></w:tblGrid>');
      body.write(trX(
          lab('تصحیح') +
              c2('نام دبیر :', 2640) +
              c2('نمره به عدد :', 2640) +
              lab('تجدید نظر') +
              c2('نام دبیر :', 2530) +
              c2('نمره به عدد :', 2530),
          h: 380));
      body.write(trX(
          labC +
              c2('تاریخ و امضا :', 2640) +
              c2('نمره به حروف :', 2640) +
              labC +
              c2('تاریخ و امضا :', 2530) +
              c2('نمره به حروف :', 2530),
          h: 380));
      body.write('</w:tbl>');
      body.write(
          '<w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="20" w:lineRule="exact"/></w:pPr></w:p>');
    } else if (useHdr) {
      var logoXml = '';
      if (hdr.type == 'official' && hdr['logo'].isNotEmpty) {
        try {
          final lb = await File(hdr['logo']).readAsBytes();
          final sz = await imgSize(hdr['logo']);
          final h = hdr.logoSize;
          final w = (sz == null || sz.height == 0) ? h : h * sz.width / sz.height;
          logoXml = addPic(lb, (w * 12700).round(), (h * 12700).round(), 'center');
        } catch (_) {}
      }
      final midParas = logoXml +
          hdr.midLines
              .map((l) => pp(rp(l, sz: fitSz(l, 18, 40), b: true), center: true))
              .join();
      final right = hdr.rightRows;
      final left = hdr.leftRows;
      body.write('<w:tbl>${tblPr(8)}<w:tblGrid>'
          '<w:gridCol w:w="3500"/><w:gridCol w:w="4340"/><w:gridCol w:w="3500"/></w:tblGrid>');
      for (var i = 0; i < 5; i++) {
        final midCell = i == 0
            ? tcX(midParas, 4340, vm: '<w:vMerge w:val="restart"/>', va: 'center')
            : tcX('<w:p/>', 4340, vm: '<w:vMerge/>');
        body.write(trX(
          tcX(pp(rp(right[i], sz: fitSz(right[i], 20, 26), b: true)), 3500,
                  va: 'center') +
              midCell +
              tcX(pp(rp(left[i], sz: fitSz(left[i], 20, 26), b: true)), 3500,
                  va: 'center'),
          h: 420,
        ));
      }
      body.write('</w:tbl>');
      body.write(
          '<w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="20" w:lineRule="exact"/></w:pPr></w:p>');
    }

    body.write('<w:tbl>${tblPr(8)}<w:tblGrid>'
        '<w:gridCol w:w="560"/><w:gridCol w:w="10260"/><w:gridCol w:w="520"/></w:tblGrid>');
    body.write(trX(
        tcX(pp(rp('ردیف', sz: 14, b: true), center: true), 560,
                td: true, va: 'center') +
            tcX(pp(rp('متن سوالات', sz: 20, b: true), center: true), 10260,
                va: 'center') +
            tcX(pp(rp('بارم', sz: 14, b: true), center: true), 520,
                td: true, va: 'center'),
        h: 520));

    for (var i = 0; i < qs.length; i++) {
      final q = qs[i];
      final c = StringBuffer();
      final rtlQ = q.text.trim().isEmpty ? true : isRtl(q.text);
      final lab = rtlQ ? kLabels : kLatin;

      final qLines = q.text.split('\n');
      final firstL = qLines.indexWhere((e) => e.trim().isNotEmpty);
      final lastL = qLines.lastIndexWhere((e) => e.trim().isNotEmpty);
      for (var li = 0; li < qLines.length; li++) {
        final l = qLines[li];
        if (l.trim().isEmpty) {
          // خط خالی بین دو بخش سؤال → فاصله‌ی واقعی در خروجی
          if (li > firstL && li < lastL) {
            c.write(
                '<w:p><w:pPr><w:bidi/><w:spacing w:before="40" w:after="40"/><w:rPr><w:sz w:val="24"/></w:rPr></w:pPr></w:p>');
          }
          continue;
        }
        final fx = fxs[i].lines[li];
        final al = lineAlign(l);
        if (fx != null) {
          final fjc = al == 'c'
              ? 'center'
              : al == 'l'
                  ? 'left'
                  : (al == 'r' || al == 'j')
                      ? 'right'
                      : (fx.rtl ? 'right' : 'left');
          c.write(addPic(fx.bytes, (fx.w * kFxScale * 12700).round(),
              (fx.h * kFxScale * 12700).round(), fjc));
        } else {
          final body = stripSize(l);
          final spans = boldSpans(body);
          final r = isRtl(spans.map((e) => e.$1).join());
          final wsz = ((lineSize(l) ?? 12) * 2).round();
          String runsOf(List<(String, bool)> sp) =>
              sp.map((e) => rp(e.$1, sz: wsz, b: e.$2, rtl: r)).join();
          final cells = al == 'j' ? splitCells(body) : <String>[];
          if (cells.length > 1) {
            // گزینه‌ها: یک جدول بدون خط، با ستون‌های هم‌عرض
            final cw = 9900 ~/ cells.length;
            c.write('<w:tbl><w:tblPr>${r ? '<w:bidiVisual/>' : ''}'
                '<w:tblW w:w="${cw * cells.length}" w:type="dxa"/>'
                '<w:tblLayout w:type="fixed"/></w:tblPr><w:tblGrid>'
                '${'<w:gridCol w:w="$cw"/>' * cells.length}</w:tblGrid><w:tr>'
                '${cells.map((cell) => tcX(pp(runsOf(boldSpans(cell)), rtl: r), cw)).join()}'
                '</w:tr></w:tbl>'
                '<w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="20" w:lineRule="exact"/></w:pPr></w:p>');
          } else if (al == 'c') {
            c.write(pp(runsOf(spans), rtl: r, jc: 'center'));
          } else if (al == 'l') {
            c.write(pp(runsOf(spans), rtl: false, jc: 'left'));
          } else if (al == 'r') {
            c.write(pp(runsOf(spans), rtl: false, jc: 'right'));
          } else {
            c.write(pp(runsOf(spans), rtl: r));
          }
        }
      }
      for (final f in fxs[i].formulas) {
        c.write(addPic(f.bytes, (f.w * kFxScale * 12700).round(),
            (f.h * kFxScale * 12700).round(), f.rtl ? 'right' : 'left',
            ind: f.rtl ? 0 : 160));
      }
      if (q.image != null && File(q.image!).existsSync()) {
        final sz = await imgSize(q.image!);
        if (sz != null) {
          final imgOnly = q.text.trim().isEmpty && !q.imgManual;
          double cx, cy;
          String jc;
          if (imgOnly) {
            // تصویر به جای صورت سؤال: تمام عرض سلول، چسبیده به راست
            cx = 9600 * 635.0;
            cy = cx * sz.height / sz.width;
            const maxH = 7920000.0; // حدود ۲۲ سانتی‌متر
            if (cy > maxH) {
              cy = maxH;
              cx = cy * sz.width / sz.height;
            }
            jc = 'right';
          } else {
            final bw = q.imgW * 360000;
            final bh = q.imgH * 360000;
            final s = math.min(bw / sz.width, bh / sz.height);
            cx = sz.width * s;
            cy = sz.height * s;
            jc = q.imgAlign == 'l' ? 'left' : (q.imgAlign == 'r' ? 'right' : 'center');
          }
          c.write(addPic(
              File(q.image!).readAsBytesSync(), cx.round(), cy.round(), jc));
        }
      }
      if (q.type == 'mc' && q.options.any((o) => o.isNotEmpty)) {
        for (var k = 0; k < 4; k++) {
          final line = '${lab[k]}) ${q.options[k]}';
          final r = isRtl(line);
          c.write(pp(rp(line, sz: 22, rtl: r), rtl: r));
        }
      } else if (q.type == 'tf') {
        c.write(pp(
            rp(
                rtlQ
                    ? '(     ) صحیح          (     ) غلط'
                    : '(     ) True          (     ) False',
                sz: 22,
                rtl: rtlQ),
            rtl: rtlQ));
      } else if (q.type == 'desc') {
        final n = math.min(30, math.max(0, q.lines));
        for (var k = 0; k < n; k++) {
          c.write(
              '<w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="480" w:lineRule="exact"/></w:pPr></w:p>');
        }
      }
      if (c.isEmpty) c.write('<w:p/>');
      body.write(trX(
        tcX(pp(rp(fa('${i + 1}'), sz: 22, rtl: false), center: true, rtl: false),
                560,
                va: 'center') +
            tcX(c.toString(), 10260) +
            tcX(pp(rp(num2(q.points), sz: 22, rtl: false), center: true, rtl: false),
                520,
                va: 'center'),
        h: 600,
      ));
    }
    // ردیف پایانی: «موفق باشید» + جمع بارم
    body.write(trX(
      tcX('<w:p/>', 560, va: 'center') +
          tcX(pp(rp('موفق باشید', sz: 24, b: true), center: true), 10260,
              va: 'center') +
          tcX(pp(rp(num2(total), sz: 22, b: true, rtl: false),
                  center: true, rtl: false),
              520,
              va: 'center'),
      h: 560,
    ));
    body.write('</w:tbl><w:p/>');

    const ns =
        'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"';
    const xmlHead = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';

    final documentXml = '$xmlHead<w:document $ns><w:body>$body'
        '<w:sectPr><w:footerReference w:type="default" r:id="rIdFooter1"/>'
        '<w:pgSz w:w="11906" w:h="16838"/>'
        '<w:pgMar w:top="283" w:right="283" w:bottom="567" w:left="283" w:header="400" w:footer="400" w:gutter="0"/>'
        '<w:bidi/></w:sectPr></w:body></w:document>';

    const contentTypes =
        '$xmlHead<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Default Extension="png" ContentType="image/png"/>'
        '<Default Extension="jpeg" ContentType="image/jpeg"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>'
        '</Types>';

    const rootRels =
        '$xmlHead<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        '</Relationships>';

    final docRels =
        '$xmlHead<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">$rels'
        '<Relationship Id="rIdFooter1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>'
        '</Relationships>';
    final logoBytes = await loadLogo();
    final logoRun = logoBytes == null
        ? ''
        : '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
            '<wp:extent cx="203200" cy="203200"/><wp:docPr id="9999" name="Logo"/>'
            '<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>'
            '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
            '<pic:pic><pic:nvPicPr><pic:cNvPr id="9999" name="logo.png"/><pic:cNvPicPr/></pic:nvPicPr>'
            '<pic:blipFill><a:blip r:embed="rIdLogo"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
            '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="203200" cy="203200"/></a:xfrm>'
            '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
            '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>'
            '<w:r><w:t xml:space="preserve">  </w:t></w:r>';
    final footerXml =
        '$xmlHead<w:ftr $ns><w:p><w:pPr><w:bidi/><w:jc w:val="center"/></w:pPr>'
        '$logoRun${rp(kSignature, sz: 18, b: true)}</w:p></w:ftr>';
    final footerRels =
        '$xmlHead<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '${logoBytes == null ? '' : '<Relationship Id="rIdLogo" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/logo.png"/>'}'
        '</Relationships>';

    final arc = Archive();
    void add(String n, List<int> b) => arc.addFile(ArchiveFile(n, b.length, b));
    add('[Content_Types].xml', utf8.encode(contentTypes));
    add('_rels/.rels', utf8.encode(rootRels));
    add('word/document.xml', utf8.encode(documentXml));
    add('word/_rels/document.xml.rels', utf8.encode(docRels));
    add('word/footer1.xml', utf8.encode(footerXml));
    add('word/_rels/footer1.xml.rels', utf8.encode(footerRels));
    if (logoBytes != null) add('word/media/logo.png', logoBytes);
    media.forEach((k, v) => add('word/media/$k', v));

    final z = ZipEncoder().encode(arc) as List<int>;
    return Uint8List.fromList(z);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: bar('آزمون بساز'),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: kBlue,
        foregroundColor: Colors.white,
        onPressed: () => edit(),
        icon: const Icon(Icons.add),
        label: const Text('افزودن سؤال'),
      ),
      body: Column(children: [
        // دکمه‌های خروجی
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Row(children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFD32F2F),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: exportPdf,
                icon: const Icon(Icons.picture_as_pdf),
                label: const Text('خروجی PDF',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF1565C0),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: exportDocx,
                icon: const Icon(Icons.description),
                label: const Text('خروجی Word',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
              ),
            ),
          ]),
        ),
        // انتخاب سربرگ + کلید روشن/خاموش
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Row(children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: useHdr ? editHeader : null,
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                        colors: useHdr
                            ? [const Color(0xFFFF9800), const Color(0xFFEF6C00)]
                            : [Colors.grey.shade400, Colors.grey.shade500]),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(children: [
                    const Icon(Icons.badge, color: Colors.white),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('انتخاب سربرگ',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16)),
                            Text(
                                hdr['school'].isEmpty
                                    ? 'برای ویرایش مشخصات سربرگ بزنید'
                                    : '${hdr['school']}  ${hdr['subject']} ${hdr['grade']}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.white70, fontSize: 12)),
                          ]),
                    ),
                    const Icon(Icons.edit, color: Colors.white),
                  ]),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Switch(
              value: useHdr,
              onChanged: (v) {
                setState(() => useHdr = v);
                save();
              },
            ),
          ]),
        ),
        // کادر سؤال‌ها: لیست سؤال‌ها + در انتها تعداد سؤال و جمع بارم
        Expanded(
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 84),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.55),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: kBlue.withOpacity(0.35), width: 1.5),
            ),
            child: Column(children: [
              Expanded(
                child: qs.isEmpty
                    ? const Center(child: Text('هنوز سؤالی ندارید'))
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                        itemCount: qs.length,
                        itemBuilder: (c, i) {
                          final q = qs[i];
                          return Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16)),
                            child: ListTile(
                              leading: CircleAvatar(
                                  backgroundColor: kBlue,
                                  foregroundColor: Colors.white,
                                  child: Text(fa('${i + 1}'))),
                              title: Text(
                                  q.text.isEmpty
                                      ? (q.formula.isNotEmpty
                                          ? 'سؤال فرمولی'
                                          : 'سؤال تصویری')
                                      : plainText(q.text),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis),
                              subtitle: Text(
                                  '${typeName(q.type)} - ${num2(q.points)} نمره${q.image != null ? ' - دارای تصویر' : ''}${q.formula.isNotEmpty ? ' - دارای فرمول' : ''}'),
                              onTap: () => edit(i),
                              onLongPress: () => qMenu(i),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: 'ویرایش سؤال',
                                    icon: const Icon(Icons.edit, color: kBlue),
                                    onPressed: () => edit(i),
                                  ),
                                  IconButton(
                                    tooltip: 'حذف سؤال',
                                    icon: const Icon(Icons.delete,
                                        color: Colors.redAccent),
                                    onPressed: () {
                                      setState(() => qs.removeAt(i));
                                      save();
                                    },
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                decoration: BoxDecoration(
                  color: kBlue.withOpacity(0.08),
                  border: Border(
                      top: BorderSide(color: kBlue.withOpacity(0.35))),
                  borderRadius: const BorderRadius.vertical(
                      bottom: Radius.circular(17)),
                ),
                child: Text(
                    'تعداد سؤال: ${fa('${qs.length}')}   |   جمع بارم: ${num2(total)}${Lic.premium ? '' : '   |   آزمون رایگان باقی‌مانده: ${fa('${Lic.left}')}'}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: kBlue, fontWeight: FontWeight.bold)),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class HeaderEditor extends StatefulWidget {
  final Hdr h;
  const HeaderEditor({super.key, required this.h});
  @override
  State<HeaderEditor> createState() => _HeaderEditorState();
}

class _HeaderEditorState extends State<HeaderEditor> {
  late final Map<String, TextEditingController> c;
  String htype = 'full';
  String logo = '';
  double logoSize = 60;

  static const midKeys = ['school', 'grade', 'subject', 'teacher', 'date'];

  @override
  void initState() {
    super.initState();
    c = {
      for (final k in hdrLabels.keys) k: TextEditingController(text: widget.h[k])
    };
    htype = widget.h.type;
    logo = widget.h['logo'];
    logoSize = widget.h.logoSize;
  }

  Future<void> pickLogo() async {
    final p = await pickImage();
    if (p != null && mounted) setState(() => logo = p);
  }

  Widget typeCard(String v, String title, String sub, IconData ic) {
    final sel = htype == v;
    return Card(
      color: sel ? kBlue.withOpacity(0.12) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: sel ? kBlue : Colors.black12, width: sel ? 2 : 1),
      ),
      child: ListTile(
        leading: Icon(ic, color: kBlue),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(sub),
        trailing: sel ? const Icon(Icons.check_circle, color: kBlue) : null,
        onTap: () => setState(() => htype = v),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final keys = htype == 'mid' ? midKeys : hdrLabels.keys.toList();
    return Scaffold(
      appBar: bar('سربرگ آزمون'),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('نوع سربرگ را انتخاب کنید',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        typeCard('full', 'سربرگ کامل',
            'همه‌ی مشخصات: اداره، آموزشگاه، نوبت، زمان و ...', Icons.article),
        typeCard('mid', 'سربرگ میان‌ترم',
            'ساده: نام، مدرسه، کلاس، درس، تاریخ و دبیر', Icons.edit_note),
        typeCard('official', 'سربرگ رسمی با لوگو',
            'مثل سربرگ کامل + لوگوی مدرسه با اندازه‌ی قابل تنظیم', Icons.verified),
        typeCard('seal', 'سربرگ با مهر آموزشگاه و کادر تصحیح',
            'مهر آموزشگاه، تعداد سؤال خودکار، کادر تصحیح و تجدید نظر', Icons.approval),
        const SizedBox(height: 10),
        if (htype == 'official') ...[
          Card(
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: Colors.black12)),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('لوگوی مدرسه',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                if (logo.isNotEmpty && File(logo).existsSync())
                  Center(
                    child: Image.file(File(logo),
                        height: logoSize, fit: BoxFit.contain),
                  ),
                const SizedBox(height: 8),
                Row(children: [
                  FilledButton.tonalIcon(
                    onPressed: pickLogo,
                    icon: const Icon(Icons.add_photo_alternate),
                    label: Text(logo.isEmpty ? 'افزودن لوگو' : 'تغییر لوگو'),
                  ),
                  const SizedBox(width: 8),
                  if (logo.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => setState(() => logo = ''),
                      icon: const Icon(Icons.delete, color: Colors.redAccent),
                      label: const Text('حذف لوگو',
                          style: TextStyle(color: Colors.redAccent)),
                    ),
                ]),
                const SizedBox(height: 6),
                Text('اندازه‌ی لوگو: ${fa(logoSize.round().toString())}'),
                Slider(
                  value: logoSize,
                  min: 30,
                  max: 120,
                  divisions: 18,
                  onChanged: (v) => setState(() => logoSize = v),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 10),
        ],
        for (final k in keys)
          field(c[k]!, k == 'grade' && htype == 'mid' ? 'کلاس' : hdrLabels[k]!),
        FilledButton(
          style: FilledButton.styleFrom(
              backgroundColor: kBlue, padding: const EdgeInsets.all(16)),
          onPressed: () {
            Navigator.pop(
                context,
                Hdr({
                  for (final k in hdrLabels.keys) k: c[k]!.text.trim(),
                  'htype': htype,
                  'logo': htype == 'official' ? logo : '',
                  'logoSize': logoSize.round().toString(),
                }));
          },
          child: const Text('ذخیره سربرگ', style: TextStyle(fontSize: 16)),
        ),
      ]),
    );
  }
}

// ---------------- ویرایش سؤال ----------------
class Editor extends StatefulWidget {
  final Q? q;
  const Editor({super.key, this.q});
  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> {
  String type = 'desc'; // پیش‌فرض: تشریحی
  String? image;
  double imgW = 10, imgH = 6;
  String imgAlign = 'c';
  bool manual = false;
  bool showFx = false;
  final text = TextEditingController();
  final formula = TextEditingController();
  final pts = TextEditingController(text: '1');
  final lines = TextEditingController();
  final opts = List.generate(4, (_) => TextEditingController());

  // (برچسب دکمه، متن درج‌شده، تعداد نویسه‌ی بازگشت مکان‌نما از انتها)
  static const syms = <(String, String, int)>[
    ('کسر  a⁄b', '()/()', 4),
    ('بالا راست (توان)', '^()', 1),
    ('پایین راست (اندیس)', '_()', 1),
    ('بالا چپ', ' ^()', 1),
    ('پایین چپ', ' _()', 1),
    ('ریشه  √', '√()', 1),
    ('قدر مطلق | |', '||', 1),
    ('بالا و پایین چپ (جرمی/اتمی)', ' ^()_()', 4),
    ('( )', '()', 1),
    ('[ ]', '[]', 1),
    ('{ }  مجموعه', '{}', 1),
    ('<', '<', 0),
    ('>', '>', 0),
    ('≤', '≤', 0),
    ('≥', '≥', 0),
    ('≠', '≠', 0),
    ('≈', '≈', 0),
    ('=', '=', 0),
    ('+', '+', 0),
    ('−', '−', 0),
    ('×', '×', 0),
    ('÷', '÷', 0),
    ('±', '±', 0),
    ('x²', '²', 0),
    ('x³', '³', 0),
    ('∈', '∈', 0),
    ('∉', '∉', 0),
    ('⊂', '⊂', 0),
    ('⊄', '⊄', 0),
    ('∪', '∪', 0),
    ('∩', '∩', 0),
    ('∅', '∅', 0),
    ('∞', '∞', 0),
    ('π', 'π', 0),
    ('°', '°', 0),
    ('θ', 'θ', 0),
    ('α', 'α', 0),
    ('β', 'β', 0),
    ('Δ', 'Δ', 0),
    ('→', '→', 0),
    ('⇒', '⇒', 0),
    ('⇔', '⇔', 0),
    ('∠', '∠', 0),
    ('△', '△', 0),
    ('⊥', '⊥', 0),
    ('∥', '∥', 0),
    ('≅', '≅', 0),
    ('∑', '∑', 0),
    ('∫', '∫', 0),
  ];

  @override
  void initState() {
    super.initState();
    ensureFxFont().then((_) {
      if (mounted) setState(() {});
    });
    final q = widget.q;
    if (q != null) {
      type = q.type;
      text.text = q.text;
      formula.text = q.formula;
      showFx = q.formula.isNotEmpty;
      pts.text = q.points.toString();
      image = q.image;
      imgW = q.imgW.clamp(1.0, 16.0).toDouble();
      imgH = q.imgH.clamp(1.0, 15.0).toDouble();
      imgAlign = q.imgAlign;
      manual = q.imgManual;
      lines.text = q.lines > 0 ? '${q.lines}' : '';
      for (var i = 0; i < 4; i++) {
        opts[i].text = q.options[i];
      }
    }
  }

  // ---- قالب‌بندی متن سؤال: بولد و اندازه‌ی فونت ----
  (int, int) _lineBounds(String t, int a, int b) {
    final ls = a <= 0 ? 0 : t.lastIndexOf('\n', a - 1) + 1;
    var le = t.indexOf('\n', b);
    if (le < 0) le = t.length;
    return (ls, le);
  }

  void toggleBold() {
    final t = text.text;
    var sel = text.selection;
    if (!sel.isValid) sel = TextSelection.collapsed(offset: t.length);
    var a = sel.start, b = sel.end;
    if (a == b) {
      final lb = _lineBounds(t, a, b);
      a = lb.$1;
      b = lb.$2;
      final m = _optRe.firstMatch(t.substring(a, b));
      if (m != null) a += m.end;
    }
    if (a >= b) return;
    final seg = t.substring(a, b);
    String ns;
    if (seg.length >= 4 && seg.startsWith('**') && seg.endsWith('**')) {
      ns = seg.substring(2, seg.length - 2);
    } else {
      ns = '**$seg**';
    }
    text.value = TextEditingValue(
      text: t.replaceRange(a, b, ns),
      selection: TextSelection(baseOffset: a, extentOffset: a + ns.length),
    );
    setState(() {});
  }

  void _mapLines(String Function(String) f) {
    final t = text.text;
    var sel = text.selection;
    if (!sel.isValid) sel = TextSelection.collapsed(offset: t.length);
    final lb = _lineBounds(t, sel.start, sel.end);
    final out = t.substring(lb.$1, lb.$2).split('\n').map(f).join('\n');
    text.value = TextEditingValue(
      text: t.replaceRange(lb.$1, lb.$2, out),
      selection: TextSelection.collapsed(offset: lb.$1 + out.length),
    );
    setState(() {});
  }

  void setSize(int? n) => _mapLines(
      (l) => composeLine(stripSize(l), n?.toDouble(), lineAlign(l)));

  void setAlign(String a) =>
      _mapLines((l) => composeLine(stripSize(l), lineSize(l), a));

  void ins(String s, int back) {
    final v = formula.value;
    final sel = v.selection;
    final st = sel.isValid ? sel.start : v.text.length;
    final en = sel.isValid ? sel.end : v.text.length;
    final t = v.text.replaceRange(st, en, s);
    formula.value = TextEditingValue(
      text: t,
      selection: TextSelection.collapsed(offset: st + s.length - back),
    );
    setState(() {});
  }

  // درج فرمول در متن سؤال (محل مکان‌نما) و خالی کردن کادر فرمول
  void insertFormula() {
    final f = formula.text
        .split('\n')
        .map((e) => e.replaceAll(r'$', '').trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (f.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('ابتدا فرمول را بنویسید')));
      return;
    }
    final ins = f.map((e) => '\$$e\$').join(' ');
    final v = text.value;
    final sel = v.selection;
    final st = sel.isValid ? sel.start : v.text.length;
    final en = sel.isValid ? sel.end : v.text.length;
    final before = v.text.substring(0, st);
    final after = v.text.substring(en);
    final pre = (before.isEmpty || before.endsWith(' ') || before.endsWith('\n'))
        ? ''
        : ' ';
    final post =
        (after.isEmpty || after.startsWith(' ') || after.startsWith('\n'))
            ? ''
            : ' ';
    final mid = '$pre$ins$post';
    text.value = TextEditingValue(
      text: '$before$mid$after',
      selection: TextSelection.collapsed(offset: before.length + mid.length),
    );
    formula.clear();
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('فرمول در متن سؤال درج شد. فرمول بعدی را بنویسید.')));
  }

  Future<void> startManual() async {
    var w = 16.0;
    var h = 10.0;
    final sz = image == null ? null : await imgSize(image!);
    if (sz != null) {
      h = w * sz.height / sz.width;
      if (h > 15) {
        h = 15;
        w = h * sz.width / sz.height;
      }
    }
    setState(() {
      manual = true;
      imgW = double.parse(w.clamp(1.0, 16.0).toStringAsFixed(1));
      imgH = double.parse(h.clamp(1.0, 15.0).toStringAsFixed(1));
      imgAlign = 'r';
    });
  }

  Future<void> choose() async {
    final p = await pickImage();
    if (p == null) return;
    var w = 10.0;
    var h = 6.0;
    final sz = await imgSize(p);
    if (sz != null) {
      h = w * sz.height / sz.width;
      if (h > 12) {
        h = 12;
        w = h * sz.width / sz.height;
      }
    }
    setState(() {
      image = p;
      imgW = double.parse(w.clamp(1.0, 16.0).toStringAsFixed(1));
      imgH = double.parse(h.clamp(1.0, 15.0).toStringAsFixed(1));
    });
  }

  @override
  Widget build(BuildContext context) {
    final fLines =
        formula.text.split('\n').where((e) => e.trim().isNotEmpty).toList();
    final imgOnly = text.text.trim().isEmpty && image != null && !manual;
    return Scaffold(
      appBar: bar('سؤال'),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'desc', label: Text('تشریحی')),
            ButtonSegment(value: 'mc', label: Text('چهارگزینه‌ای')),
          ],
          selected: {type},
          onSelectionChanged: (s) => setState(() => type = s.first),
        ),
        const SizedBox(height: 16),
        Wrap(spacing: 8, runSpacing: 4, children: [
          FilledButton.tonalIcon(
            onPressed: toggleBold,
            icon: const Icon(Icons.format_bold),
            label: const Text('بولد'),
          ),
          const SizedBox(width: 8),
          PopupMenuButton<int>(
            tooltip: 'اندازه‌ی فونت',
            onSelected: (v) => setSize(v == 0 ? null : v),
            itemBuilder: (c) => [
              const PopupMenuItem(value: 0, child: Text('اندازه‌ی پیش‌فرض')),
              for (final n in [10, 11, 12, 13, 14, 16, 18, 20, 24])
                PopupMenuItem(value: n, child: Text('اندازه ${fa('$n')}')),
            ],
            child: Chip(
              avatar: const Icon(Icons.format_size, size: 18),
              label: const Text('اندازه‌ی فونت'),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'چیدمان خط',
            onSelected: (v) => setAlign(v == 'd' ? '' : v),
            itemBuilder: (c) => const [
              PopupMenuItem(value: 'd', child: Text('پیش‌فرض')),
              PopupMenuItem(value: 'r', child: Text('راست‌چین')),
              PopupMenuItem(value: 'c', child: Text('وسط‌چین')),
              PopupMenuItem(value: 'l', child: Text('چپ‌چین')),
              PopupMenuItem(
                  value: 'j', child: Text('پخش در عرض (گزینه‌ها تا لبه‌ی چپ)')),
            ],
            child: Chip(
              avatar: const Icon(Icons.format_align_center, size: 18),
              label: const Text('چیدمان خط'),
            ),
          ),
        ]),
        const Padding(
          padding: EdgeInsets.only(top: 4, bottom: 8),
          child: Text(
              'بولد: متن را انتخاب کنید و «بولد» بزنید. اندازه و چیدمان برای خطی که مکان‌نما در آن است اعمال می‌شود. فاصله‌ی چند اسپیسی در خروجی حفظ می‌شود. برای گزینه‌ها: بین هر گزینه دو اسپیس بگذارید و «چیدمان خط ← پخش در عرض» را بزنید تا گزینه‌ی آخر به لبه‌ی چپ برسد. برای فاصله بین دو بخش، یک خط خالی بگذارید.',
              style: TextStyle(fontSize: 11, color: Colors.black54)),
        ),
        field(text, 'متن سؤال (اگر صورت سؤال در تصویر است، خالی بگذارید)',
            lines: 2, onChanged: (_) => setState(() {})),
        if (hasMathMark(plainText(text.text)))
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: kBlue.withOpacity(0.3))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('پیش‌نمایش سؤال با فرمول‌ها',
                    style: TextStyle(fontSize: 11, color: Colors.black54)),
                const SizedBox(height: 6),
                for (final l in plainText(text.text).split('\n'))
                  if (l.trim().isNotEmpty)
                    Align(
                      alignment: lineRtl(l)
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: fxLineWidget(l.trim(),
                          textMode: true,
                          fs: 18,
                          maxW: MediaQuery.of(context).size.width - 70),
                    ),
              ],
            ),
          ),

        // ---- دکمه فرمول ریاضی ----
        OutlinedButton.icon(
          onPressed: () => setState(() => showFx = !showFx),
          icon: const Icon(Icons.functions),
          label: Text(showFx ? 'بستن فرمول ریاضی' : 'فرمول ریاضی'),
        ),
        if (showFx) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 0, children: [
            for (final s in syms)
              ActionChip(
                label: Text(s.$1, style: const TextStyle(fontSize: 15)),
                onPressed: () => ins(s.$2, s.$3),
              ),
          ]),
          const SizedBox(height: 6),
          TextField(
            controller: formula,
            textDirection: hasPersian(formula.text)
                ? TextDirection.rtl
                : TextDirection.ltr,
            textAlign:
                hasPersian(formula.text) ? TextAlign.right : TextAlign.left,
            minLines: 2,
            maxLines: 5,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(fontSize: 17),
            decoration: InputDecoration(
              filled: true,
              fillColor: Colors.white,
              helperMaxLines: 3,
              helperText:
                  'کسر: ۱/۲ یا (x+1)/(2)   •   توان: x^2   •   اندیس: x_1   •   ریشه: √(x)   •   قدر مطلق: |x|\nعدد جرمی/اتمی (سمت چپ نماد): ^14_6C (اول خط یا بعد از فاصله)   •   ارقام و کلمات فارسی را هر جا خواستید بنویسید.',
              labelText: 'فرمول را بنویسید (هر خط یک فرمول)',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
            ),
          ),
          for (final l in fLines)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.all(8),
              width: double.infinity,
              decoration: BoxDecoration(
                  color: Colors.white, borderRadius: BorderRadius.circular(12)),
              child: Align(
                alignment: hasPersian(l)
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: fxLineWidget(l.trim(),
                      textMode: false,
                      fs: 22,
                      maxW: MediaQuery.of(context).size.width - 70),
                ),
              ),
            ),
          const SizedBox(height: 8),
          FilledButton.icon(
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF2E7D32),
                padding: const EdgeInsets.all(12)),
            onPressed: insertFormula,
            icon: const Icon(Icons.add_circle),
            label: const Text('درج فرمول در متن سؤال'),
          ),
        ],
        const SizedBox(height: 16),

        // ---- تصویر ----
        OutlinedButton.icon(
          onPressed: choose,
          icon: const Icon(Icons.image),
          label: Text(image == null ? 'درج تصویر' : 'تغییر تصویر'),
        ),
        if (image != null) ...[
          const SizedBox(height: 8),
          if (imgOnly) ...[
            Container(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                  color: const Color(0xFFE3F2FD),
                  borderRadius: BorderRadius.circular(12)),
              child: const Text(
                  'چون متن سؤال خالی است، تصویر به‌عنوان صورت سؤال و با عرض کامل سلول چاپ می‌شود.'),
            ),
            Image.file(File(image!), fit: BoxFit.contain),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: startManual,
              icon: const Icon(Icons.aspect_ratio),
              label: const Text('تغییر اندازه‌ی تصویر'),
            ),
          ] else ...[
            if (text.text.trim().isEmpty)
              OutlinedButton.icon(
                onPressed: () => setState(() => manual = false),
                icon: const Icon(Icons.fit_screen),
                label: const Text('برگشت به عرض کامل'),
              ),
            Align(
              alignment: imgAlign == 'l'
                  ? Alignment.centerLeft
                  : (imgAlign == 'r' ? Alignment.centerRight : Alignment.center),
              child: SizedBox(
                width: imgW * 20,
                height: imgH * 20,
                child: Image.file(File(image!), fit: BoxFit.contain),
              ),
            ),
            Text('عرض: ${num2(imgW)} سانتی‌متر'),
            Slider(
              value: imgW,
              min: 1,
              max: 16,
              divisions: 150,
              onChanged: (v) =>
                  setState(() => imgW = double.parse(v.toStringAsFixed(1))),
            ),
            Text('ارتفاع: ${num2(imgH)} سانتی‌متر'),
            Slider(
              value: imgH,
              min: 1,
              max: 15,
              divisions: 140,
              onChanged: (v) =>
                  setState(() => imgH = double.parse(v.toStringAsFixed(1))),
            ),
            const Text('جایگاه تصویر'),
            const SizedBox(height: 4),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'l', label: Text('چپ')),
                ButtonSegment(value: 'c', label: Text('وسط')),
                ButtonSegment(value: 'r', label: Text('راست')),
              ],
              selected: {imgAlign},
              onSelectionChanged: (s) => setState(() => imgAlign = s.first),
            ),
          ],
          TextButton.icon(
            onPressed: () => setState(() => image = null),
            icon: const Icon(Icons.delete, color: Colors.redAccent),
            label: const Text('حذف تصویر'),
          ),
        ],
        const SizedBox(height: 12),
        if (type == 'mc')
          for (var i = 0; i < 4; i++) field(opts[i], 'گزینه ${kLabels[i]}'),
        if (type == 'desc')
          field(lines, 'تعداد خط پاسخ (خالی یا ۰ = بدون فضای پاسخ)',
              kb: TextInputType.number),
        field(pts, 'بارم (نمره) - مثال: ۲/۵',
            kb: const TextInputType.numberWithOptions(decimal: true)),
        FilledButton(
          style: FilledButton.styleFrom(
              backgroundColor: kBlue, padding: const EdgeInsets.all(16)),
          onPressed: () {
            if (text.text.trim().isEmpty &&
                image == null &&
                formula.text.trim().isEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('متن، تصویر یا فرمول سؤال را وارد کنید')));
              return;
            }
            Navigator.pop(
                context,
                Q(
                  type: type,
                  text: text.text.trim(),
                  formula: formula.text.trim(),
                  options: opts.map((e) => e.text.trim()).toList(),
                  points: double.tryParse(toEn(pts.text.trim())) ?? 1,
                  image: image,
                  imgW: imgW,
                  imgH: imgH,
                  imgAlign: imgAlign,
                  imgManual: manual,
                  lines: math.min(
                      30, math.max(0, int.tryParse(toEn(lines.text.trim())) ?? 0)),
                ));
          },
          child: const Text('ثبت سؤال', style: TextStyle(fontSize: 16)),
        ),
      ]),
    );
  }
}
