import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

// ================= إعدادات الاشتراك =================
const payNumber = '01097598838'; // رقم التحويل
const ownerWhatsapp = '201552525709';

// مدد الاشتراك وأسعارها: (عدد الشهور، السعر بالجنيه)
const subPlans = [(1, 500), (3, 1500), (6, 3000), (12, 6000)];

String planName(int m) => switch (m) { 1 => 'شهر', 2 => 'شهرين', 12 => 'سنة', _ => '$m شهور' }; // رقم واتساب صاحب البرنامج بالكود الدولي، مثلًا: '201xxxxxxxxx'

const _secret = '8bbbbd7e77d0258b5b3fbbaa704f861500f776eda35ccab4';
const _ownerHash = 'b200f457903b5f276d4ffca6597b42f5d7417f0f927a5f36990c14a949a85d78';

int _today() => DateTime.now().toUtc().millisecondsSinceEpoch ~/ 86400000;

String _sig(String dev, int exp) => hmacSha256(dev, exp).substring(0, 8).toUpperCase();

String hmacSha256(String dev, int exp) =>
    Hmac(sha256, utf8.encode(_secret)).convert(utf8.encode('$dev|$exp')).toString();

/// يعمل كود تفعيل لجهاز معيّن لعدد شهور
String makeCode(String dev, int months) {
  final exp = _today() + months * 30;
  return '${exp.toRadixString(36).toUpperCase()}-${_sig(dev.trim().toUpperCase(), exp)}';
}

class Sub {
  static late SharedPreferences _p;
  static String deviceId = '';

  static Future<void> init() async {
    _p = await SharedPreferences.getInstance();
    deviceId = _p.getString('device_id') ?? '';
    if (deviceId.isEmpty) {
      const ch = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
      final r = Random.secure();
      deviceId = List.generate(8, (_) => ch[r.nextInt(ch.length)]).join();
      await _p.setString('device_id', deviceId);
    }
    // حماية من ترجيع تاريخ الموبايل
    final t = _today(), seen = _p.getInt('max_day') ?? 0;
    if (t > seen) await _p.setInt('max_day', t);
  }

  /// آخر يوم في الاشتراك (null = مش مشترك أو الكود غلط)
  static int? _expiry(String? code) {
    if (code == null) return null;
    final parts = code.trim().toUpperCase().split('-');
    if (parts.length != 2) return null;
    final exp = int.tryParse(parts[0], radix: 36);
    if (exp == null || _sig(deviceId, exp) != parts[1]) return null;
    return exp;
  }

  static int get _now => max(_today(), (_p.getInt('max_day') ?? 0) - 1);

  static int? get expiry => _expiry(_p.getString('sub_code'));
  static bool get active => (expiry ?? 0) > _now;
  static int get daysLeft => max(0, (expiry ?? 0) - _now);

  static Future<bool> activate(String code) async {
    final e = _expiry(code);
    if (e == null || e <= _now) return false;
    await _p.setString('sub_code', code.trim().toUpperCase());
    return true;
  }
}

/// يطلب الاشتراك. بيرجع true لو المستخدم مشترك (أو فعّل دلوقتي)
Future<bool> requireSub(BuildContext context) async {
  if (Sub.active) return true;
  return await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const SubPage())) ?? false;
}

class SubPage extends StatefulWidget {
  const SubPage({super.key});
  @override
  State<SubPage> createState() => _SubPageState();
}

class _SubPageState extends State<SubPage> {
  final code = TextEditingController();
  String? err;
  int taps = 0;
  int plan = 0;

  Future<void> _activate() async {
    if (await Sub.activate(code.text)) {
      if (mounted) Navigator.pop(context, true);
    } else {
      setState(() => err = 'الكود غلط أو منتهي');
    }
  }

  void _copy(String v, String m) {
    Clipboard.setData(ClipboardData(text: v));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Widget _box({required Widget child, Color bg = Colors.white, Color? border}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
          border: border == null ? null : Border.all(color: border),
          boxShadow: const [BoxShadow(color: Color(0x10000000), blurRadius: 8, offset: Offset(0, 3))],
        ),
        child: child,
      );

