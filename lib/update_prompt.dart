import 'package:flutter/material.dart';
import 'core.dart';
import 'extras.dart' show gold;
import 'main.dart' show navKey;
import 'updater.dart';

bool _shownThisLaunch = false;

/// Called after the startup check. If a newer release exists, shows the centered "تحديث الآن" card over whatever page is open.
Future<void> showUpdatePromptIfAvailable() async {
  final u = Updater.available.value;
  if (u == null || _shownThisLaunch) return;
  for (var i = 0; i < 20; i++) {
    final ctx = navKey.currentState?.overlay?.context;
    if (ctx != null && ctx.mounted) {
      _shownThisLaunch = true;
      await showDialog(animationStyle: AnimationStyle.noAnimation, context: ctx, barrierDismissible: false, barrierColor: const Color(0xCC000000), builder: (_) => UpdateNowCard(info: u));
      return;
    }
    await Future.delayed(const Duration(milliseconds: 500));
  }
}

class UpdateNowCard extends StatefulWidget {
  final UpdateInfo info;
  const UpdateNowCard({super.key, required this.info});
  @override
  State<UpdateNowCard> createState() => _UpdateNowCardState();
}

class _UpdateNowCardState extends State<UpdateNowCard> {
  double? prog;
  String msg = '';
  bool busy = false;

  Future<void> _go() async {
    setState(() {
      busy = true;
      prog = 0;
      msg = 'بيحمّل التحديث...';
    });
    final err = await Updater.downloadAndInstall(widget.info, (p) {
      if (mounted) setState(() => prog = p);
    });
    if (!mounted) return;
    setState(() {
      busy = false;
      prog = null;
      msg = err ?? 'اضغط "تثبيت" في الشاشة اللي ظهرت. بياناتك محفوظة.';
    });
  }

  @override
  Widget build(BuildContext c) => Directionality(
        textDirection: TextDirection.rtl,
        child: Center(
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: 320,
              padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF3E2718), Color(0xFF22130B)]),
                border: Border.all(color: gold, width: 1.4),
                boxShadow: const [BoxShadow(color: Color(0x66D4AF37), blurRadius: 28, spreadRadius: 1)],
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.system_update_alt, color: gold, size: 40),
                const SizedBox(height: 10),
                Text('فيه نسخة جديدة (${widget.info.tag.replaceFirst(RegExp(r'^[vV]'), '')})', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: gold)),
                const SizedBox(height: 6),
                const Text('بياناتك هتفضل زي ما هي، وبناخد نسخة احتياطية قبل التحديث.', textAlign: TextAlign.center, style: TextStyle(fontSize: 13, height: 1.5, color: Colors.white70)),
                const SizedBox(height: 18),
                GestureDetector(
                  onTap: busy ? null : _go,
                  child: Container(
                    key: const Key('update_now_button'),
                    width: double.infinity,
                    height: 58,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFFF3D77A), Color(0xFFD4AF37), Color(0xFFA67C1A)]),
                      boxShadow: const [BoxShadow(color: Color(0x88D4AF37), blurRadius: 18)],
                    ),
                    child: Text(busy ? 'جاري التحميل...' : (msg.isNotEmpty && prog == null && !msg.startsWith('اضغط') ? 'جرب تاني' : 'تحديث الآن'),
                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFF2A1708))),
                  ),
                ),
                if (prog != null) Padding(padding: const EdgeInsets.only(top: 12), child: StaticBar(value: prog, color: gold, background: const Color(0x33FFFFFF))),
                if (msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(msg, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, height: 1.5))),
                const SizedBox(height: 6),
                TextButton(onPressed: busy ? null : () => Navigator.of(c).pop(), child: const Text('بعدين', style: TextStyle(color: Colors.white54))),
              ]),
            ),
          ),
        ),
      );
}
