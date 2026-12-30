import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core.dart';
import 'extras.dart' show gold;
import 'scan.dart';
import 'pages.dart' show adminExpenseForPayment;
import 'pages2.dart' show secTitle, sumCard;

// ===================== shared helpers =====================

/// Reads the lines stored on an invoice / order / return.
List<Map<String, Object?>> decodeLines(dynamic json) {
  try {
    final raw = jsonDecode('${json ?? '[]'}');
    if (raw is List) return raw.whereType<Map>().map((e) => e.cast<String, Object?>()).toList();
  } catch (_) {}
  return const [];
}

double linesTotal(List<Map<String, Object?>> lines) => lines.fold<double>(
    0,
    (a, l) => a +
        (l['total_price'] != null
            ? num0(l['total_price'])
            : num0(l['qty']) * num0(l['unit_price'])));

String _note(dynamic n) => '${n ?? ''}'.trim().isEmpty ? '' : ' - ${'${n ?? ''}'.trim()}';

/// Moves stock for invoice/return lines and records the movement in raw_material_transactions.
/// direction +1 = goods came in, -1 = goods went back to the supplier.
Future<void> applyStock(List<Map<String, Object?>> lines, num direction,
    {String invoiceId = '',
    String supplierId = '',
    String supplierName = '',
    String note = '',
    String date = ''}) async {
  for (final l in lines) {
    final invId = '${l['inventory_id'] ?? ''}';
    final q = num0(l['qty']) * direction;
    if (invId.isEmpty || q == 0) continue;
    await Db.updateStock(invId, q);
    await Db.insert('raw_material_transactions', {
      'id': newId('rmt_'),
      'material': '${l['iname'] ?? ''}',
      'quantity': q,
      'date': date.isEmpty ? ts(DateTime.now()) : date,
      'notes': note,
      'shift_id': '',
      'month': '',
      'year': '',
      'supplier_id': supplierId,
      'invoice_id': invoiceId,
      'supplier_name': supplierName,
      'unit_price': num0(l['unit_price']),
      'transaction_type': direction > 0 ? 'purchase' : 'purchase_return',
    });
  }
}

// ===================== line editor =====================

class _LineEd {
  String invId;
  String name;
  String unit;
  final qty = TextEditingController();
  final price = TextEditingController();
  final free = TextEditingController();
  _LineEd({this.invId = '', this.name = '', this.unit = '', String q = '', String p = ''}) {
    qty.text = q;
    price.text = p;
  }
  double get q => double.tryParse(qty.text.trim()) ?? 0;
  double get pr => double.tryParse(price.text.trim()) ?? 0;
  String get label => invId.isEmpty ? free.text.trim() : name;
  Map<String, Object?> toMap() => {
        'inventory_id': invId,
        'iname': label,
        'qty': q,
        'unit': unit,
        'unit_price': pr,
        'total_price': q * pr,
      };
  void dispose() {
    qty.dispose();
    price.dispose();
    free.dispose();
  }
}

/// Opens the line editor. Returns null when cancelled, otherwise the lines.
Future<List<Map<String, Object?>>?> editLines(BuildContext ctx,
    {required String title,
    List<Map<String, Object?>> initial = const [],
    String hint = ''}) async {
  final inv = await Db.q(
      "SELECT id, name, COALESCE(unit,'') unit, COALESCE(avg_cost,0) avg_cost FROM inventory ORDER BY name");
  if (!ctx.mounted) return null;
  return showDialog<List<Map<String, Object?>>>(
      context: ctx,
      builder: (_) => _LinesDialog(title: title, hint: hint, inventory: inv, initial: initial));
}

class _LinesDialog extends StatefulWidget {
  final String title, hint;
  final List<Map<String, Object?>> inventory;
  final List<Map<String, Object?>> initial;
  const _LinesDialog(
      {required this.title, required this.hint, required this.inventory, required this.initial});
  @override
  State<_LinesDialog> createState() => _LinesDialogState();
}

class _LinesDialogState extends State<_LinesDialog> {
  final List<_LineEd> lines = [];

  @override
  void initState() {
    super.initState();
    for (final l in widget.initial) {
      var id = '${l['inventory_id'] ?? ''}';
      final name = '${l['iname'] ?? l['item_name'] ?? ''}';
      if (id.isNotEmpty && !widget.inventory.any((x) => '${x['id']}' == id)) id = '';
      final e = _LineEd(
        invId: id,
        name: name,
        unit: '${l['unit'] ?? ''}',
        q: num0(l['qty']).toStringAsFixed(num0(l['qty']) % 1 == 0 ? 0 : 2),
        p: num0(l['unit_price']).toStringAsFixed(num0(l['unit_price']) % 1 == 0 ? 0 : 2),
      );
      if (id.isEmpty) e.free.text = name;
      lines.add(e);
    }
    if (lines.isEmpty) _add();
  }

