import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

// ================= إعدادات الاشتراك =================
const subPrice = '500 جنيه'; // سعر الاشتراك الشهري، مثلًا: '50 جنيه' (فاضي = مايظهرش)
const ownerWhatsapp = '201552525709'; // رقم واتساب صاحب البرنامج بالكود الدولي، مثلًا: '201xxxxxxxxx'

const _secret = '8bbbbd7e77d0258b5b3fbbaa704f861500f776eda35ccab4';
const _ownerHash = 'd42f867de2f66e253b9feb856d01a5978e77637ebb8bbf5e883ee05c3db29d58';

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
  return await showDialog<bool>(context: context, builder: (_) => const SubDialog()) ?? false;
}

class SubDialog extends StatefulWidget {
  const SubDialog({super.key});
  @override
  State<SubDialog> createState() => _SubDialogState();
}

class _SubDialogState extends State<SubDialog> {
  final code = TextEditingController();
  String? err;
  int taps = 0;

  Future<void> _activate() async {
    if (await Sub.activate(code.text)) {
      if (mounted) Navigator.pop(context, true);
    } else {
      setState(() => err = 'الكود غلط أو منتهي');
    }
  }

  @override
  Widget build(BuildContext context) {
    final expired = Sub.expiry != null && !Sub.active;
    return AlertDialog(
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      title: GestureDetector(
        // 5 ضغطات على العنوان = لوحة صاحب البرنامج
        onTap: () {
          if (++taps >= 5) {
            taps = 0;
            ownerPanel(context);
          }
        },
        child: Column(children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(colors: [Color(0xFFF59E0B), Color(0xFFFBBF24)]),
            ),
            child: const Icon(Icons.workspace_premium_rounded, color: Colors.white, size: 34),
          ),
          const SizedBox(height: 10),
          Text(expired ? 'اشتراكك خلص' : 'الاشتراك الشهري',
              style: const TextStyle(fontWeight: FontWeight.bold)),
        ]),
      ),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('إضافة المواقع متاحة للمشتركين بس.\nابعت كود جهازك لصاحب البرنامج، وبعد الدفع هيبعتلك كود التفعيل.',
              textAlign: TextAlign.center),
          if (subPrice.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('السعر: $subPrice في الشهر',
                style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF15803D))),
          ],
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              Clipboard.setData(ClipboardData(text: Sub.deviceId));
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم نسخ كود الجهاز')));
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF86EFAC)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Text('كود جهازك: '),
                Text(Sub.deviceId,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 2)),
                const SizedBox(width: 8),
                const Icon(Icons.copy_rounded, size: 18),
              ]),
            ),
          ),
          if (ownerWhatsapp.isNotEmpty) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              icon: const Icon(Icons.chat_rounded, color: Color(0xFF25D366)),
              label: const Text('اشترك عن طريق واتساب'),
              onPressed: () => launchUrl(
                Uri.parse('https://wa.me/$ownerWhatsapp?text=${Uri.encodeComponent('عايز أشترك في مكاسبي، كود جهازي: ${Sub.deviceId}')}'),
                mode: LaunchMode.externalApplication,
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: code,
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(
              labelText: 'كود التفعيل',
              errorText: err,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onSubmitted: (_) => _activate(),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
        FilledButton(onPressed: _activate, child: const Text('تفعيل')),
      ],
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
              items: const [1, 2, 3, 6, 12]
                  .map((m) => DropdownMenuItem(value: m, child: Text(m == 1 ? 'شهر' : '$m شهور')))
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
  const GlowButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.colors = const [Color(0xFF16A34A), Color(0xFF10B981)],
    this.fg = Colors.white,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
          borderRadius: BorderRadius.circular(30),
          boxShadow: [BoxShadow(color: colors.first.withOpacity(0.35), blurRadius: 10, offset: const Offset(0, 4))],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(30),
            onTap: onTap,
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
      );
}
