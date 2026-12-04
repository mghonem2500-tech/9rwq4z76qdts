import 'package:flutter/material.dart';
import 'core.dart';
import 'extras.dart' show gold;
import 'main.dart';

/// Shown on an empty install (no users). Connects with the built-in key, shows how many rows will come down,
/// and downloads only after the user confirms. Never runs on a phone that already has data.
class FirstRunPage extends StatefulWidget {
  const FirstRunPage({super.key});
  @override
  State<FirstRunPage> createState() => _FirstRunPageState();
}

class _FirstRunPageState extends State<FirstRunPage> {
  bool busy = false;
  String msg = '';

  Future<void> _go() async {
    setState(() {
      busy = true;
      msg = 'بيتصل بالسيرفر...';
    });
    try {
      await Sync.ensureDefaults();
      if (await Sync.cfg() == null) {
        setState(() => msg = 'التطبيق مش متظبط على السيرفر.');
        return;
      }
      if (!await Sync.hasNet()) {
        setState(() => msg = 'مفيش إنترنت. اتأكد من النت وجرب تاني.');
        return;
      }
      final t = await Sync.test();
      if (!t.startsWith('OK')) {
        setState(() => msg = 'السيرفر لسه مش جاهز. بلّغ اللي ظبطه إن ملف الـ SQL لازم يتشغل.');
        return;
      }
      setState(() => msg = 'بيعد البيانات اللي على السيرفر...');
      final counts = await Sync.remoteCounts();
      final total = counts.values.fold<int>(0, (a, b) => a + b);
      if (total == 0) {
        setState(() => msg = 'مفيش بيانات على السيرفر لسه. ارفعها الأول من التليفون الأصلي (الإعدادات > رفع كل البيانات القديمة).');
        return;
      }
      if (!((counts['users'] ?? 0) > 0)) {
        setState(() => msg = 'السيرفر فيه بيانات بس مفيش مستخدمين. ارفع من التليفون الأصلي وجرب تاني.');
        return;
      }
      if (!mounted) return;
      final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                title: Text('هيتحمل $total صف'),
                content: SizedBox(width: double.maxFinite, child: ListView(shrinkWrap: true, children: [for (final e in counts.entries) Text('${e.key}: ${e.value}')])),
                actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('حمّل'))],
              ));
      if (ok != true) {
        setState(() => msg = 'اتلغى. مفيش حاجة اتحملت.');
        return;
      }
      setState(() => msg = 'بيحمّل $total صف...');
      final err = await Sync.firstDownload();
      if (err != null) {
        setState(() => msg = err);
        return;
      }
      final n = int0((await Db.one('SELECT COUNT(*) n FROM users'))?['n']);
      if (n == 0) {
        setState(() => msg = 'التحميل خلص بس مفيش مستخدمين. جرب تاني.');
        return;
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginPage()));
    } catch (e) {
      setState(() => msg = 'حصلت مشكلة. جرب تاني بعد شوية.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(18), children: [
          const SizedBox(height: 40),
          const Text('أول تشغيل', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: gold)),
          const SizedBox(height: 8),
          const Text('التليفون ده فاضي. هنحمّل بيانات الكافيه من السيرفر. هتشوف العدد وتوافق قبل ما أي حاجة تتحمل.', style: TextStyle(height: 1.6)),
          const SizedBox(height: 24),
          FilledButton(onPressed: busy ? null : _go, child: const Padding(padding: EdgeInsets.all(8), child: Text('تحميل بيانات الكافيه', style: TextStyle(fontSize: 18)))),
          if (busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
          if (msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(msg)),
        ])),
      );
}