  @override
  void dispose() {
    for (final l in lines) {
      l.dispose();
    }
    super.dispose();
  }

  void _add() => setState(() => lines.add(_LineEd()));

  List<Map<String, Object?>> _result() =>
      lines.where((l) => l.label.isNotEmpty && l.q > 0).map((l) => l.toMap()).toList();

  @override
  Widget build(BuildContext c) {
    final total = linesTotal(_result());
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (widget.hint.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(widget.hint, style: const TextStyle(fontSize: 12, color: Colors.white54))),
            for (int i = 0; i < lines.length; i++) _lineCard(i),
            const SizedBox(height: 6),
            OutlinedButton.icon(
                onPressed: _add, icon: const Icon(Icons.add, size: 18), label: const Text('إضافة صنف')),
            const SizedBox(height: 10),
            Row(children: [
              const Text('الإجمالي: ', style: TextStyle(color: Colors.white54)),
              Text(money(total), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ]),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(c, _result()), child: const Text('تم')),
      ],
    );
  }

  Widget _lineCard(int i) {
    final l = lines[i];
    final opts = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: '', child: Text('صنف حر (اكتب الاسم)')),
      for (final it in widget.inventory)
        DropdownMenuItem(value: '${it['id']}', child: Text('${it['name']}', overflow: TextOverflow.ellipsis)),
    ];
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(children: [
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                value: l.invId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'الصنف', isDense: true),
                items: opts,
                onChanged: (v) {
                  setState(() {
                    l.invId = v ?? '';
                    final it = widget.inventory.where((x) => '${x['id']}' == l.invId);
                    l.name = it.isEmpty ? '' : '${it.first['name']}';
                    l.unit = it.isEmpty ? '' : '${it.first['unit'] ?? ''}';
                    if (it.isNotEmpty && l.price.text.trim().isEmpty) {
                      final c = num0(it.first['avg_cost']);
                      if (c > 0) l.price.text = c.toStringAsFixed(c % 1 == 0 ? 0 : 2);
                    }
                  });
                },
              ),
            ),
            IconButton(
                icon: const Icon(Icons.delete_outline, size: 20),
                onPressed: () {
                  setState(() {
                    l.dispose();
                    lines.removeAt(i);
                  });
                }),
          ]),
          if (l.invId.isEmpty)
            TextField(
                controller: l.free,
                decoration: const InputDecoration(labelText: 'اسم الصنف', isDense: true),
                onChanged: (_) => setState(() {})),
          Row(children: [
            Expanded(
              child: TextField(
                controller: l.qty,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'الكمية', isDense: true),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: l.price,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'سعر الوحدة', isDense: true),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
                width: 76,
                child: Text(money(l.q * l.pr),
                    textAlign: TextAlign.end,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13))),
          ]),
        ]),
      ),
    );
  }
}

// ===================== new / edit supplier invoice =====================

