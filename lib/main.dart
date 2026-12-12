import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'browser.dart';
import 'subscription.dart';

const repo = String.fromEnvironment('REPO');

// [الاسم، الرابط، صفحة الرصيد، العملة، صفحة السحب، الحد الأدنى للسحب بعملة الموقع]
const defaultSites = [
  ['PR Social', 'https://pr.social/?ref=8645fc71', 'https://pr.social/dashboard', 'USD', 'https://pr.social/wallet?do=withdraw', '0.10'],
  ['تفاعل', 'https://tfa3al.com/?ref=1D8F462E', 'https://tfa3al.com/earn', 'USD', 'https://tfa3al.com/withdraw', '1'],
  ['VieFaucet', 'https://viefaucet.com?r=668bf78133803bd06aeaa479', 'https://viefaucet.com/app/dashboard', 'USD', 'https://viefaucet.com/app/withdraw', '0.01'],
  ['Aviso', 'https://aviso.bz/tasks-youtube', 'https://aviso.bz/tasks-youtube', 'RUB', 'https://aviso.bz/payment', '15'],
];

double? rubPerUsd; // سعر الدولار بالروبل
double? egpPerUsd; // سعر الدولار بالجنيه المصري

/// يحوّل الرصيد المقروء لدولار حسب عملة الموقع (null لو سعر الروبل مش متاح)
double? toUsd(Site s, double v) =>
    s.currency == 'RUB' ? (rubPerUsd == null ? null : v / rubPerUsd!) : v;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initUserAgent(); // بصمة متصفح حقيقية علشان الكابتشا تشتغل
  runApp(const MakasbiApp());
}

class MakasbiApp extends StatelessWidget {
  const MakasbiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'earn now',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF16A34A),
        scaffoldBackgroundColor: const Color(0xFFF3F6F4),
      ),
      home: const HomePage(),
    );
  }
}

class Site {
  String name;
  String url;
  double amount;
  String? selector; // مكان الرصيد في صفحة الموقع
  String? balanceUrl; // الصفحة اللي اتلقط منها الرصيد
  String? page; // صفحة الرصيد اللي البرنامج يدوّر فيها
  String? withdraw; // صفحة السحب
  double? minW; // الحد الأدنى للسحب بعملة الموقع
  bool? logged; // متسجّل دخول؟ (null = لسه ماتعرفش)
  String currency; // USD أو RUB
  Site(this.name, this.url, this.amount,
      {this.selector, this.balanceUrl, this.page, this.withdraw, this.minW, this.logged, this.currency = 'USD'});

  bool get auto => selector != null && selector!.isNotEmpty; // بيتقري تلقائي
  bool get off => selector == ''; // المستخدم وقّف القراءة التلقائية

  Map<String, dynamic> toJson() =>
      {'n': name, 'u': url, 'a': amount, 's': selector, 'b': balanceUrl, 'p': page, 'w': withdraw, 'm': minW, 'l': logged, 'c': currency};
  factory Site.fromJson(Map<String, dynamic> j) => Site(
      j['n'] ?? '', j['u'] ?? '', (j['a'] ?? 0).toDouble(),
      selector: j['s'], balanceUrl: j['b'], page: j['p'], withdraw: j['w'], minW: (j['m'] as num?)?.toDouble(), logged: j['l'] as bool?, currency: j['c'] ?? 'USD');

  String get host => Uri.tryParse(url)?.host ?? url;

  /// موقع افتراضي من البرنامج: مينفعش يتعدل
  bool get isDefault => defaultSites.any((d) => baseHost(d[1]) == baseHost(url));
  String get iconUrl => 'https://www.google.com/s2/favicons?sz=128&domain=$host';
}

// عرض الرقم كامل من غير تقريب (لحد 8 أرقام عشرية) ومن غير أصفار زيادة
String fmt(double v) => v.toStringAsFixed(8).replaceFirst(RegExp(r'\.?0+$'), '');

