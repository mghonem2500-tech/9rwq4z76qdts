import 'dart:async';
import 'package:flutter/material.dart';
import 'core.dart';
import 'extras.dart' show gold;
import 'main.dart';
import 'backup.dart';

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
  PullProgress? progress;
  bool finished = false;
  int seconds = 0;
  Timer? heartbeat;
  final stopwatch = Stopwatch();

  @override
  void dispose() {
    heartbeat?.cancel();
    Sync.pullProgress.removeListener(_readProgress);
    super.dispose();
  }

  void _readProgress() {
    final next = Sync.pullProgress.value;
    if (mounted && next?.expected != null) setState(() => progress = next);
  }

  Future<void> _go() async {
    setState(() {
      busy = true;
      msg = 'بيتصل بالسيرفر...';
      progress = null;
      finished = false;
      seconds = 0;
    });
    stopwatch
      ..reset()
      ..start();
    heartbeat = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && !finished)
        setState(() => seconds = stopwatch.elapsed.inSeconds);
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
        setState(() => msg =
            'السيرفر لسه مش جاهز. بلّغ اللي ظبطه إن ملف الـ SQL لازم يتشغل.');
        return;
      }
      setState(() => msg = 'بيعد البيانات اللي على السيرفر...');
      final counts = await Sync.remoteCounts(onTable: (t) {
        if (mounted)
          setState(() => msg = 'بيعد البيانات: ${syncTableLabel(t)}');
      });
      final total = counts.values.fold<int>(0, (a, b) => a + b);
      if (total == 0) {
        setState(() => msg =
            'مفيش بيانات على السيرفر لسه. ارفعها الأول من التليفون الأصلي (الإعدادات > مقارنة ورفع الناقص).');
        return;
      }
      if (!((counts['users'] ?? 0) > 0)) {
        setState(() => msg =
            'السيرفر فيه بيانات بس مفيش مستخدمين. ارفع من التليفون الأصلي وجرب تاني.');
        return;
      }
      if (!mounted) return;
      final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                title: Text('هيتحمل $total صف'),
                content: SizedBox(
                    width: double.maxFinite,
                    child: ListView(shrinkWrap: true, children: [
                      for (final e in counts.entries)
                        Text('${syncTableLabel(e.key)}: ${e.value}')
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('إلغاء')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: const Text('حمّل'))
                ],
              ));
      if (ok != true) {
        setState(() => msg = 'اتلغى. مفيش حاجة اتحملت.');
        return;
      }
      if (!mounted) return;
      setState(() {
        msg = '';
        progress = PullProgress('', 0, total);
      });
      stopwatch.reset();
      Sync.pullProgress.addListener(_readProgress);
      int? loaded;
      final err = await Sync.firstDownload(
          expected: total, onComplete: (n) => loaded = n);
      Sync.pullProgress.removeListener(_readProgress);
      if (!mounted) return;
      if (err != null) {
        setState(() {
          msg = err;
          progress = null;
        });
        return;
      }
      final n = int0((await Db.one('SELECT COUNT(*) n FROM users'))?['n']);
      if (n == 0) {
        if (mounted)
          setState(() {
            msg = 'التحميل خلص بس مفيش مستخدمين. جرب تاني.';
            progress = null;
          });
        return;
      }
      if (!mounted) return;
      setState(() {
        finished = true;
        progress = PullProgress('', loaded!, total);
      });
      await Future<void>.delayed(const Duration(seconds: 4));
      if (!mounted) return;
      Sync.start();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const LoginPage()));
    } catch (e) {
      if (mounted)
        setState(() {
          msg = 'حصلت مشكلة. جرب تاني بعد شوية.';
          progress = null;
        });
    } finally {
      heartbeat?.cancel();
      stopwatch.stop();
      Sync.pullProgress.removeListener(_readProgress);
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(18), children: [
          const SizedBox(height: 40),
          const Text('أول تشغيل',
              style: TextStyle(
                  fontSize: 24, fontWeight: FontWeight.bold, color: gold)),
          const SizedBox(height: 8),
          const Text(
              'التليفون ده فاضي. هنحمّل بيانات الكافيه من السيرفر. هتشوف العدد وتوافق قبل ما أي حاجة تتحمل.',
              style: TextStyle(height: 1.6)),
          const SizedBox(height: 24),
          FilledButton(
              onPressed: busy ? null : _go,
              child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('تحميل بيانات الكافيه',
                      style: TextStyle(fontSize: 18)))),
          const SizedBox(height: 12),
          OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () async {
                      final ok = await confirmDlg(context,
                          'الاستيراد بيستخدم نسخة قاعدة بيانات من جهازك بدل التحميل من السيرفر. نكمل؟');
                      if (ok != true) return;
                      setState(() => msg = 'بيستورد الملف...');
                      final err = await DbBackup.pickAndImport();
                      if (!mounted) return;
                      if (err != null) {
                        setState(() => msg = err);
                        return;
                      }
                      final n = int0((await Db.one('SELECT COUNT(*) n FROM users'))?['n']);
                      if (n == 0) {
                        setState(() => msg = 'الملف اتحمّل بس مفيش مستخدمين جواه.');
                        return;
                      }
                      Sync.start();
                      if (!mounted) return;
                      Navigator.of(context).pushReplacement(
                          MaterialPageRoute(builder: (_) => const LoginPage()));
                    },
              icon: const Icon(Icons.restore, color: gold),
              label: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('استيراد قاعدة بيانات من الجهاز', style: TextStyle(fontSize: 16)))),
          if (busy && progress == null)
            const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator()),
          if (progress case final p?)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        finished
                            ? 'اكتمل التحميل'
                            : (p.table.isEmpty
                                ? 'جاري بدء التحميل'
                                : 'جاري التحميل: ${syncTableLabel(p.table)}'),
                        style: const TextStyle(
                            color: gold, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                        value: finished
                            ? 1
                            : (p.loaded < p.expected!
                                ? p.loaded / p.expected!
                                : null),
                        color: gold),
                    const SizedBox(height: 8),
                    Text('اتحمّل ${p.loaded} من ${p.expected} صف',
                        style: const TextStyle(fontSize: 16)),
                    Text(finished
                        ? (p.loaded == p.expected
                            ? 'المتبقي: 0 صف'
                            : 'الإجمالي اتغير أثناء التحميل')
                        : (p.remaining == 0
                            ? 'بنراجع اكتمال التحميل • $seconds ث'
                            : 'المتبقي حسب العد الأول: ${p.remaining} صف • $seconds ث')),
                  ]),
            ),
          if (msg.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(busy ? '$msg • $seconds ث' : msg)),
        ])),
      );
}