Future<void> newPurchaseInvoice(BuildContext ctx, {String? supplierId}) async {
  final sups = await Db.q('SELECT id, name FROM suppliers ORDER BY name');
  if (sups.isEmpty) {
    if (ctx.mounted) toast(ctx, 'أضف مورد الأول من صفحة الموردين', ok: false);
    return;
  }
  String? supId = supplierId != null && sups.any((s) => '${s['id']}' == supplierId)
      ? supplierId
      : '${sups.first['id']}';
  String imagePath = '';
  List<Map<String, Object?>> lines = [];
  final tot = TextEditingController(), paid = TextEditingController(text: '0'), notes = TextEditingController();
  if (!ctx.mounted) return;
  final ok = await showDialog<bool>(animationStyle: AnimationStyle.noAnimation, 
    context: ctx,
    builder: (d) => StatefulBuilder(
      builder: (d, setD) => AlertDialog(
        title: const Text('فاتورة مشتريات جديدة'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
              value: supId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'المورد'),
              items: [
                for (final s in sups)
                  DropdownMenuItem(value: '${s['id']}', child: Text('${s['name']}', overflow: TextOverflow.ellipsis))
              ],
              onChanged: (v) => setD(() => supId = v),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                final r = await editLines(d,
                    title: 'أصناف الفاتورة',
                    initial: lines,
                    hint: 'اختار الصنف من المخزون عشان الكمية تدخل المخزن تلقائي، أو اكتب صنف حر.');
                if (r != null) setD(() => lines = r);
              },
              icon: const Icon(Icons.list_alt, size: 18),
              label: Text(lines.isEmpty ? 'أصناف الفاتورة' : 'أصناف الفاتورة (${lines.length})'),
            ),
            if (lines.isEmpty)
              TextField(
                  controller: tot,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'إجمالي الفاتورة'))
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  const Text('إجمالي الأصناف: ', style: TextStyle(color: Colors.white54)),
                  Text(money(linesTotal(lines)), style: const TextStyle(fontWeight: FontWeight.bold)),
                ]),
              ),
            TextField(
                controller: paid,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'المدفوع الآن')),
            TextField(controller: notes, decoration: const InputDecoration(labelText: 'ملاحظات')),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () async {
                final p = await scanDocument(ctx, prefix: 'inv_new');
                if (p != null) setD(() => imagePath = p);
              },
              icon: Icon(imagePath.isEmpty ? Icons.photo_camera : Icons.check_circle, color: gold, size: 18),
              label: Text(imagePath.isEmpty ? 'تصوير / إرفاق صورة الفاتورة' : 'الصورة اتضافت'),
            ),
            if (imagePath.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.file(File(imagePath), height: 110, fit: BoxFit.cover))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('حفظ')),
        ],
      ),
    ),
  );
  if (ok != true || !ctx.mounted) return;
  final t = lines.isNotEmpty ? linesTotal(lines) : (double.tryParse(tot.text.trim()) ?? 0);
  if (t <= 0) {
    toast(ctx, 'اكتب إجمالي الفاتورة أو أصنافها', ok: false);
    return;
  }
  final pd = double.tryParse(paid.text.trim()) ?? 0;
  final now = DateTime.now();
  final iid = newId('inv_');
  final supName = '${sups.firstWhere((s) => '${s['id']}' == supId)['name']}';
  await Db.insert('supplier_invoices', {
    'id': iid,
    'supplier_id': supId,
    'invoice_date': ymd(now),
    'total_amount': t,
    'paid_amount': pd,
    'items_json': jsonEncode(lines),
    'image_path': imagePath,
    'notes': notes.text.trim(),
    'created_at': ts(now),
  });
  await applyStock(lines, 1,
      invoiceId: iid, supplierId: '$supId', supplierName: supName, note: 'فاتورة مشتريات', date: ts(now));
  if (pd > 0) {
    await Db.insert('supplier_payments', {
      'id': newId('pay_'),
      'invoice_id': iid,
      'supplier_id': supId,
      'amount': pd,
      'paid_by': Session.name,
      'paid_at': ts(now),
      'notes': ''
    });
    await adminExpenseForPayment(supName, pd, ymd(now), 'p_$iid');
  }
  if (ctx.mounted) toast(ctx, 'تم حفظ فاتورة $supName');
}

/// Edit totals, paid amount, notes and lines. Stock follows the difference between old and new lines.
Future<void> editPurchaseInvoice(BuildContext ctx, Map<String, Object?> i) async {
  final oldLines = decodeLines(i['items_json']);
  List<Map<String, Object?>> lines = List<Map<String, Object?>>.from(oldLines);
  final paid = TextEditingController(text: '${num0(i['paid_amount']).round()}');
  final notes = TextEditingController(text: '${i['notes'] ?? ''}');
  final tot = TextEditingController(text: '${num0(i['total_amount']).round()}');
  if (!ctx.mounted) return;
  final ok = await showDialog<bool>(animationStyle: AnimationStyle.noAnimation, 
    context: ctx,
    builder: (d) => StatefulBuilder(
      builder: (d, setD) => AlertDialog(
        title: const Text('تعديل الفاتورة'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            OutlinedButton.icon(
              onPressed: () async {
                final r = await editLines(d, title: 'أصناف الفاتورة', initial: lines);
                if (r != null) setD(() => lines = r);
              },
              icon: const Icon(Icons.list_alt, size: 18),
              label: Text(lines.isEmpty ? 'أصناف الفاتورة' : 'أصناف الفاتورة (${lines.length})'),
            ),
            if (lines.isEmpty)
              TextField(
                  controller: tot,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'إجمالي الفاتورة')),
            TextField(
                controller: paid,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'المدفوع')),
            TextField(controller: notes, decoration: const InputDecoration(labelText: 'ملاحظات')),
            if (lines.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('إجمالي الأصناف: ${money(linesTotal(lines))}',
                      style: const TextStyle(fontWeight: FontWeight.bold))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('حفظ')),
        ],
      ),
    ),
  );
  if (ok != true || !ctx.mounted) return;
  final newTotal =
      lines.isNotEmpty ? linesTotal(lines) : (double.tryParse(tot.text.trim()) ?? num0(i['total_amount']));
  final sup = await Db.one('SELECT name FROM suppliers WHERE id=?', [i['supplier_id']]);
  final supName = '${sup?['name'] ?? ''}';
  if (oldLines.isNotEmpty) {
    await applyStock(oldLines, -1,
        invoiceId: '${i['id']}',
        supplierId: '${i['supplier_id']}',
        supplierName: supName,
        note: 'تعديل فاتورة (عكس القديم)');
  }
  if (lines.isNotEmpty) {
    await applyStock(lines, 1,
        invoiceId: '${i['id']}', supplierId: '${i['supplier_id']}', supplierName: supName, note: 'تعديل فاتورة');
  }
  await Db.update(
      'supplier_invoices',
      {
        'total_amount': newTotal,
        'paid_amount': double.tryParse(paid.text.trim()) ?? num0(i['paid_amount']),
        'notes': notes.text.trim(),
        'items_json': jsonEncode(lines),
      },
      'id=?',
      [i['id']],
      rowId: '${i['id']}');
  if (ctx.mounted) toast(ctx, 'تم تعديل الفاتورة');
}