/// الرصيد: أقصى 5 أرقام بعد العلامة العشرية، بالقطع من غير تقريب (والأصفار الزيادة بتتشال)
String fmtBal(double v) {
  var t = v.toString();
  if (t.contains('e') || t.contains('E')) {
    t = v.toStringAsFixed(20);
  }
  final d = t.indexOf('.');
  if (d >= 0) {
    if (t.length > d + 6) t = t.substring(0, d + 6); // يقطع عند 5 أرقام
    t = t.replaceFirst(RegExp(r'\.?0+$'), '');
  }
  return t;
}

String normalizeUrl(String u) {
  u = u.trim();
  if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'https://$u';
  return u;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<Site> sites = [];
  final Map<Site, TextEditingController> ctrls = {};
  SharedPreferences? prefs;
  String version = '';
  bool updating = false;
  bool refreshing = false;
  bool _busy = false; // قراءة شغالة دلوقتي (يدوي أو تلقائي)
  Timer? _autoTimer;
  String? newVer; // رقم الإصدار الجديد لو موجود

  double get total => sites.fold(0, (s, e) => s + e.amount);

  @override
  void initState() {
    super.initState();
    _load();
    // تحديث تلقائي مستمر: كل ثانية يشوف لو القراءة اللي قبلها خلصت ويبدأ اللي بعدها
    _autoTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _busy || updating || prefs == null) return;
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      if (ModalRoute.of(context)?.isCurrent != true) return; // المتصفح مفتوح: هو بيحدّث بنفسه
      _refreshBalances(silent: true);
    });
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    prefs = await SharedPreferences.getInstance();
    await Sub.init();
    final raw = prefs!.getString('sites');
    if (raw != null) {
      sites = (jsonDecode(raw) as List).map((e) => Site.fromJson(e)).toList();
    }
    if (!(prefs!.getBool('defaults_v1') ?? false)) {
      final hosts = sites.map((e) => e.host).toSet();
      for (final d in defaultSites) {
        final s = Site(d[0], d[1], 0);
        if (!hosts.contains(s.host)) sites.add(s);
      }
      await prefs!.setBool('defaults_v1', true);
    }
    if (!(prefs!.getBool('defaults_v2') ?? false)) {
      for (final d in defaultSites) {
        for (final s in sites.where((s) => baseHost(s.url) == baseHost(d[1]))) {
          s.page ??= d[2];
          s.currency = d[3];
        }
      }
      await prefs!.setBool('defaults_v2', true);
    }
    if (!(prefs!.getBool('defaults_v3') ?? false)) {
      for (final d in defaultSites) {
        for (final s in sites.where((s) => baseHost(s.url) == baseHost(d[1]))) {
          s.withdraw ??= d[4];
        }
      }
      await prefs!.setBool('defaults_v3', true);
    }
    if (!(prefs!.getBool('defaults_v4') ?? false)) {
      // تصحيح صفحة السحب القديمة بتاعة Aviso
      for (final s in sites.where((s) => s.withdraw == 'https://aviso.bz/pay')) {
        s.withdraw = 'https://aviso.bz/payment';
      }
      await prefs!.setBool('defaults_v4', true);
    }
    if (!(prefs!.getBool('defaults_v5') ?? false)) {
      for (final d in defaultSites) {
        for (final s in sites.where((s) => baseHost(s.url) == baseHost(d[1]))) {
          s.minW ??= double.tryParse(d[5]);
        }
      }
      await prefs!.setBool('defaults_v5', true);
    }
    if (!(prefs!.getBool('defaults_v6') ?? false)) {
      // الرصيد بقى يتقري من صفحة السحب: ندوّر عليه من جديد هناك
      for (final s in sites) {
        if (baseHost(s.url) == 'pr.social' && (s.withdraw == null || s.withdraw == 'https://pr.social/withdraw')) {
          s.withdraw = 'https://pr.social/wallet?do=withdraw';
        }
        if (!s.off) {
          s.selector = null;
          s.balanceUrl = null;
        }
      }
      await prefs!.setBool('defaults_v6', true);
    }
    if (!(prefs!.getBool('defaults_v7') ?? false)) {
      // تفاعل: الرصيد يتقري من صفحة السحب tfa3al.com/withdraw
      for (final s in sites.where((s) => baseHost(s.url) == 'tfa3al.com')) {
        s.withdraw = 'https://tfa3al.com/withdraw';
        if (!s.off) {
          s.selector = null;
          s.balanceUrl = null;
        }
      }
      await prefs!.setBool('defaults_v7', true);
    }
    if (!(prefs!.getBool('defaults_v8') ?? false)) {
      // VieFaucet كان بيقرا رقم غلط: ندوّر على الرصيد من جديد
      for (final s in sites.where((s) => baseHost(s.url) == 'viefaucet.com' && !s.off)) {
        s.selector = null;
        s.balanceUrl = null;
        s.amount = 0;
      }
      await prefs!.setBool('defaults_v8', true);
    }
    if (!(prefs!.getBool('defaults_v9') ?? false)) {
      // تفاعل: الرصيد يتقري من تحت "الأرباح المعتمدة المتاحة للسحب"
      for (final s in sites.where((s) => baseHost(s.url) == 'tfa3al.com' && !s.off)) {
        s.selector = null;
        s.balanceUrl = null;
      }
      await prefs!.setBool('defaults_v9', true);
    }
    if (!(prefs!.getBool('defaults_v10') ?? false)) {
      // VieFaucet: الرصيد يتقري من الداشبورد (الرقم الأخضر جنب USD تحت Balance)
      for (final s in sites.where((s) => baseHost(s.url) == 'viefaucet.com' && !s.off)) {
        s.selector = null;
        s.balanceUrl = null;
      }
      await prefs!.setBool('defaults_v10', true);
    }
    if (!(prefs!.getBool('defaults_v11') ?? false)) {
      // Aviso: الرصيد يتقري من صفحة tasks-youtube بعد تسجيل الدخول
      for (final s in sites.where((s) => baseHost(s.url) == 'aviso.bz' && !s.off)) {
        s.selector = null;
        s.balanceUrl = null;
      }
      await prefs!.setBool('defaults_v11', true);
    }
    if (!(prefs!.getBool('defaults_v12') ?? false)) {
      // Aviso: الرصيد يتقري من صفحة السحب aviso.bz/payment
      for (final s in sites.where((s) => baseHost(s.url) == 'aviso.bz')) {
        s.withdraw = 'https://aviso.bz/payment';
        if (!s.off) {
          s.selector = null;
          s.balanceUrl = null;
        }
      }
      await prefs!.setBool('defaults_v12', true);
    }
    await _save();
    for (final s in sites) {
      ctrls[s] = TextEditingController(text: s.amount == 0 ? '' : fmtBal(s.amount));
    }
    final info = await PackageInfo.fromPlatform();
    version = info.version;
    if (mounted) setState(() {});
    _restoreBrowser();
    if (!(prefs!.getBool('asked_install') ?? false)) await _askInstallPermission();
    _update(silent: true);
    await _loadRate();
    _refreshBalances();
  }

  Future<void> _loadRate() async {
    rubPerUsd = prefs!.getDouble('rub_rate');
    egpPerUsd = prefs!.getDouble('egp_rate');
    try {
      final r = await http
          .get(Uri.parse('https://open.er-api.com/v6/latest/USD'))
          .timeout(const Duration(seconds: 10));
      final rates = jsonDecode(r.body)['rates'];
      final v = (rates?['RUB'] as num?)?.toDouble();
      if (v != null && v > 0) {
        rubPerUsd = v;
        await prefs!.setDouble('rub_rate', v);
      }
      final e = (rates?['EGP'] as num?)?.toDouble();
      if (e != null && e > 0) {
        egpPerUsd = e;
        await prefs!.setDouble('egp_rate', e);
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// القيمة بالجنيه المصري (قطع من غير تقريب لحد رقمين عشريين)
  String? get totalEgp {
    final r = egpPerUsd;
    if (r == null) return null;
    final t = (total * r).toStringAsFixed(6);
    final d = t.indexOf('.');
    return t.substring(0, d + 3);
  }

  Future<void> _refreshBalances({bool silent = false}) async {
    final list = sites.where((s) => !s.off && balanceSource(s) != null).toList();
    if (list.isEmpty || _busy) return;
    _busy = true;
    if (!silent) setState(() => refreshing = true);
    for (final s in list) {
      final r = await readBalanceHeadless(balanceSource(s)!, s.auto ? s.selector : null,
          onLogin: (v) {
        s.logged = v;
        if (mounted) setState(() {});
      });
      final usd = r == null ? null : toUsd(s, r.$1);
      if (r != null && usd != null && mounted && !s.off) {
        setState(() {
          s.amount = usd;
          if (balanceLabel(balanceSource(s)!) != null) {
            s.balanceUrl = r.$3;
          } else if (!s.auto) {
            s.selector = r.$2;
            s.balanceUrl = r.$3;
          }
          ctrls[s]?.text = fmtBal(usd);
        });
      }
    }
    await _save();
    _busy = false;
    if (mounted && refreshing) setState(() => refreshing = false);
  }

  void _siteChanged(Site s) {
    if (!mounted) return;
    setState(() => ctrls[s]?.text = s.amount == 0 ? '' : fmtBal(s.amount));
    _save();
  }

  Future<void> _save() async =>
      prefs?.setString('sites', jsonEncode(sites.map((e) => e.toJson()).toList()));

  Future<void> _askInstallPermission() async {
    await prefs!.setBool('asked_install', true);
    if (await Permission.requestInstallPackages.isGranted || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('إذن تثبيت التطبيقات'),
        content: const Text('البرنامج محتاج إذن تثبيت التطبيقات علشان يقدر يحدّث نفسه لما تنزل نسخة جديدة.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لاحقًا')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('السماح')),
        ],
      ),
    );
    if (ok == true) await Permission.requestInstallPackages.request();
  }

  void _msg(String t) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(t)));

  Future<void> _editSite([Site? site]) async {
    if (site != null && site.isDefault) {
      _msg('ده موقع أساسي في البرنامج ومينفعش يتعدل');
      return;
    }
    if (site == null && !await requireSub(context)) return;
    if (!mounted) return;
    setState(() {}); // تحديث شارة الاشتراك
    final name = TextEditingController(text: site?.name ?? '');
    final url = TextEditingController(text: site?.url ?? '');
    final page = TextEditingController(text: site?.page ?? '');
    final wd = TextEditingController(text: site?.withdraw ?? '');
    final mn = TextEditingController(text: site?.minW == null ? '' : fmt(site!.minW!));
    var cur = site?.currency ?? 'USD';
    final res = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, ss) => AlertDialog(
        title: Text(site == null ? 'إضافة موقع' : 'تعديل الموقع'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'اسم الموقع')),
          const SizedBox(height: 8),
          TextField(
            controller: url,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'رابط الموقع', hintText: 'example.com'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: page,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'صفحة الرصيد (اختياري)'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: wd,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'صفحة السحب (اختياري)'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: mn,
            textDirection: TextDirection.ltr,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'الحد الأدنى للسحب بعملة الموقع (اختياري)'),
          ),
          const SizedBox(height: 8),
          Row(children: [
            const Text('عملة الموقع:'),
            const SizedBox(width: 12),
            DropdownButton<String>(
              value: cur,
              items: const [
                DropdownMenuItem(value: 'USD', child: Text('دولار \$')),
                DropdownMenuItem(value: 'RUB', child: Text('روبل ₽')),
              ],
              onChanged: (v) => ss(() => cur = v ?? 'USD'),
            ),
          ]),
          if (cur == 'RUB')
            Text(
              rubPerUsd == null
                  ? 'سعر الروبل هيتجاب أول ما النت يشتغل'
                  : 'الرصيد هيتحوّل لدولار (1\$ = ${fmt(rubPerUsd!)} ₽)',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
        ]),
        actions: [
          if (site?.auto ?? false)
            TextButton(
              onPressed: () => Navigator.pop(c, 'noauto'),
              child: const Text('إيقاف القراءة التلقائية'),
            ),
          if (site?.off ?? false)
            TextButton(
              onPressed: () => Navigator.pop(c, 'autoon'),
              child: const Text('تشغيل القراءة التلقائية'),
            ),
          if (site != null)
            TextButton(
              onPressed: () => Navigator.pop(c, 'delete'),
              child: const Text('حذف', style: TextStyle(color: Colors.red)),
            ),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, 'save'), child: const Text('حفظ')),
        ],
      )),
    );
    if ((res == 'noauto' || res == 'autoon') && site != null) {
      setState(() => site
        ..selector = res == 'noauto' ? '' : null
        ..balanceUrl = null
        ..currency = cur);
      if (res == 'autoon') _refreshBalances();
    } else if (res == 'delete' && site != null) {
      setState(() {
        sites.remove(site);
        ctrls.remove(site)?.dispose();
      });
    } else if (res == 'save') {
      if (url.text.trim().isEmpty) return _msg('اكتب رابط الموقع');
      final u = normalizeUrl(url.text);
      // تغيير رابط موقع موجود = زي إضافة موقع جديد
      if (site != null && baseHost(u) != baseHost(site.url) && !await requireSub(context)) return;
      final n = name.text.trim().isEmpty ? Uri.parse(u).host : name.text.trim();
      final pg = page.text.trim().isEmpty ? null : normalizeUrl(page.text);
      final w = wd.text.trim().isEmpty ? null : normalizeUrl(wd.text);
      final minW = double.tryParse(mn.text.trim().replaceAll(',', '.'));
      setState(() {
        if (site == null) {
          final s = Site(n, u, 0, page: pg, withdraw: w, minW: minW, currency: cur);
          sites.add(s);
          ctrls[s] = TextEditingController();
        } else {
          final changed = site.currency != cur || site.page != pg || site.withdraw != w;
          site
            ..name = n
            ..url = u
            ..page = pg
            ..withdraw = w
            ..minW = minW
            ..currency = cur;
          if (changed && site.auto) site.selector = null; // يدوّر تاني بالإعدادات الجديدة
        }
      });
      _refreshBalances();
    }
    _save();
  }

  /// يفتح المتصفح على الموقع (أو على رابط معيّن زي صفحة السحب)
  Future<void> _open(Site s, [String? url]) => Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => BrowserPage(
                site: s,
                onUpdate: () => _siteChanged(s),
                restoreTabs: url == null ? null : [url],
                initialZoom: prefs?.getInt(zoomKey) ?? 75)),
      );

  void _openWithdraw() => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => WithdrawPage(sites: sites, open: _open)),
      );

  /// لو البرنامج اتقفل وهو فاتح المتصفح، يرجّعه لنفس الصفحات
  void _restoreBrowser() {
    final raw = prefs!.getString(sessionKey);
    if (raw == null || !mounted) return;
    try {
      final m = jsonDecode(raw);
      final s = sites.firstWhere((e) => e.url == m['site']);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => BrowserPage(
            site: s,
            onUpdate: () => _siteChanged(s),
            restoreTabs: List<String>.from(m['tabs'] ?? []),
            restoreIndex: (m['cur'] ?? 0) as int,
            initialZoom: prefs?.getInt(zoomKey) ?? 75,
          ),
        ),
      );
    } catch (_) {
      prefs!.remove(sessionKey);
    }
  }

  // ================= التحديث =================
  bool _newer(String a, String b) {
    final x = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final y = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
      if (p != q) return p > q;
    }
    return false;
  }

  /// silent = فحص تلقائي عند فتح البرنامج: مش بيظهر حاجة إلا لو فيه إصدار جديد
  Future<void> _update({bool silent = false}) async {
    if (updating) return;
    if (repo.isEmpty) {
      if (!silent) _msg('التحديث يعمل فقط مع النسخة المبنية من GitHub');
      return;
    }
    setState(() => updating = true);
    try {
      final r = await http
          .get(Uri.parse('https://api.github.com/repos/$repo/releases/latest'))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 404) {
        throw 'لم يتم العثور على إصدار. تأكد أن المستودع Public';
      }
      if (r.statusCode != 200) throw 'خطأ من السيرفر (${r.statusCode})';
      final j = jsonDecode(r.body);
      final latest = (j['tag_name'] as String).replaceFirst('v', '');
      if (!_newer(latest, version)) {
        if (!silent) _msg('أنت على آخر إصدار ($version)');
        return;
      }
      if (mounted) setState(() => newVer = latest);
      final asset = (j['assets'] as List)
          .firstWhere((a) => (a['name'] as String).endsWith('.apk'), orElse: () => null);
      if (asset == null) throw 'لا يوجد ملف APK في الإصدار';
      // على الواي فاي والنت سريع: ينزل لوحده ويفتح التثبيت على طول
      if (silent && await _onWifi() && await Permission.requestInstallPackages.isGranted) {
        final f = await _bgDownload(asset['browser_download_url'], latest);
        if (f != null) {
          await OpenFilex.open(f.path, type: 'application/vnd.android.package-archive');
          return;
        }
      }
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.system_update_rounded, size: 40, color: Color(0xFF16A34A)),
          title: const Text('في إصدار جديد'),
          content: Text('نزل إصدار جديد من البرنامج ($latest)\nنسختك الحالية $version\n\nتحب تحمّله وتحدّث دلوقتي؟',
              textAlign: TextAlign.center),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('بعدين')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('تحميل')),
          ],
        ),
      );
      if (go != true) return;
      if (!await Permission.requestInstallPackages.isGranted) {
        await Permission.requestInstallPackages.request();
        if (!await Permission.requestInstallPackages.isGranted) {
          throw 'لازم تسمح بإذن تثبيت التطبيقات';
        }
      }
      final file = await _download(asset['browser_download_url'], latest);
      if (file == null) return;
      final res = await OpenFilex.open(file.path,
          type: 'application/vnd.android.package-archive');
      if (res.type != ResultType.done) throw 'تعذّر فتح ملف التثبيت: ${res.message}';
    } catch (e) {
      if (silent) return;
      if (e is SocketException || e is http.ClientException || e.toString().contains('Timeout')) {
        if (mounted) _msg('لا يوجد اتصال بالإنترنت');
        return;
      }
      if (mounted) _msg(e.toString());
    } finally {
      if (mounted) setState(() => updating = false);
    }
  }

  Future<bool> _onWifi() async {
    try {
      final r = await Connectivity().checkConnectivity();
      return r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return false;
    }
  }

  /// تنزيل في الخلفية من غير ما يسأل. لو النت طلع بطيء بيوقف ويرجّع null
  Future<File?> _bgDownload(String url, String ver) async {
    const minSpeed = 400 * 1024; // 400 كيلوبايت/ثانية (حوالي 3 ميجابت)
    final client = http.Client();
    File? file;
    try {
      final resp = await client.send(http.Request('GET', Uri.parse(url))).timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      file = File('${(await getTemporaryDirectory()).path}/earn-now-$ver.apk');
      final sink = file.openWrite();
      final sw = Stopwatch()..start();
      var got = 0;
      var checked = false;
      var slow = false;
      try {
        await for (final chunk in resp.stream.timeout(const Duration(seconds: 20))) {
          sink.add(chunk);
          got += chunk.length;
          // بعد 3 ثواني نقيس سرعة النت
          if (!checked && sw.elapsedMilliseconds >= 3000) {
            checked = true;
            if (got * 1000 / sw.elapsedMilliseconds < minSpeed) {
              slow = true;
              break;
            }
          }
        }
      } finally {
        await sink.close();
      }
      final len = resp.contentLength ?? 0;
      if (slow || (len > 0 && got < len)) {
        await file.delete();
        return null;
      }
      return file;
    } catch (_) {
      try {
        await file?.delete();
      } catch (_) {}
      return null;
    } finally {
      client.close();
    }
  }

  Future<File?> _download(String url, String ver) async {
    final progress = ValueNotifier<double?>(null);
    var cancelled = false;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('جاري التحميل...'),
        content: ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: v),
            const SizedBox(height: 10),
            Text(v == null ? '' : '${(v * 100).toStringAsFixed(0)}%'),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () {
              cancelled = true;
              Navigator.pop(c);
            },
            child: const Text('إلغاء'),
          ),
        ],
      ),
    );
    final client = http.Client();
    try {
      final resp = await client.send(http.Request('GET', Uri.parse(url)));
      if (resp.statusCode != 200) throw 'فشل التحميل (${resp.statusCode})';
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/earn-now-$ver.apk');
      final sink = file.openWrite();
      final len = resp.contentLength ?? 0;
      var got = 0;
      await for (final chunk in resp.stream) {
        if (cancelled) break;
        sink.add(chunk);
        got += chunk.length;
        if (len > 0) progress.value = got / len;
      }
      await sink.close();
      if (cancelled) {
        await file.delete();
        return null;
      }
      if (mounted) Navigator.pop(context);
      return file;
    } catch (e) {
      if (!cancelled && mounted) Navigator.pop(context);
      rethrow;
    } finally {
      client.close();
    }
  }

  // ================= الواجهة =================
  @override
  Widget build(BuildContext context) {
    const cols = 4; // 4 مواقع في الصف
    return Scaffold(
      appBar: AppBar(
        title: Text('earn now', style: const TextStyle(fontWeight: FontWeight.bold)),
        centerTitle: true,
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: updating
                ? const SizedBox(
                    width: 48,
                    child: Center(
                        child: SizedBox(
                            width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))))
                : IconButton(
                    tooltip: 'تحديث البرنامج',
                    icon: Badge(
                      isLabelVisible: newVer != null,
                      smallSize: 9,
                      child: const Icon(Icons.system_update_rounded),
                    ),
                    onPressed: () => _update(),
                  ),
          ),
        ],
      ),
      body: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        child: Column(children: [
          Container(
            margin: const EdgeInsets.fromLTRB(4, 8, 4, 0), // أعرض: بياخد عرض الشاشة تقريبًا
            padding: const EdgeInsets.fromLTRB(18, 22, 18, 30),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFF15803D), Color(0xFF22C55E)]),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(children: [
              const Icon(Icons.account_balance_wallet_rounded, color: Colors.white),
              const SizedBox(width: 10),
              const Text('الرصيد',
                  style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
              const Spacer(),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(mainAxisSize: MainAxisSize.min, textDirection: TextDirection.ltr, children: [
                    Text('\$${fmtBal(total)}',
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold)),
                    if (totalEgp != null) ...[
                      const SizedBox(width: 8),
                      Text('≈ ${totalEgp!} ج.م',
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w600)),
                    ],
                  ]),
                ),
              ),
              const SizedBox(width: 10),
              GlowButton(
                label: 'السحب',
                icon: Icons.north_east_rounded,
                onTap: _openWithdraw,
                colors: const [Color(0xFFF59E0B), Color(0xFFFBBF24)],
                dense: true,
              ),
            ]),
          ),
          if (refreshing)
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 6, 24, 0),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refreshBalances,
              child: GridView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(8),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols, // الـ 4 كروت بياخدوا عرض الشاشة كله
                crossAxisSpacing: 6,
                mainAxisSpacing: 6,
                mainAxisExtent: 165, // طول ثابت للكارت (العرض زي ما هو)
              ),
              itemCount: sites.length + 1,
              itemBuilder: (_, i) => i == sites.length ? _addCard() : _siteCard(sites[i]),
            ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _card({required Widget child}) => Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 8, offset: Offset(0, 3))],
        ),
        child: child,
      );

  Widget _addCard() => InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _editSite(),
        child: _card(
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.add_circle_rounded, size: 46, color: Color(0xFF16A34A)),
              const SizedBox(height: 6),
              const Text('إضافة موقع'),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0xFFF59E0B), Color(0xFFFBBF24)]),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.workspace_premium_rounded, size: 12, color: Colors.white),
                  const SizedBox(width: 3),
                  Text(Sub.active ? 'باقي ${Sub.daysLeft} يوم' : 'اشتراك شهري',
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                ]),
              ),
            ]),
          ),
        ),
      );

  Widget _siteCard(Site s) => _card(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Column(children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _open(s),
                onLongPress: () => _editSite(s),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.network(
                      s.iconUrl,
                      width: 52,
                      height: 52,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                        width: 52,
                        height: 52,
                        color: const Color(0xFFDCFCE7),
                        alignment: Alignment.center,
                        child: Text(s.name.isEmpty ? '?' : s.name[0].toUpperCase(),
                            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Flexible(
                      child: Text(s.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    ),
                    if (s.auto)
                      const Padding(
                        padding: EdgeInsetsDirectional.only(start: 3),
                        child: Icon(Icons.autorenew, size: 14, color: Color(0xFF16A34A)),
                      ),
                  ]),
                  if (s.logged == false)
                    Container(
                      margin: const EdgeInsets.only(top: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF3C7),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFF59E0B)),
                      ),
                      child: const Text('خش اعمل حساب وسجّل دخول',
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Color(0xFFB45309))),
                    ),
                ]),
              ),
            ),
            TextField(
              controller: ctrls[s],
              readOnly: true, // الرصيد بيتقري تلقائيًا بس، مفيش تعديل يدوي
              showCursor: false,
              enableInteractiveSelection: false,
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                isDense: true,
                prefixText: '\$ ',
                hintText: '0',
                filled: true,
                fillColor: const Color(0xFFF0FDF4),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
              ),
            ),
          ]),
        ),
      );
}