  Widget _copyRow(IconData icon, String label, String value, String msg) => InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _copy(value, msg),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Icon(icon, size: 20, color: const Color(0xFFD97706)),
            const SizedBox(width: 8),
            Text(label),
            const Spacer(),
            Text(value,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, letterSpacing: 1)),
            const SizedBox(width: 8),
            const Icon(Icons.copy_rounded, size: 18, color: Colors.grey),
          ]),
        ),
      );

  Widget _step(int n, String t) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(
            radius: 11,
            backgroundColor: const Color(0xFF16A34A),
            child: Text('$n', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(t)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final expired = Sub.expiry != null && !Sub.active;
    final p = subPlans[plan];
    return Scaffold(
      appBar: AppBar(title: const Text('الاشتراك'), centerTitle: true),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        GestureDetector(
          // 5 ضغطات على التاج = لوحة صاحب البرنامج
          onTap: () {
            if (++taps >= 5) {
              taps = 0;
              ownerPanel(context);
            }
          },
          child: Center(
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(colors: [Color(0xFFF59E0B), Color(0xFFFBBF24)]),
              ),
              child: const Icon(Icons.workspace_premium_rounded, color: Colors.white, size: 40),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(expired ? 'اشتراكك خلص' : 'اشترك وضيف مواقعك',
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        const Text('إضافة المواقع متاحة للمشتركين بس', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
        const SizedBox(height: 16),
        // ===== الأسعار =====
        const Text('اختار مدة الاشتراك', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
          childAspectRatio: 2.3,
          children: [
            for (var i = 0; i < subPlans.length; i++)
              InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => setState(() => plan = i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  decoration: BoxDecoration(
                    gradient: i == plan
                        ? const LinearGradient(colors: [Color(0xFF16A34A), Color(0xFF10B981)])
                        : null,
                    color: i == plan ? null : Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: i == plan ? Colors.transparent : const Color(0xFFD1FAE5), width: 1.5),
                    boxShadow: const [BoxShadow(color: Color(0x10000000), blurRadius: 8, offset: Offset(0, 3))],
                  ),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text(planName(subPlans[i].$1),
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold, color: i == plan ? Colors.white : Colors.black87)),
                    const SizedBox(height: 2),
                    Text('${subPlans[i].$2} ج',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: i == plan ? Colors.white : const Color(0xFF15803D))),
                  ]),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        // ===== طريقة الاشتراك =====
        _box(
          bg: const Color(0xFFFFFBEB),
          border: const Color(0xFFFCD34D),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('طريقة الاشتراك', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            _step(1, 'حوّل ${p.$2} جنيه على رقم التحويل'),
            _step(2, 'خد سكرين شوت بالتحويل'),
            _step(3, 'ابعت السكرين مع كود جهازك على واتساب'),
            _step(4, 'هيوصلك كود التفعيل، حطه تحت ودوس تفعيل'),
            const Divider(height: 20),
            _copyRow(Icons.account_balance_wallet_rounded, 'رقم التحويل', payNumber, 'تم نسخ رقم التحويل'),
            _copyRow(Icons.smartphone_rounded, 'كود جهازك', Sub.deviceId, 'تم نسخ كود الجهاز'),
          ]),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: const Color(0xFFFEE2E2), borderRadius: BorderRadius.circular(12)),
          child: const Row(children: [
            Icon(Icons.warning_amber_rounded, color: Color(0xFFDC2626)),
            SizedBox(width: 8),
            Expanded(
              child: Text('مهم: لازم تبعت سكرين التحويل مع كود جهازك، من غيرهم مش هيتم التفعيل',
                  style: TextStyle(fontWeight: FontWeight.w600, color: Color(0xFF991B1B))),
            ),
          ]),
        ),
        const SizedBox(height: 12),
        GlowButton(
          label: 'ابعت السكرين على واتساب',
          icon: Icons.chat_rounded,
          colors: const [Color(0xFF25D366), Color(0xFF128C7E)],
          onTap: () => launchUrl(
            Uri.parse('https://wa.me/$ownerWhatsapp?text=${Uri.encodeComponent(
                'عايز أشترك في earn now\nالمدة: ${planName(p.$1)} (${p.$2} جنيه)\nكود جهازي: ${Sub.deviceId}\nوده سكرين التحويل:')}'),
            mode: LaunchMode.externalApplication,
          ),
        ),
        const SizedBox(height: 20),
        // ===== التفعيل =====
        TextField(
          controller: code,
          textAlign: TextAlign.center,
          textDirection: TextDirection.ltr,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            labelText: 'كود التفعيل',
            errorText: err,
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          ),
          onSubmitted: (_) => _activate(),
        ),
        const SizedBox(height: 10),
        GlowButton(label: 'تفعيل', icon: Icons.lock_open_rounded, onTap: _activate),
        const SizedBox(height: 20),
      ]),
    );
  }
}