// ===================== purchase orders =====================

class PurchaseOrdersPage extends StatefulWidget {
  const PurchaseOrdersPage({super.key});
  @override
  State<PurchaseOrdersPage> createState() => _PurchaseOrdersPageState();
}

class _PurchaseOrdersPageState extends State<PurchaseOrdersPage> {
  Future<List<Map<String, Object?>>> _load() => Db.q(
      'SELECT p.*, (SELECT name FROM suppliers s WHERE s.id=p.supplier_id) sname FROM purchase_orders p ORDER BY order_date DESC, created_at DESC LIMIT 100');

  @override
  Widget build(BuildContext c) => Scaffold(
        appBar: AppBar(title: const Text('أوامر الشراء')),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => newPurchaseOrder(c),
          icon: const Icon(Icons.add),
          label: const Text('أمر شراء'),
        ),
        body: DbBuilder((ctx) => FutureBuilder<List<Map<String, Object?>>>(
              future: _load(),
              builder: (ctx, snap) {
                if (!snap.hasData) return const Center(child: StaticSpinner(size: 26));
                final list = snap.data!;
                if (list.isEmpty) {
                  return const Center(child: Text('مفيش أوامر شراء. اضغط + لعمل أمر جديد.'));
                }
                return ListView(
                    padding: const EdgeInsets.only(bottom: 96), children: [for (final o in list) _tile(ctx, o)]);
              },
            )),
      );

  Widget _tile(BuildContext ctx, Map<String, Object?> o) {
    final lines = decodeLines(o['items_json']);
    final converted = '${o['status']}' == 'converted';
    return Card(
      child: ListTile(
        leading: Icon(converted ? Icons.check_circle : Icons.assignment_outlined,
            color: converted ? const Color(0xFF4CAF50) : gold),
        title: Text('${o['sname'] ?? ''}'),
        subtitle: Text('${o['order_date']}  •  ${lines.length} صنف  •  ${money(linesTotal(lines))}'),
        trailing: Text(converted ? 'اتحولت لفاتورة' : 'مسودة',
            style: TextStyle(
                fontSize: 11,
                color: converted ? const Color(0xFF4CAF50) : Colors.orange,
                fontWeight: FontWeight.bold)),
        onTap: () => _detail(ctx, o),
      ),
    );
  }

  void _detail(BuildContext ctx, Map<String, Object?> o) {
    final lines = decodeLines(o['items_json']);
    final converted = '${o['status']}' == 'converted';
    showModalBottomSheet(sheetAnimationStyle: AnimationStyle.noAnimation, 
      context: ctx,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF241912),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (d) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.assignment_outlined, color: gold),
                const SizedBox(width: 8),
                Expanded(
                    child: Text('أمر شراء ${o['sname'] ?? ''}',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: gold))),
                Text('${o['order_date']}', style: const TextStyle(color: Colors.white60, fontSize: 12)),
              ]),
              const SizedBox(height: 10),
              for (final l in lines)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${l['iname'] ?? ''}'),
                  subtitle: Text('${num0(l['qty'])} × ${money(num0(l['unit_price']))}'),
                  trailing: Text(money(num0(l['total_price']))),
                ),
              Row(children: [
                const Text('الإجمالي المتوقع: ', style: TextStyle(color: Colors.white54)),
                Text(money(linesTotal(lines)), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ]),
              if ('${o['notes'] ?? ''}'.isNotEmpty)
                Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('ملاحظات: ${o['notes']}', style: const TextStyle(color: Colors.white70, fontSize: 13))),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (!converted)
                  FilledButton.icon(
                    onPressed: () async {
                      Navigator.pop(d);
                      await convertOrder(ctx, o);
                    },
                    icon: const Icon(Icons.receipt_long, size: 18),
                    label: const Text('استلمت البضاعة (تحويل لفاتورة)'),
                  ),
                if (!converted)
                  OutlinedButton.icon(
                    onPressed: () async {
                      if (!await confirmDlg(ctx, 'حذف أمر الشراء؟')) return;
                      Navigator.pop(d);
                      await Db.delete('purchase_orders', 'id=?', [o['id']]);
                      if (ctx.mounted) toast(ctx, 'تم حذف أمر الشراء');
                    },
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('حذف'),
                  ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

Future<void> newPurchaseOrder(BuildContext ctx, {List<Map<String, Object?>> prefill = const []}) async {
  final sups = await Db.q('SELECT id, name FROM suppliers ORDER BY name');
  if (sups.isEmpty) {
    if (ctx.mounted) toast(ctx, 'أضف مورد الأول من صفحة الموردين', ok: false);
    return;
  }
  String? supId = '${sups.first['id']}';
  List<Map<String, Object?>> lines = List<Map<String, Object?>>.from(prefill);
  final notes = TextEditingController();
  if (!ctx.mounted) return;
  final ok = await showDialog<bool>(animationStyle: AnimationStyle.noAnimation, 
    context: ctx,
    builder: (d) => StatefulBuilder(
      builder: (d, setD) => AlertDialog(
        title: const Text('أمر شراء جديد'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
              value: supId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'المورد'),
              items: [
                for (final s in sups)
                  DropdownMenuItem(value: '${s['id']}', child: Text('${s['name']}', overflow: TextOverflow.ellipsis))
              ],
              onChanged: (v) => setD(() => supId = v),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                final r = await editLines(d,
                    title: 'أصناف أمر الشراء',
                    initial: lines,
                    hint: 'الكمية والسعر المتوقع. مش بيتحرك مخزون لحد ما تستلم البضاعة.');
                if (r != null) setD(() => lines = r);
              },
              icon: const Icon(Icons.list_alt, size: 18),
              label: Text(lines.isEmpty ? 'أصناف الأمر' : 'أصناف الأمر (${lines.length})'),
            ),
            if (lines.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('الإجمالي المتوقع: ${money(linesTotal(lines))}',
                      style: const TextStyle(fontWeight: FontWeight.bold))),
            TextField(controller: notes, decoration: const InputDecoration(labelText: 'ملاحظات')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('حفظ')),
        ],
      ),
    ),
  );
  if (ok != true || !ctx.mounted) return;
  if (lines.isEmpty) {
    toast(ctx, 'ضيف أصناف للأمر', ok: false);
    return;
  }
  final now = DateTime.now();
  await Db.insert('purchase_orders', {
    'id': newId('po_'),
    'supplier_id': supId,
    'order_date': ymd(now),
    'status': 'draft',
    'notes': notes.text.trim(),
    'business_date': bizDate(now),
    'created_by': Session.name,
    'converted_invoice_id': '',
    'converted_at': '',
    'created_at': ts(now),
    'items_json': jsonEncode(lines),
  });
  if (ctx.mounted) toast(ctx, 'تم إنشاء أمر شراء بـ ${money(linesTotal(lines))}');
}

