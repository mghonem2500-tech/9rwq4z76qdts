import 'package:flutter/material.dart';
import 'core.dart';
import 'extras.dart' show gold;
import 'main.dart';

/// Shown on an empty install (no users). Signs in to Supabase, shows how many rows will come down,
/// and downloads only after the user confirms. Never runs on a phone that already has data.
class FirstRunPage extends StatefulWidget {
  const FirstRunPage({super.key});
  @override
  State<FirstRunPage> createState() => _FirstRunPageState();
}

class _FirstRunPageState extends State<FirstRunPage> {
  final url = TextEditingController(text: 'https://vtzwhrijmtbjapfcezny.supabase.co');
  final key = TextEditingController(), email = TextEditingController(), pass = TextEditingController();
  bool busy = false;
  String msg = '';

  @override
  void initState() {
    super.initState();
    () async {
      final u = await Db.kv('supabase_url');
      final k = await Db.kv('supabase_key');
      if (u != null && u.isNotEmpty) url.text = u;
      if (k != null) key.text = k;
      if (mounted) setState(() {});
    }();
  }

  Future<void> _go() async {
    setState(() {
      busy = true;
      msg = 'بيسجل دخول...';
    });
    try {
      await Db.setKv('supabase_url', url.text.trim());
      await Db.setKv('supabase_key', key.text.trim());
      final m = await Sync.signIn(email.text, pass.text);
      if ((await Sync.signedInEmail()).isEmpty) {
        setState(() => msg = m);
        return;
      }
      setState(() => msg = 'بيعد البيانات اللي على السيرفر...');
      final counts = await Sync.remoteCounts();
      final total = counts.values.fold<int>(0, (a, b) => a + b);
      if (total == 0) {
        setState(() => msg = 'الحساب ده مفيهوش أي بيانات على السيرفر. ارفع البيانات من التليفون الأصلي الأول (الإعدادات > رفع كل البيانات القديمة).');
        return;
      }
      if (!(counts['users'] != null && counts['users']! > 0)) {
        setState(() => msg = 'السيرفر فيه بيانات بس مفيش مستخدمين. شغّل إضافة SQL الخاصة بالمستخدمين وارفع من التليفون الأصلي، وبعدين جرب تاني.');
        return;
      }
      if (!mounted) return;
      final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                title: Text('هيتحمل $total صف'),
                content: SizedBox(
                    width: double.maxFinite,
                    child: ListView(shrinkWrap: true, children: [for (final e in counts.entries) Text('${e.key}: ${e.value}')])),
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
      setState(() => msg = 'حصلت مشكلة: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(18), children: [
          const SizedBox(height: 20),
          const Text('أول تشغيل', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: gold)),
          const SizedBox(height: 6),
          const Text('التليفون ده فاضي. سجّل دخول بحساب الكافيه على Supabase وهنحمّل بيانات الكافيه والمستخدمين. هتشوف العدد وتوافق قبل ما أي حاجة تتحمل.', style: TextStyle(height: 1.5)),
          const SizedBox(height: 14),
          TextField(controller: url, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'Project URL', border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: key, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'Publishable key (sb_publishable_...)', border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: email, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'إيميل حساب الكافيه', border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: pass, obscureText: true, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'الباسورد', border: OutlineInputBorder())),
          const SizedBox(height: 14),
          FilledButton(onPressed: busy ? null : _go, child: const Text('دخول وفحص البيانات')),
          if (busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
          if (msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(msg)),
        ])),
      );
}