/// لوحة صاحب البرنامج: يعمل أكواد تفعيل للمشتركين
Future<void> ownerPanel(BuildContext context) async {
  final pass = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('صاحب البرنامج'),
      content: TextField(
        controller: pass,
        obscureText: true,
        textDirection: TextDirection.ltr,
        decoration: const InputDecoration(labelText: 'كلمة السر'),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(c, sha256.convert(utf8.encode(pass.text.trim())).toString() == _ownerHash),
          child: const Text('دخول'),
        ),
      ],
    ),
  );
  if (ok != true) {
    if (ok == false && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('كلمة السر غلط')));
    }
    return;
  }
  if (!context.mounted) return;
  final dev = TextEditingController();
  var months = 1;
  String? result;
  await showDialog(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, ss) => AlertDialog(
        title: const Text('عمل كود تفعيل'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: dev,
            textDirection: TextDirection.ltr,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'كود جهاز المشترك'),
          ),
          const SizedBox(height: 8),
          Row(children: [
            const Text('المدة:'),
            const SizedBox(width: 12),
            DropdownButton<int>(
              value: months,
              items: subPlans
                  .map((p) => DropdownMenuItem(value: p.$1, child: Text(planName(p.$1))))
                  .toList(),
              onChanged: (v) => ss(() => months = v ?? 1),
            ),
          ]),
          if (result != null) ...[
            const SizedBox(height: 10),
            SelectableText(result!,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, letterSpacing: 1)),
          ],
        ]),
        actions: [
          if (result != null)
            TextButton.icon(
              icon: const Icon(Icons.copy_rounded),
              label: const Text('نسخ'),
              onPressed: () => Clipboard.setData(ClipboardData(text: result!)),
            ),
          FilledButton(
            onPressed: () {
              if (dev.text.trim().length != 8) return;
              ss(() => result = makeCode(dev.text, months));
            },
            child: const Text('عمل الكود'),
          ),
        ],
      ),
    ),
  );
}

/// زرار متدرّج بشكل عصري
class GlowButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final List<Color> colors;
  final Color fg;
  final bool dense;
  final bool enabled;
  const GlowButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.colors = const [Color(0xFF16A34A), Color(0xFF10B981)],
    this.fg = Colors.white,
    this.dense = false,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: enabled ? 1 : 0.45,
        child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
              colors: enabled ? colors : const [Color(0xFF9CA3AF), Color(0xFFD1D5DB)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(30),
          boxShadow: enabled
              ? [BoxShadow(color: colors.first.withOpacity(0.35), blurRadius: 10, offset: const Offset(0, 4))]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(30),
            onTap: enabled ? onTap : null,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: dense ? 12 : 16, vertical: dense ? 8 : 10),
              child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, color: fg, size: 18),
                const SizedBox(width: 6),
                Text(label, style: TextStyle(color: fg, fontWeight: FontWeight.bold, fontSize: 14)),
              ]),
            ),
          ),
        ),
      ),
      );
}