/// Turns a purchase order into a supplier invoice: stock comes in, the order is marked converted.
Future<void> convertOrder(BuildContext ctx, Map<String, Object?> o) async {
  final lines = decodeLines(o['items_json']);
  if (lines.isEmpty) {
    if (ctx.mounted) toast(ctx, 'الأمر مفيش فيه أصناف', ok: false);
    return;
  }
  final total = linesTotal(lines);
  final paid = double.tryParse(
      await askText(ctx, 'المدفوع الآن (الإجمالي ${money(total)})', num: true, init: '0') ?? '');
  if (paid == null || !ctx.mounted) return;
  final r = await applyOrderToInvoice(o, paid);
  if (ctx.mounted) toast(ctx, 'تم استلام البضاعة وعمل فاتورة بـ ${money(r)}');
}

/// The data part of converting an order: invoice + stock + payment + order status.
/// Returns the invoice total. Pulled out so it can be tested without the dialogs.
Future<double> applyOrderToInvoice(Map<String, Object?> o, double paid) async {
  final lines = decodeLines(o['items_json']);
  final total = linesTotal(lines);
  final sup = await Db.one('SELECT name FROM suppliers WHERE id=?', [o['supplier_id']]);
  final supName = '${sup?['name'] ?? ''}';
  final now = DateTime.now();
  final iid = newId('inv_');
  final pd = paid.clamp(0, total).toDouble();
  await Db.insert('supplier_invoices', {
    'id': iid,
    'supplier_id': o['supplier_id'],
    'invoice_date': ymd(now),
    'total_amount': total,
    'paid_amount': pd,
    'items_json': jsonEncode(lines),
    'image_path': '',
    'notes': 'فاتورة مستلمة من أمر شراء',
    'created_at': ts(now),
  });
  await applyStock(lines, 1,
      invoiceId: iid, supplierId: '${o['supplier_id']}', supplierName: supName, note: 'استلام أمر شراء', date: ts(now));
  if (pd > 0) {
    await Db.insert('supplier_payments', {
      'id': newId('pay_'),
      'invoice_id': iid,
      'supplier_id': o['supplier_id'],
      'amount': pd,
      'paid_by': Session.name,
      'paid_at': ts(now),
      'notes': 'دفعة عند تحويل أمر الشراء'
    });
    await adminExpenseForPayment(supName, pd, ymd(now), 'p_$iid');
  }
  await Db.update(
      'purchase_orders', {'status': 'converted', 'converted_invoice_id': iid, 'converted_at': ts(now)},
      'id=?', [o['id']],
      rowId: '${o['id']}');
  return total;
}

