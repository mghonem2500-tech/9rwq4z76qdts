import 'package:flutter/material.dart';

import 'agent_tools.dart';
import 'assistant.dart' show tableNo;
import 'core.dart';
import 'extras.dart' show gold;
import 'main.dart' show navKey, permLabels;
import 'tables.dart' show TableDetail;

/// «القهوجي فهم إيه» — the inspector for one turn: what he said, what was understood,
/// every tool that ran with its timing and result, and the permission that allowed it.
/// It is also where a refusal or a missing item is explained in full.
class AgentInspectorSheet extends StatelessWidget {
  final AgentTurn turn;
  const AgentInspectorSheet({super.key, required this.turn});

  static Future<void> show(BuildContext c, AgentTurn turn) => showModalBottomSheet(sheetAnimationStyle: AnimationStyle.noAnimation, 
        context: c,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => AgentInspectorSheet(turn: turn),
      );

  Widget _card(List<Widget> children) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(.04),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: gold.withOpacity(.22)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  /// Jumps from a step to the table it touched, so the inspector is not a dead end.
  static Future<void> openTable(BuildContext c, AgentStep s) async {
    final raw = '${s.args['table'] ?? ''}'.trim();
    if (raw.isEmpty) return;
    Map<String, Object?>? found;
    final all = await Db.q('SELECT * FROM tables_config');
    for (final x in all) {
      if ('${x['id']}' == raw || '${x['name']}' == raw) {
        found = x;
        break;
      }
    }
    final n = int.tryParse(raw);
    if (found == null && n != null) {
      for (final x in all) {
        if (tableNo('${x['name']}') == n) {
          found = x;
          break;
        }
      }
    }
    if (found == null || !c.mounted) return;
    final t = found;
    Navigator.pop(c);
    navKey.currentState?.push(MaterialPageRoute(
        builder: (_) => TableDetail(tableId: '${t['id']}', name: '${t['name']}', isRental: t['type'] == 'rental')));
  }

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(t, style: TextStyle(color: Colors.white.withOpacity(.45), fontSize: 11)),
      );

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(k, style: TextStyle(color: Colors.white.withOpacity(.5), fontSize: 12.5)),
          const SizedBox(width: 10),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 12.5, height: 1.5))),
        ]),
      );

  @override
  Widget build(BuildContext c) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .85),
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF34261D), Color(0xFF1B120C)]),
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: gold, width: 1.5)),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
            child: Row(children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: const BoxDecoration(shape: BoxShape.circle, color: gold),
                child: const Icon(Icons.receipt_long, color: Color(0xFF241912), size: 18),
              ),
              const SizedBox(width: 10),
              const Expanded(
                  child: Text('القهوجي فهم إيه', style: TextStyle(color: gold, fontSize: 17, fontWeight: FontWeight.bold))),
              IconButton(icon: const Icon(Icons.close, color: Colors.white70), onPressed: () => Navigator.pop(c)),
            ]),
          ),
          Flexible(
            child: ListView(padding: const EdgeInsets.fromLTRB(14, 4, 14, 20), children: [
              _card([
                _label('كلامك'),
                Text(turn.said, style: const TextStyle(fontSize: 13, height: 1.5)),
              ]),
              _card([
                _label('فهمت'),
                Text(turn.understood, style: const TextStyle(fontSize: 13, height: 1.6)),
              ]),
              _card([
                _label('الأدوات اللي اشتغلت'),
                if (turn.steps.isEmpty) const Text('مفيش أداة اشتغلت في اللفة دي.', style: TextStyle(fontSize: 12.5)),
                for (final s in turn.steps)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(s.result.ok ? Icons.check_circle : Icons.error_outline,
                            size: 15, color: s.result.ok ? const Color(0xFF6FDC8C) : const Color(0xFFE05A4F)),
                        const SizedBox(width: 6),
                        Expanded(child: Text(s.label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold))),
                        Text('${s.ms} ms', style: TextStyle(color: Colors.white.withOpacity(.4), fontSize: 10.5)),
                      ]),
                      const SizedBox(height: 2),
                      Text(s.result.say, style: const TextStyle(fontSize: 12, height: 1.45, color: Color(0xFFE8DCC2))),
                      Row(children: [
                        Expanded(
                          child: Text(
                            'الصلاحية: ${permLabels[s.permission] ?? s.permission}${s.allowed ? ' ✓' : ' ✗'}',
                            style: TextStyle(color: Colors.white.withOpacity(.45), fontSize: 10.5),
                          ),
                        ),
                        if ('${s.args['table'] ?? ''}'.trim().isNotEmpty)
                          TextButton(
                            style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: const Size(0, 26)),
                            onPressed: () => openTable(c, s),
                            child: const Text('افتح الطاولة', style: TextStyle(fontSize: 11)),
                          ),
                      ]),
                    ]),
                  ),
              ]),
            ]),
          ),
        ]),
      );
}