// ================= صفحة السحب =================
/// الحد الأدنى للسحب بالدولار (null لو سعر الروبل مش متاح)
double? minUsd(Site s) => s.minW == null ? null : toUsd(s, s.minW!);

/// زرار السحب يشتغل بس لو الرصيد وصل للحد الأدنى
bool canWithdraw(Site s) {
  if (s.minW == null) return true;
  final m = minUsd(s);
  return m != null && s.amount + 1e-9 >= m;
}

String minText(Site s) {
  if (s.currency != 'RUB') return '\$${fmt(s.minW!)}';
  final m = minUsd(s);
  return '${fmt(s.minW!)} ₽' + (m == null ? '' : ' ≈ \$${m.toStringAsFixed(2)}');
}
class WithdrawPage extends StatefulWidget {
  final List<Site> sites;
  final Future<void> Function(Site, [String?]) open;
  const WithdrawPage({super.key, required this.sites, required this.open});
  @override
  State<WithdrawPage> createState() => _WithdrawPageState();
}

class _WithdrawPageState extends State<WithdrawPage> {
  Future<void> _go(Site s) async {
    final has = s.withdraw != null;
    if (!has) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        duration: Duration(seconds: 6),
        content: Text('صفحة السحب مش متحددة لسه: افتح صفحة السحب في الموقع، '
            'وبعدين من قايمة ⋮ اختار "حفظ الصفحة دي كصفحة السحب"'),
      ));
    }
    await widget.open(s, s.withdraw ?? s.url);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final cols = (MediaQuery.of(context).size.width / 125).floor().clamp(2, 6);
    return Scaffold(
      appBar: AppBar(
        title: const Text('السحب', style: TextStyle(fontWeight: FontWeight.bold)),
        centerTitle: true,
      ),
      body: widget.sites.isEmpty
          ? const Center(child: Text('مفيش مواقع متضافة'))
          : GridView.builder(
              padding: const EdgeInsets.all(12),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: 0.62,
              ),
              itemCount: widget.sites.length,
              itemBuilder: (_, i) {
                final s = widget.sites[i];
                return Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 8, offset: Offset(0, 3))],
                  ),
                  child: Column(children: [
                    Expanded(
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.network(
                            s.iconUrl,
                            width: 52,
                            height: 52,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => Container(
                              width: 52,
                              height: 52,
                              color: const Color(0xFFDCFCE7),
                              alignment: Alignment.center,
                              child: Text(s.name.isEmpty ? '?' : s.name[0].toUpperCase(),
                                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                        const SizedBox(height: 2),
                        Text('\$${fmtBal(s.amount)}',
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(color: Color(0xFF15803D), fontWeight: FontWeight.bold)),
                      ]),
                    ),
                    SizedBox(
                      width: double.infinity,
                      child: GlowButton(
                        label: 'السحب',
                        icon: Icons.north_east_rounded,
                        onTap: () => _go(s),
                        dense: true,
                        enabled: canWithdraw(s),
                      ),
                    ),
                    if (s.minW != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('الحد الأدنى: ${minText(s)}',
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: canWithdraw(s) ? const Color(0xFF15803D) : Colors.grey)),
                        ),
                      ),
                  ]),
                );
              },
            ),
    );
  }
}