// ===================== purchase returns =====================

Future<void> newPurchaseReturn(BuildContext ctx) async {
  final sups = await Db.q('SELECT id, name FROM suppliers ORDER BY name');
  if (sups.isEmpty) {
    if (ctx.mounted) toast(ctx, 'أضف مورد الأول من صفحة الموردين', ok: false);
    return;
  }
  final invs = await Db.q(
      'SELECT * FROM supplier_invoices ORDER BY invoice_date DESC, created_at DESC LIMIT 300');
  final rets = await Db.q(
      "SELECT invoice_id, items_json FROM purchase_returns WHERE COALESCE(invoice_id,'') <> ''");
  final returned = <String, double>{};
  for (final r in rets) {
    for (final l in decodeLines(r['items_json'])) {
      final k = '${r['invoice_id']}|${l['inventory_id'] ?? ''}';
      returned[k] = (returned[k] ?? 0) + num0(l['qty']);
    }
  }
  if (!ctx.mounted) return;
  String? supId = '${sups.first['id']}';
  Map<String, Object?>? inv;
  List<Map<String, Object?>> manual = [];
  final qtyCtl = <String, TextEditingController>{};
  final notes = TextEditingController();
  final ok = await showDialog<bool>(animationStyle: AnimationStyle.noAnimation, 
    context: ctx,
    builder: (d) => StatefulBuilder(
      builder: (d, setD) {
        final supInvs = invs.where((i) => '${i['supplier_id']}' == supId).toList();
        final lines = inv == null ? manual : decodeLines(inv!['items_json']);
        double total = 0;
        for (final l in lines) {
          final k = '${l['inventory_id'] ?? ''}';
          final q = inv == null ? num0(l['qty']) : (double.tryParse(qtyCtl[k]?.text.trim() ?? '') ?? 0);
          total += q * num0(l['unit_price']);
        }
        return AlertDialog(
          title: const Text('مرتجع مشتريات'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              DropdownButtonFormField<String>(
                value: supId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'المورد'),
                items: [
                  for (final s in sups)
                    DropdownMenuItem(value: '${s['id']}', child: Text('${s['name']}', overflow: TextOverflow.ellipsis))
                ],
                onChanged: (v) => setD(() {
                  supId = v;
                  inv = null;
                  qtyCtl.clear();
                }),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<String>(
                value: inv == null ? '' : '${inv!['id']}',
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'فاتورة المشتريات'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('بدون فاتورة (مرتجع يدوي)')),
                  for (final i in supInvs)
                    DropdownMenuItem(
                        value: '${i['id']}',
                        child: Text('${i['invoice_date']} • ${money(num0(i['total_amount']))}',
                            overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => setD(() {
                  inv = (v == null || v.isEmpty) ? null : supInvs.firstWhere((i) => '${i['id']}' == v);
                  qtyCtl.clear();
                }),
              ),
              const SizedBox(height: 8),
              if (inv == null)
                OutlinedButton.icon(
                  onPressed: () async {
                    final r = await editLines(d,
                        title: 'أصناف المرتجع', initial: manual, hint: 'الكمية اللي رجعت للمورد. المخزون هينقص.');
                    if (r != null) setD(() => manual = r);
                  },
                  icon: const Icon(Icons.list_alt, size: 18),
                  label: Text(manual.isEmpty ? 'أصناف المرتجع' : 'أصناف المرتجع (${manual.length})'),
                ),
              if (inv != null && lines.isNotEmpty) ...[
                const Text('الكمية الراجعة من كل صنف:',
                    style: TextStyle(fontSize: 12, color: Colors.white54)),
                for (final l in lines) _returnLine(inv!, l, qtyCtl, returned, setD),
              ],
              if (inv != null && lines.isEmpty)
                const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text('الفاتورة دي مش مسجل عليها أصناف، استخدم مرتجع يدوي.',
                        style: TextStyle(fontSize: 12, color: Colors.orange))),
              TextField(controller: notes, decoration: const InputDecoration(labelText: 'سبب الإرجاع / ملاحظات')),
              const SizedBox(height: 8),
              Text('قيمة المرتجع: ${money(total)}', style: const TextStyle(fontWeight: FontWeight.bold)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('تسجيل المرتجع')),
          ],
        );
      },
    ),
  );
  if (ok != true || !ctx.mounted) return;

  List<Map<String, Object?>> lines;
  if (inv == null) {
    lines = manual;
  } else {
    lines = [];
    for (final l in decodeLines(inv!['items_json'])) {
      final k = '${l['inventory_id'] ?? ''}';
      final q = double.tryParse(qtyCtl[k]?.text.trim() ?? '') ?? 0;
      if (q <= 0) continue;
      lines.add({...l, 'qty': q, 'total_price': q * num0(l['unit_price'])});
    }
  }
  if (lines.isEmpty) {
    toast(ctx, 'اختار الأصناف والكميات', ok: false);
    return;
  }
  final total = linesTotal(lines);
  final supName = '${sups.firstWhere((s) => '${s['id']}' == supId)['name']}';
  final now = DateTime.now();
  final invId = inv == null ? '' : '${inv!['id']}';
  await Db.insert('purchase_returns', {
    'id': newId('ret_'),
    'invoice_id': invId,
    'supplier_id': supId,
    'return_date': ymd(now),
    'return_type': inv == null ? 'manual' : 'invoice',
    'total_amount': total,
    'notes': notes.text.trim(),
    'created_by': Session.name,
    'created_at': ts(now),
    'items_json': jsonEncode(lines),
  });
  await applyStock(lines, -1,
      invoiceId: invId, supplierId: '$supId', supplierName: supName, note: 'مرتجع مشتريات', date: ts(now));
  if (ctx.mounted) toast(ctx, 'تم تسجيل مرتجع بـ ${money(total)}');
}

Widget _returnLine(Map<String, Object?> inv, Map<String, Object?> l,
    Map<String, TextEditingController> ctls, Map<String, double> returned, void Function(void Function()) setD) {
  final k = '${l['inventory_id'] ?? ''}';
  final already = returned['${inv['id']}|$k'] ?? 0;
  final maxQ = num0(l['qty']) - already;
  ctls.putIfAbsent(k, () => TextEditingController(text: '0'));
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${l['iname'] ?? ''}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
          Text('الفاتورة ${num0(l['qty'])} • رجع ${already.toStringAsFixed(0)} • متاح ${maxQ.toStringAsFixed(0)}',
              style: const TextStyle(fontSize: 11, color: Colors.white54)),
        ]),
      ),
      SizedBox(
        width: 76,
        child: TextField(
          controller: ctls[k],
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'الكمية', isDense: true),
          onChanged: (v) {
            final q = double.tryParse(v.trim()) ?? 0;
            if (q > maxQ) ctls[k]!.text = maxQ.toStringAsFixed(maxQ % 1 == 0 ? 0 : 2);
            setD(() {});
          },
        ),
      ),
    ]),
  );
}

// ===================== supplier statement =====================

class _StmtEntry {
  final String date, label;
  final double debit, credit;
  _StmtEntry(this.date, this.label, this.debit, this.credit);
}

Future<void> showSupplierStatement(BuildContext ctx, String supplierId) async {
  final sup = await Db.one('SELECT * FROM suppliers WHERE id=?', [supplierId]);
  final inv = await Db.q('SELECT * FROM supplier_invoices WHERE supplier_id=?', [supplierId]);
  final pays = await Db.q('SELECT * FROM supplier_payments WHERE supplier_id=?', [supplierId]);
  final rets = await Db.q('SELECT * FROM purchase_returns WHERE supplier_id=?', [supplierId]);
  final entries = <_StmtEntry>[
    for (final i in inv)
      _StmtEntry('${i['invoice_date']}', 'فاتورة مشتريات${_note(i['notes'])}', num0(i['total_amount']), 0),
    for (final p in pays)
      _StmtEntry('${p['paid_at']}'.split(' ').first, 'دفعة${_note(p['notes'])}', 0, num0(p['amount'])),
    for (final r in rets)
      _StmtEntry('${r['return_date']}', 'مرتجع مشتريات${_note(r['notes'])}', 0, num0(r['total_amount'])),
  ]..sort((a, b) => a.date.compareTo(b.date));
  final debit = entries.fold<double>(0, (a, e) => a + e.debit);
  final credit = entries.fold<double>(0, (a, e) => a + e.credit);
  final balance = debit - credit;
  final name = '${sup?['name'] ?? ''}';

  final sb = StringBuffer()
    ..writeln('كشف حساب $name')
    ..writeln('إجمالي المشتريات: ${money(debit)}')
    ..writeln('المدفوع + المرتجعات: ${money(credit)}')
    ..writeln('المتبقي: ${money(balance)}')
    ..writeln('---');
  double run0 = 0;
  for (final e in entries) {
    run0 += e.debit - e.credit;
    sb.writeln('${e.date}  ${e.label}  ${e.debit > 0 ? '+' : '-'}${money(e.debit > 0 ? e.debit : e.credit)}  الرصيد ${money(run0)}');
  }

  if (!ctx.mounted) return;
  showModalBottomSheet(sheetAnimationStyle: AnimationStyle.noAnimation, 
    context: ctx,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF241912),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (d) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            const Icon(Icons.receipt_long, color: gold),
            const SizedBox(width: 8),
            Expanded(
                child: Text('كشف حساب $name',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: gold))),
            IconButton(
              tooltip: 'نسخ الكشف',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: sb.toString()));
                if (ctx.mounted) toast(ctx, 'اتنسخ الكشف');
              },
            ),
          ]),
          Wrap(alignment: WrapAlignment.start, children: [
            sumCard('المشتريات', money(debit), Icons.receipt_long),
            sumCard('المدفوع والمرتجع', money(credit), Icons.payments, color: const Color(0xFF4CAF50)),
            sumCard('المتبقي', money(balance), Icons.account_balance_wallet,
                color: balance > 0.5 ? Colors.orange : const Color(0xFF4CAF50)),
          ]),
          const SizedBox(height: 6),
          Flexible(
            child: entries.isEmpty
                ? const Padding(padding: EdgeInsets.all(20), child: Text('مفيش حركات على المورد ده'))
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: entries.length,
                    itemBuilder: (_, i) {
                      final e = entries[i];
                      double r = 0;
                      for (var j = 0; j <= i; j++) {
                        r += entries[j].debit - entries[j].credit;
                      }
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(e.label, style: const TextStyle(fontSize: 13)),
                        subtitle: Text(e.date, style: const TextStyle(fontSize: 11, color: Colors.white54)),
                        trailing: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(e.debit > 0 ? '+${money(e.debit)}' : '-${money(e.credit)}',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: e.debit > 0 ? Colors.orange : const Color(0xFF4CAF50))),
                              Text('الرصيد ${money(r)}',
                                  style: const TextStyle(fontSize: 10, color: Colors.white54)),
                            ]),
                      );
                    },
                  ),
          ),
        ]),
      ),
    ),
  );
}

/// Ask which supplier, then open their statement.
Future<void> pickSupplierStatement(BuildContext ctx) async {
  final sups = await Db.q('SELECT id, name FROM suppliers ORDER BY name');
  if (sups.isEmpty) {
    if (ctx.mounted) toast(ctx, 'مفيش موردين مسجلين', ok: false);
    return;
  }
  if (!ctx.mounted) return;
  showModalBottomSheet(sheetAnimationStyle: AnimationStyle.noAnimation, 
    context: ctx,
    backgroundColor: const Color(0xFF241912),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (d) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        const Padding(
            padding: EdgeInsets.all(14),
            child: Text('كشف حساب مورد', style: TextStyle(fontWeight: FontWeight.bold, color: gold))),
        for (final s in sups)
          ListTile(
            leading: const Icon(Icons.receipt_long, size: 20),
            title: Text('${s['name']}'),
            onTap: () {
              Navigator.pop(d);
              showSupplierStatement(ctx, '${s['id']}');
            },
          ),
      ]),
    ),
  );
}
