import 'dart:async';
import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'core.dart';
import 'extras.dart';
import 'home.dart';
import 'assistant_ai.dart';
import 'agent_tools.dart';
import 'agent_inspector.dart';
import 'agent_llm.dart';
import 'voice_note.dart';
import 'main.dart';
import 'tables.dart';

// ---------- Arabic text helpers ----------
String norm(String s) {
  var t = s.toLowerCase();
  t = t.replaceAll(RegExp(r'[\u064B-\u0652\u0640]'), '');
  t = t.replaceAll(RegExp('[أإآ]'), 'ا').replaceAll('ة', 'ه').replaceAll('ى', 'ي').replaceAll('ؤ', 'و').replaceAll('ئ', 'ي');
  const ar = '٠١٢٣٤٥٦٧٨٩';
  for (var i = 0; i < 10; i++) {
    t = t.replaceAll(ar[i], '$i');
  }
  t = t.replaceAll(RegExp(r'[،,.!؟?]'), ' ');
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}

const _nums = {
  'واحد': 1, 'واحده': 1, 'اتنين': 2, 'اثنين': 2, 'اثنان': 2, 'تنين': 2, 'تلاته': 3, 'ثلاثه': 3, 'تلات': 3, 'اربعه': 4, 'اربع': 4, 'خمسه': 5, 'خمس': 5,
  'سته': 6, 'ست': 6, 'سبعه': 7, 'سبع': 7, 'تمانيه': 8, 'ثمانيه': 8, 'تمن': 8, 'تسعه': 9, 'تسع': 9, 'عشره': 10, 'عشر': 10,
};

int? numberOf(String tok) => int.tryParse(tok) ?? _nums[tok];

/// Levenshtein distance, used for tolerant item matching (قهوه / قهوة / قهو).
int _lev(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 0; i < a.length; i++) {
    final cur = <int>[i + 1];
    for (var j = 0; j < b.length; j++) {
      final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
      var v = prev[j + 1] + 1;
      if (cur[j] + 1 < v) v = cur[j] + 1;
      if (prev[j] + cost < v) v = prev[j] + cost;
      cur.add(v);
    }
    prev = cur;
  }
  return prev.last;
}

bool _close(String a, String b) {
  if (a == b) return true;
  if (a.length < 4 || b.length < 4) return false;
  return _lev(a, b) <= 1;
}

/// Number inside a table name: "3", "ترابيزة ٣", "table 3" -> 3. 0 when it has none.
int tableNo(String name) {
  final m = RegExp(r'\d+').firstMatch(norm(name));
  return m == null ? 0 : (int.tryParse(m.group(0)!) ?? 0);
}

/// The table he named: a full table name in the sentence, else "ترابيزة ٣" / "table 3".
/// Matching on the number (not on the raw text) keeps "ترابيزة ٢" from hitting "ترابيزة ٢٠".
Map<String, Object?>? matchTable(String text, List<Map<String, Object?>> tables) {
  var best = 0;
  Map<String, Object?>? found;
  for (final tb in tables) {
    final n = norm('${tb['name']}');
    if (n.isEmpty || n.length <= best) continue;
    final re = RegExp('(^| )${RegExp.escape(n)}( |\$)');
    if (re.hasMatch(' $text ')) {
      found = tb;
      best = n.length;
    }
  }
  if (found != null) return found;
  final m = RegExp(r'(?:ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة|table)\s*(?:رقم\s*)?(\S+)').firstMatch(text);
  if (m == null) return null;
  final num_ = numberOf(m.group(1)!);
  if (num_ == null) return null;
  for (final tb in tables) {
    final nm = norm('${tb['name']}');
    if (tableNo(nm) == num_ && !nm.contains('بلاي') && !nm.contains('بلي')) return tb;
  }
  for (final tb in tables) {
    if ('${tb['id']}' == 'table$num_') return tb;
  }
  return null;
}

/// Creates a table and returns it: the number he asked for when it is free, else the
/// next free number. Never reuses a number and never falls back to "1".
Future<Map<String, Object?>> createTable({String name = '', int number = 0}) async {
  final all = await Db.q('SELECT name FROM tables_config');
  var maxN = 0;
  var prefix = '';
  for (final r in all) {
    final rawName = '${r['name']}'.trim();
    final n = tableNo(rawName);
    if (n > maxN) maxN = n;
    if (prefix.isEmpty && n > 0) {
      final m = RegExp(r'^(.*?)\s*\d+\s*$').firstMatch(norm(rawName));
      if (m != null) prefix = m.group(1)!.trim();
    }
  }
  final used = {for (final r in all) norm('${r['name']}')};
  String label(int n) => prefix.isEmpty ? '$n' : '$prefix $n';
  var next = number > 0 ? number : maxN + 1;
  if (next < 1) next = 1;
  while (used.contains(norm(label(next)))) {
    next++;
  }
  final nm = name.trim().isNotEmpty ? name.trim() : label(next);
  final id = newId('tbl_');
  await Db.insert('tables_config', {
    'id': id,
    'name': nm,
    'type': 'regular',
    'status': 'active',
    'customer_name': '',
    'sort_order': '${maxN + 1}',
    'section': '',
    'capacity': 4,
    'is_active': 1,
  });
  return await Db.one('SELECT * FROM tables_config WHERE id=?', [id]) ?? {'id': id, 'name': nm, 'type': 'regular'};
}

/// True when the captured text can be a person/table name.
/// A whole sentence must never land in a name field: "٢ شاي واسم التربيزه المعلم" is not a name.
bool _looksLikeName(String s, List<String> itemNorms) {
  final n = norm(s);
  if (n.isEmpty || n.length > 24) return false;
  if (RegExp(r'[0-9]').hasMatch(n)) return false;
  final words = n.split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty || words.length > 4) return false;
  const bad = {
    'تربيز', 'تربيزه', 'طاوله', 'طاولة', 'فيها', 'جواها', 'عليها', 'حط', 'ضيف', 'واسم', 'اسم',
    'علي', 'على', 'في', 'من', 'و', 'كمان', 'جديده', 'جديد', 'شاى', 'شاي', 'ميه', 'مياه'
  };
  for (final w in words) {
    if (bad.contains(w)) return false;
  }
  for (final it in itemNorms) {
    if (it.isNotEmpty && n.contains(it)) return false;
  }
  return true;
}

/// Finds the original spelling of a normalized phrase inside the raw sentence
/// (so a customer name keeps its ة / أ instead of being stored normalized).
String _fromRaw(String raw, String normName) {
  final toks = raw.split(RegExp(r'\s+'));
  for (var i = 0; i < toks.length; i++) {
    var acc = '';
    for (var j = i; j < toks.length; j++) {
      acc = acc.isEmpty ? toks[j] : '$acc ${toks[j]}';
      final na = norm(acc);
      if (na == normName) return acc;
      if (na.length > normName.length) break;
    }
  }
  return normName;
}

/// Builds a command from an AI answer (also used for learned sentences, without
/// calling the AI). A table is never created from here: a model that says
/// "new_table" only makes the app ask which table he means.
Future<ParsedCommand?> commandFromPayload(Map<String, dynamic> res) async {
    final cmd = ParsedCommand();
    final items = await ParseCache.items();
    final tables = await ParseCache.tables();
    final cust = '${res['customer'] ?? ''}'.trim();
    if (cust.isNotEmpty && cust != 'null') cmd.customer = cust;
    // a name he gives is the customer name on the table, never the name of a table
    final tnmAi = '${res['table_name'] ?? ''}'.trim();
    if (cmd.customer.isEmpty && tnmAi.isNotEmpty && tnmAi != 'null') cmd.customer = tnmAi;
    // "new_table" from the model is not permission to create one: his tables are a fixed set
    if (res['new_table'] == true) cmd.askWhich = true;
    final tname = norm('${res['table'] ?? ''}');
    if (tname.isNotEmpty && tname != 'null') {
      final hit = tables.where((x) => norm('${x['name']}') == tname).toList();
      if (hit.isNotEmpty) {
        cmd.table = hit.first;
        cmd.askWhich = false;
      }
    }
    final intent = '${res['intent'] ?? ''}';
    if (intent == 'order') {
      for (final l in (res['lines'] as List? ?? [])) {
        final nm = norm('${(l as Map)['item'] ?? ''}');
        final hit = items.where((x) => norm('${x['name']}') == nm).toList();
        if (hit.isEmpty) continue;
        cmd.lines.add(OrderLine(hit.first, int.tryParse('${l['qty'] ?? 1}') ?? 1));
      }
      if (cmd.lines.isEmpty) return null;
      cmd.kind = 'order';
      return cmd;
    }
    if (intent == 'open_new') {
      // "ترابيزة جديدة" means a table, not a new table: ask which one
      cmd.kind = 'order';
      cmd.askWhich = true;
      return cmd;
    }
    if (intent == 'open' && cmd.table != null) {
      cmd.kind = 'open';
      return cmd;
    }
    if (intent == 'customer' && cmd.customer.isNotEmpty) {
      cmd.kind = 'customer';
      cmd.arg = cmd.customer;
      if (cmd.table == null) cmd.askWhich = true;
      return cmd;
    }
    final q = '${res['query'] ?? ''}';
    if (intent == 'query' && q.isNotEmpty && q != 'null') {
      cmd.kind = 'query';
      cmd.query = q;
      return cmd;
    }
    return null;
  }

class OrderLine {
  final Map<String, Object?> item;
  int qty;
  OrderLine(this.item, this.qty);
}

class ParsedCommand {
  String kind = 'unknown'; // order, open, open_new, query, salary, expense, customer, help
  List<OrderLine> lines = [];
  Map<String, Object?>? table;
  String query = '';
  String arg = '';
  double amount = 0;
  String customer = ''; // customer name spoken in the same sentence
  bool addTable = false; // explicit request to CREATE one: "ضيف ترابيزة" / "ترابيزة زيادة"
  bool askWhich = false; // a table was mentioned but not resolved: ask, never invent
  bool newTable = false; // an explicit "add a table" with no table to put it on
  int newNumber = 0; // the number he asked for when creating: "ضيف ترابيزة ٢١"
  bool removeMode = false; // "شيل الشاي"
}

/// The parser needs the item list, the table list and the learned aliases for every
/// sentence. Those three are small and change rarely, so they are cached and reloaded
/// only when a catalog write lands (Db.catalogV). Scanning them per sentence was the
/// main reason the sheet felt slow.
class ParseCache {
  static int _v = -1;
  static List<Map<String, Object?>>? _items, _tables, _aliases;

  static void _check() {
    if (_v == Db.catalogV) return;
    _v = Db.catalogV;
    _items = null;
    _tables = null;
    _aliases = null;
  }

  static Future<List<Map<String, Object?>>> items() async {
    _check();
    return _items ??= await Db.q('SELECT * FROM items');
  }

  static Future<List<Map<String, Object?>>> tables() async {
    _check();
    return _tables ??= await Db.q("SELECT * FROM tables_config WHERE COALESCE(is_active,1)=1");
  }

  static Future<List<Map<String, Object?>>> aliases() async {
    _check();
    return _aliases ??= await loadAliases();
  }
}

/// Local Arabic (Egyptian) command parser. No cloud AI: matches product and table names from the local DB.
Future<ParsedCommand> parseCommand(String raw) async {
  var text = norm(raw);
  for (final al in await ParseCache.aliases()) {
    final k = '${al['alias']}';
    if (k.isEmpty) continue;
    text = (' $text ').replaceAll(' $k ', ' ${norm('${al['target']}')} ').trim();
  }
  final cmd = ParsedCommand();
  final tables = await ParseCache.tables();
  final items = await ParseCache.items();

  final itemNorms = [for (final it in items) norm('${it['name']}')].where((e) => e.isNotEmpty).toList();

  // --- table name spoken in the same sentence: "اسم التربيزة المعلم" / "واسم التربيزة المعلم"
  // His tables are a fixed set, so a name he gives is the customer name on the table,
  // never the name of a table. These clauses run BEFORE the customer patterns,
  // otherwise "اسم التربيزة" is read as an item.
  final tNewNameRe = RegExp(
      r'(?:ترابيزه|تربيزه|طاوله|طاولة|طربيزه|ترابيزة)\s*(?:جديده|جديدة|جديد)\s*(?:و\s*)?(?:باسم|باسمها|اسمها|اسمه|سميها|سمي|اسم)\s+(.+)$');
  final tnn = tNewNameRe.firstMatch(text);
  if (tnn != null) {
    var rest = tnn.group(1)!.trim();
    const stops = [' و ', ' علي ', ' على ', ' فيها ', ' وحط '];
    for (final st in stops) {
      final i = rest.indexOf(st);
      if (i > 0) rest = rest.substring(0, i);
    }
    rest = rest.replaceAll(RegExp(r'^و\s+'), '').trim();
    if (rest.isNotEmpty && _looksLikeName(rest, itemNorms)) {
      cmd.customer = _fromRaw(raw, rest);
    }
    // drop only the naming part, keep "ترابيزة جديدة" for the fixed-table rule
    text = text.replaceFirst(tnn.group(1)!.trim(), ' ');
    text = text.replaceAll(RegExp(r'(?:و\s*)?(?:باسم|باسمها|اسمها|اسمه|سميها|سمي|اسم)\s*'), ' ');
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  final tNameRe = RegExp(r'(?:و\s*)?(?:اسم|باسم)\s*(?:ال)?(?:ترابيزه|تربيزه|طاوله|طاولة|طربيزه|ترابيزة)\s+(.+)$');
  final tnm = tNameRe.firstMatch(text);
  if (tnm != null) {
    var rest = tnm.group(1)!.trim();
    const stops = [' و ', ' علي ', ' على ', ' فيها ', ' وحط ', ' واضيف '];
    for (final st in stops) {
      final i = rest.indexOf(st);
      if (i > 0) rest = rest.substring(0, i);
    }
    rest = rest.replaceAll(RegExp(r'^و\s+'), '').trim();
    if (rest.isNotEmpty && _looksLikeName(rest, itemNorms)) {
      cmd.customer = _fromRaw(raw, rest);
    }
    // drop the whole clause from the text so its words never become items
    final cut = tnm.group(1)!.trim();
    text = text.replaceFirst(cut, ' ');
    text = text.replaceAll(RegExp(r'(?:و\s*)?(?:اسم|باسم)\s*(?:ال)?(?:ترابيزه|تربيزه|طاوله|طاولة|طربيزه|ترابيزة)\s*'), ' ');
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  // --- customer name spoken in the same sentence: "خلي اسمها السنطة" / "العميل اسمه محمد" / "باسم السنطة"
  final custRe = RegExp(r'(?:و\s*)?(?:خلي|خلى|خليها|حط|سمي|سجل|اعمل|غير)?\s*'
      r'(?:اسمها|اسمه|اسم الطاوله|اسم الطاولة|اسم العميل|اسم الزبون|باسمها|باسمه|باسم|العميل|الزبون|علي اسم|على اسم)\s+(.+)');
  final cm = custRe.firstMatch(text);
  if (cm != null) {
    var rest = cm.group(1)!.trim();
    // cut the name at the next connector/verb so the rest of the sentence stays usable
    const stops = [' و ', ' علي ', ' على ', ' في ', ' عشان ', ' وكمان ', ' كمان ', ' علي تربيزه ', ' علي طاوله '];
    for (final s in stops) {
      final i = rest.indexOf(s);
      if (i > 0) rest = rest.substring(0, i);
    }
    rest = rest.replaceAll(RegExp(r'^و\s+'), '').trim();
    if (rest.isNotEmpty && _looksLikeName(rest, itemNorms)) {
      cmd.customer = _fromRaw(raw, rest);
      final nr = norm(rest);
      final idx = text.indexOf(nr, cm.start);
      if (idx >= 0) {
        text = text.replaceRange(idx, idx + nr.length, ' ');
      } else {
        text = text.replaceRange(cm.start, cm.end, ' ');
      }
      text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    }
  }

  if (cmd.customer.isEmpty) {
    // "عميل جواها السنطة" / "العميل اسمها ..." / "حط فيها ..."
    final cm2 = RegExp(r'(?:عميل|العميل|زبون|الزبون)\s*(?:جواها|فيها|عليها|جوه|في|داخل)?\s+(.+)').firstMatch(text) ??
        RegExp(r'(?:خلي|خلى|حط|سجل)\s+(?:ال)?(?:ترابيزه|تربيزه|طاوله|طربيزه)?\s*(?:فيها|جواها|عليها|في|داخل)\s+(.+)').firstMatch(text);
    if (cm2 != null) {
      var rest = cm2.group(1)!.trim();
      const stops = [' و ', ' علي ', ' على ', ' في ', ' عشان '];
      for (final s in stops) {
        final i = rest.indexOf(s);
        if (i > 0) rest = rest.substring(0, i);
      }
      rest = rest.replaceAll(RegExp(r'^و\s+'), '').trim();
      if (rest.isNotEmpty && rest != 'عميل' && rest != 'العميل' && _looksLikeName(rest, itemNorms)) {
        cmd.customer = _fromRaw(raw, rest);
        final nr = norm(rest);
        final idx = text.indexOf(nr, cm2.start);
        if (idx >= 0) text = text.replaceRange(idx, idx + nr.length, ' ');
        text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
      }
    }
  }

  // --- "شيل الشاي" / "امسح القهوة"
  if (RegExp(r'^(شيل|امسح|الغي|احذف|نشيل)').hasMatch(text)) cmd.removeMode = true;

  // --- which table does he mean? Resolve it BEFORE any create decision:
  // an existing table always wins, and a table is only created when he explicitly
  // asks for one ("ضيف ترابيزة") and no table in the sentence matches.
  final table = matchTable(text, tables);

  // --- explicit create only: "ضيف ترابيزة" / "زود ترابيزة" / "ترابيزة زيادة"
  final explicitAdd = RegExp(r'(?:ضيف|زود|اضف|أضف|اعمل)\s*(?:لي|لنا)?\s*(?:ال)?(?:ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة)').hasMatch(text) ||
      RegExp(r'(?:ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة)\s*(?:زياده|كمان|اضافيه|جديده اضافيه)').hasMatch(text);

  // --- "على ترابيزة جديدة": his cafe has a fixed set of tables, so the word "جديدة"
  // in an open/add-order sentence is noise: it means "a table" and the app asks which one.
  final saidNew = RegExp(r'(ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة)\s*(جديده|جديد|فاضيه|فارغه|جديدة)').hasMatch(text) ||
      RegExp(r'(جديده|جديدة)\s*(ترابيزه|طاوله)').hasMatch(text);

  if (explicitAdd && table == null) {
    // he asked for a table and nothing matches: create one
    cmd.newTable = true;
    cmd.addTable = true;
    final asked = RegExp(r'(?:ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة)\s*(?:رقم\s*)?(\S+)').firstMatch(text);
    final n = asked == null ? null : numberOf(asked.group(1)!);
    if (n != null && n > 0) cmd.newNumber = n;
  }
  if (explicitAdd) {
    // "ضيف ترابيزة ٣ شاي" resolved to table 3: this adds to it, never creates a 21st
    text = text.replaceAll(RegExp(r'(?:ضيف|زود|اضف|أضف|اعمل)\s*(?:لي|لنا)?\s*(?:ال)?(?:ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة)\s*'), ' ');
    text = text.replaceAll(RegExp(r'(?:ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة)\s*(?:زياده|كمان|اضافيه|جديده اضافيه)\s*'), ' ');
    // the number that named the table is not a quantity
    if (table != null) {
      final tn = tableNo('${table['name']}');
      if (tn > 0) text = text.replaceFirst(RegExp('(^| )$tn( |\$)'), ' ');
    }
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
  if (saidNew) {
    text = text.replaceAll(RegExp(r'(علي|على|في)?\s*(ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة)\s*(جديده|جديد|فاضيه|فارغه|جديدة)'), ' ');
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  cmd.table = table;
  if (table == null && !cmd.newTable && (saidNew || RegExp(r'(ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة|طاولة|طاوله)').hasMatch(text))) {
    cmd.askWhich = true;
  }
  // queries
  final yesterday = RegExp(r'(امبارح|امس|الامس)').hasMatch(text);
  if (RegExp(r'(مصاريف|مصروف|المصاريف)').hasMatch(text) && !RegExp(r'(ضيف|سجل|احسب|اعمل)').hasMatch(text)) {
    cmd.kind = 'query';
    cmd.query = yesterday ? 'expenses_y' : 'expenses';
    return cmd;
  }
  if (RegExp(r'(رواتب|راتب|مرتب|مرتبات)').hasMatch(text) && !RegExp(r'(اصرف|ادفع|صرف|دفع)').hasMatch(text)) {
    cmd.kind = 'query';
    cmd.query = 'salary';
    return cmd;
  }
  if (RegExp(r'(اكتر|الاكثر|افضل)\s+(ال)?(اصناف|حاجات|منتجات)?\s*(مبيع|بيبيع)').hasMatch(text)) {
    cmd.kind = 'query';
    cmd.query = 'top';
    return cmd;
  }
  if (RegExp(r'(ملخص|تقرير|احصائيات|ارقام)').hasMatch(text)) {
    cmd.kind = 'query';
    cmd.query = yesterday ? 'summary_y' : 'summary';
    return cmd;
  }
  if (RegExp(r'(مبيعات|بعنا|ايراد|الايراد)').hasMatch(text) && !RegExp(r'(هات|عايز|ضيف)').hasMatch(text)) {
    cmd.kind = 'query';
    cmd.query = yesterday ? 'sales_y' : 'sales';
    return cmd;
  }
  if (RegExp(r'(كاش الدرج|الدرج|فلوس الدرج)').hasMatch(text)) {
    cmd.kind = 'query';
    cmd.query = 'drawer';
    return cmd;
  }
  if (RegExp(r'(نواقص|ناقص|مخزون|خلص)').hasMatch(text) && !RegExp(r'(هات|عايز)').hasMatch(text)) {
    cmd.kind = 'query';
    cmd.query = 'low';
    return cmd;
  }
  if (RegExp(r'(المفتوحه|مفتوحه|الطاولات الشغاله)').hasMatch(text)) {
    cmd.kind = 'query';
    cmd.query = 'open';
    return cmd;
  }
  if (RegExp(r'^(افتح|روح|وريني|اعرض)').hasMatch(text) && table != null) {
    cmd.kind = 'open';
    return cmd;
  }
  // pay salary: "اصرف راتب أحمد" / "ادفع مرتب أحمد"
  final sal = RegExp(r'(?:اصرف|ادفع|صرف|دفع)\s+(?:راتب|مرتب|رواتب|مرتبات)\s+(.+)').firstMatch(raw);
  if (sal != null) {
    cmd.kind = 'salary';
    cmd.arg = sal.group(1)!.trim();
    return cmd;
  }
  // add expense: "سجل مصروف بندورة 200" / "مصروف 150 كهربا"
  final exp = RegExp(r'(?:سجل|ضيف|اعمل|احسب)?\s*مصروف\s+(.+?)\s+(\d+(?:\.\d+)?)\s*(?:جنيه)?$').firstMatch(norm(raw));
  final exp2 = RegExp(r'(?:سجل|ضيف|اعمل)?\s*مصروف\s+(\d+(?:\.\d+)?)\s+(?:جنيه\s+)?(.+)$').firstMatch(norm(raw));
  if (exp != null) {
    cmd.kind = 'expense';
    cmd.arg = exp.group(1)!.trim();
    cmd.amount = double.tryParse(exp.group(2)!) ?? 0;
    return cmd;
  }
  if (exp2 != null) {
    cmd.kind = 'expense';
    cmd.amount = double.tryParse(exp2.group(1)!) ?? 0;
    cmd.arg = exp2.group(2)!.trim();
    return cmd;
  }
  // customer on a table: "عميل ترابيزة 3 اسمه محمد"
  final cus = RegExp(r'(?:عميل|customer)\s*(?:علي|على)?\s*(?:ترابيزه|ترابيزة|طاوله|طاولة|طربيزه)?\s*(\d+)?\s*(?:اسمه|باسم|باسمه)\s+(.+)').firstMatch(norm(raw));
  if (cus != null) {
    cmd.kind = 'customer';
    cmd.arg = cus.group(2)!.trim();
    return cmd;
  }
  // items
  final sorted = [...items]..sort((a, b) => '${b['name']}'.length.compareTo('${a['name']}'.length));
  var work = ' $text ';
  if (table != null) {
    work = work.replaceAll(norm('${table['name']}'), ' ');
    work = work.replaceAll(RegExp(r'(ترابيزه|تربيزه|طاوله|طربيزه|ترابيزة)\s*(رقم\s*)?\S+'), ' ');
  }
  final toks0 = work.trim().split(' ');
  void mark(int from, int len) {
    for (var k = from; k < from + len && k < toks0.length; k++) {
      toks0[k] = '\u0000';
    }
  }

  for (final it in sorted) {
    final n = norm('${it['name']}');
    if (n.isEmpty) continue;
    final nt = n.split(' ');
    // dual form: قهوه -> قهوتين
    final dual = n.endsWith('ه') && !n.contains(' ') ? '${n.substring(0, n.length - 1)}تين' : null;
    for (var s = 0; s < toks0.length; s++) {
      var matched = 0;
      var qty = 1;
      if (dual != null && toks0[s] == dual) {
        matched = 1;
        qty = 2;
      } else if (s + nt.length <= toks0.length) {
        var ok = true;
        for (var k = 0; k < nt.length; k++) {
          final tk = toks0[s + k];
          final base = tk.startsWith('و') && tk.length > 2 ? tk.substring(1) : tk;
          if (tk != nt[k] && base != nt[k] && tk != 'ال${nt[k]}' && !_close(tk, nt[k]) && !_close(base, nt[k])) ok = false;
        }
        if (ok) matched = nt.length;
      }
      if (matched == 0) continue;
      // quantity before (1-2 tokens) or after
      int? q;
      var qs = -1;
      for (var back = 1; back <= 2 && s - back >= 0; back++) {
        final cand = norm(toks0[s - back]);
        final v = numberOf(cand.startsWith('و') && cand.length > 2 && numberOf(cand.substring(1)) != null ? cand.substring(1) : cand);
        if (v != null) {
          q = v;
          qs = s - back;
          break;
        }
        if (cand == '\u0000' || cand.isEmpty) break;
      }
      if (q == null && s + matched < toks0.length) {
        final v = numberOf(toks0[s + matched]);
        if (v != null && v < 50) {
          q = v;
          qs = s + matched;
        }
      }
      if (q != null) qty = q;
      final ex = cmd.lines.where((l) => l.item['name'] == it['name']);
      if (ex.isNotEmpty) {
        ex.first.qty += qty;
      } else {
        cmd.lines.add(OrderLine(it, qty));
      }
      mark(s, matched);
      if (qs >= 0) toks0[qs] = '\u0000';
    }
  }
  if (cmd.removeMode && cmd.lines.isNotEmpty) {
    cmd.kind = 'remove';
  } else if (cmd.lines.isNotEmpty) {
    cmd.kind = 'order';
  } else if (cmd.newTable) {
    cmd.kind = 'open_new';
  } else if (cmd.customer.isNotEmpty) {
    cmd.kind = 'customer';
    cmd.arg = cmd.customer;
    cmd.table = table;
  } else if (cmd.askWhich) {
    cmd.kind = 'order'; // empty lines: the "which table?" question runs first
  } else if (table != null) {
    cmd.kind = 'open';
  }
  return cmd;
}

// ---------- Floating bubble ----------
class AssistantBubble extends StatefulWidget {
  const AssistantBubble({super.key});
  @override
  State<AssistantBubble> createState() => _AssistantBubbleState();
}

class _AssistantBubbleState extends State<AssistantBubble> with SingleTickerProviderStateMixin {
  late final AnimationController pulse = AnimationController(vsync: this, duration: const Duration(seconds: 2))..repeat(reverse: true);
  double top = 0.55;

  @override
  void dispose() {
    pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final h = MediaQuery.of(c).size.height;
    return Positioned(
      right: 8,
      top: (h * top).clamp(80, h - 200),
      child: GestureDetector(
        onVerticalDragUpdate: (d) => setState(() => top = (top + d.delta.dy / h).clamp(0.12, 0.8)),
        onTap: () => showModalBottomSheet(
            context: c,
            isScrollControlled: true,
            backgroundColor: Colors.transparent,
            builder: (_) => const AssistantSheet()),
        child: AnimatedBuilder(
          animation: pulse,
          builder: (c, _) => Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFFF2D675), Color(0xFFB8892B)]),
              boxShadow: [BoxShadow(color: gold.withOpacity(.25 + .3 * pulse.value), blurRadius: 10 + 12 * pulse.value, spreadRadius: 1 + 3 * pulse.value)],
            ),
            child: const Icon(Icons.coffee_rounded, color: Color(0xFF241912), size: 28),
          ),
        ),
      ),
    );
  }
}

class _Msg {
  String text;
  final bool mine;
  final List<(String, VoidCallback)> actions;
  _Msg(this.text, this.mine, [this.actions = const []]);
}

class AssistantSheet extends StatefulWidget {
  /// Only the screenshot harness fills this: a few messages to render a real
  /// conversation. The app always opens the sheet with null.
  final List<Map<String, Object?>>? demo;
  const AssistantSheet({super.key, this.demo});
  @override
  State<AssistantSheet> createState() => _AssistantSheetState();
}

class _AssistantSheetState extends State<AssistantSheet> {
  final msgs = <_Msg>[];
  final input = TextEditingController();
  final scroll = ScrollController();
  final speech = SpeechToText();
  bool listening = false, speechOk = false, voiceReply = true;
  Future<bool>? _speechInit;
  Timer? recTimer;
  int recSec = 0;
  int learnPct = 0, learnPhrases = 0, learnLocal = 0, learnTotal = 0;
  ParsedCommand? pending;
  AgentTurn? lastTurn;
  AgentChat? _chat;
  AgentChat get chat => _chat ??= AgentChat();
  bool noteRec = false;
  bool aiReady = false;
  bool offline = false;

  @override
  void initState() {
    super.initState();
    _initVoice();
    loadProgress();
    offline = Prefs.offline.value;
    AiConfig.load().then((c) {
      if (mounted) setState(() => aiReady = c.ready);
    }).catchError((_) {});
    say('أيوه يا معلمي اؤمرني عاوز إيه', keys: ['greet']);
    final d = widget.demo;
    if (d != null) {
      for (final m in d) {
        msgs.add(_Msg(
          '${m['text']}',
          m['mine'] == true,
          m['actions'] == true
              ? [('تأكيد', () {}), ('تعديل', () {}), ('إلغاء', () {})]
              : const [],
        ));
      }
      setState(() {});
    }
    openingAlert();
  }

  /// On opening: items that are low/finished AND had movement today.
  /// Computed once per business day per stock change: the sheet opens dozens of times a
  /// shift and re-running these two queries each time was pure cost.
  static String? _alertDay;
  static int _alertV = -1;
  static String? _alertText;
  static bool _alertHot = false;

  Future<void> openingAlert() async {
    try {
      final bd = bizDate();
      if (_alertDay != bd || _alertV != Db.stockV) {
        _alertDay = bd;
        _alertV = Db.stockV;
        _alertText = null;
        final low = await lowStock();
        if (low.isEmpty) return;
        final moved = await Db.q('SELECT DISTINCT item_name FROM sales WHERE business_date=?', [bd]);
        final names = moved.map((e) => '${e['item_name']}').toSet();
        final hot = low.where((l) => names.contains('${l['name']}')).toList();
        final show = (hot.isEmpty ? low : hot).take(5).toList();
        if (show.isEmpty) return;
        final txt = show.map((e) => '${e['name']} (${num0(e['stock'])})').join('، ');
        _alertHot = hot.isEmpty;
        _alertText = _alertHot ? 'عندك نواقص: $txt' : 'قبل ما نبدأ: $txt قربوا يخلصوا وكان فيهم حركة النهارده.';
      }
      if (_alertText == null) return;
      add(_Msg(_alertText!, false, const []));
    } catch (_) {}
  }


  @override
  void dispose() {
    recTimer?.cancel();
    try {
      speech.stop().catchError((_) {});
      Voice.stop();
    } catch (_) {}
    super.dispose();
  }

  void add(_Msg m) {
    setState(() => msgs.add(m));
    Future.delayed(const Duration(milliseconds: 80), () {
      if (scroll.hasClients) scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    });
  }

  /// Shows the reply and speaks it: recorded Egyptian clips ([keys]) + phone TTS for dynamic [tail].
  void say(String t, {List<(String, VoidCallback)> actions = const [], List<String> keys = const [], String tail = '', List<String> after = const []}) {
    add(_Msg(t, false, actions));
    if (voiceReply) Voice.say(t, keys: keys, tail: tail, after: after);
  }

  Future<void> loadProgress() async {
    try {
      final st = await learningStats();
      if (!mounted) return;
      setState(() {
        learnPct = st['pct'] ?? 0;
        learnPhrases = st['phrases'] ?? 0;
        learnLocal = st['local'] ?? 0;
        learnTotal = st['total'] ?? 0;
      });
    } catch (_) {}
  }

  /// Initializes the phone recogniser once; returns whether it is usable.
  Future<bool> _ensureSpeech() {
    return _speechInit ??= () async {
      try {
        final ok = await speech.initialize(
          onError: (e) {
            if (mounted) setState(() => listening = false);
          },
          onStatus: (s) {
            if (s == 'done' || s == 'notListening') {
              if (mounted) setState(() => listening = false);
            }
          },
        );
        speechOk = ok;
        return ok;
      } catch (_) {
        speechOk = false;
        return false;
      }
    }();
  }

  Future<void> _initVoice() async {
    await _ensureSpeech();
    if (mounted) setState(() {});
  }

  /// Arabic if the phone has it, otherwise the phone default.
  Future<String> _bestLocale() async {
    try {
      final ls = await speech.locales();
      for (final l in ls) {
        if (l.localeId.replaceAll('-', '_').toLowerCase() == 'ar_eg') return l.localeId;
      }
      for (final l in ls) {
        if (l.localeId.toLowerCase().startsWith('ar')) return l.localeId;
      }
    } catch (_) {}
    return 'ar_EG';
  }

  void _endRec() {
    recTimer?.cancel();
    recTimer = null;
    if (mounted) {
      setState(() {
        listening = false;
        recSec = 0;
      });
    }
  }

  Future<void> listen() async {
    if (listening) {
      try {
        await speech.stop();
      } catch (_) {}
      if (mounted) setState(() => listening = false);
      return;
    }
    if (mounted) {
      setState(() {
        listening = true;
        recSec = 0;
      });
    }
    recTimer?.cancel();
    recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && listening) setState(() => recSec++);
    });
    final ok = await _ensureSpeech();
    if (!ok) {
      _endRec();
      say('مش لاقي محرك تعرف على الصوت في الموبايل. نزّل Speech Recognition من جوجل بلاي، أو اسمح للميكروفون من إعدادات التطبيق، أو اكتب طلبك.',
          keys: ['mic_off']);
      return;
    }
    try {
      await Voice.stop();
    } catch (_) {}
    var got = '';
    try {
      await speech.listen(
        localeId: await _bestLocale(),
        listenFor: const Duration(seconds: 25),
        pauseFor: const Duration(seconds: 3),
        onResult: (r) {
          got = r.recognizedWords;
          if (mounted) setState(() => input.text = got);
          if (r.finalResult && got.trim().isNotEmpty) {
            _endRec();
            say('سمعت: "$got"\nعدّل لو محتاج واضغط إرسال.', keys: ['ok']);
          }
        },
      );
    } catch (e) {
      _endRec();
      say('تعذر تشغيل الميكروفون ($e). اسمح للميكروفون من إعدادات التطبيق أو اكتب طلبك.', keys: ['mic_off']);
      return;
    }
    // if nothing arrives at all, speak up instead of staying silent
    Future.delayed(const Duration(seconds: 12), () {
      if (mounted && listening && got.trim().isEmpty) {
        _endRec();
        say('مسمعتش حاجة. اتأكد إن النت شغال والميكروفون مش مشغول بتطبيق تاني.', keys: ['mic_off']);
      }
    });
  }

  Future<void> send() async {
    final t = input.text.trim();
    if (t.isEmpty) return;
    input.clear();
    add(_Msg(t, true));
    await handle(t);
  }

  String? lastTableId; // remembers the last table we touched, so "ضيف عليها" works

  Future<Map<String, Object?>?> _tableById(String? id) async =>
      id == null ? null : await Db.one('SELECT * FROM tables_config WHERE id=?', [id]);

  /// The table with this number, whatever it is called ("3" or "ترابيزة ٣").
  Future<Map<String, Object?>?> _tableByNumber(int n) async {
    final tables = await Db.q("SELECT * FROM tables_config WHERE COALESCE(is_active,1)=1 ORDER BY CAST(sort_order AS INTEGER), name");
    for (final t in tables) {
      if (tableNo('${t['name']}') == n) return t;
    }
    for (final t in tables) {
      if ('${t['id']}' == 'table$n') return t;
    }
    return null;
  }

  /// The same permission keys the screens use (can() in main.dart).
  /// The assistant can never do more than the logged-in user may do by hand.
  bool canAny(List<String> keys) => keys.any(can);

  List<String> permsFor(String kind, [String query = '']) {
    switch (kind) {
      case 'salary':
        return ['add_salaries'];
      case 'expense':
        return ['add_expenses'];
      case 'query':
        switch (query) {
          case 'sales':
          case 'sales_y':
          case 'summary':
          case 'summary_y':
          case 'top':
            return ['view_sales', 'view_reports'];
          case 'expenses':
          case 'expenses_y':
            return ['view_expenses', 'view_reports'];
          case 'salary':
            return ['view_salaries'];
          case 'low':
            return ['view_inventory'];
          case 'drawer':
            return ['view_shift_reports', 'view_pos'];
          default:
            return ['view_pos'];
        }
      default:
        return ['view_pos'];
    }
  }

  /// One short Arabic sentence describing what the parser understood, for the inspector.
  String _describe(ParsedCommand cmd) {
    final bits = <String>[];
    switch (cmd.kind) {
      case 'order':
        bits.add(cmd.newTable ? 'فتح طاولة جديدة' : 'إضافة أصناف');
        break;
      case 'open':
        bits.add('فتح طاولة');
        break;
      case 'open_new':
        bits.add('فتح طاولة جديدة');
        break;
      case 'remove':
        bits.add('شيل أصناف');
        break;
      case 'query':
        bits.add('سؤال عن البيانات');
        break;
      case 'salary':
        bits.add('صرف راتب');
        break;
      case 'expense':
        bits.add('تسجيل مصروف');
        break;
      case 'customer':
        bits.add('اسم عميل على الطاولة');
        break;
      default:
        bits.add('مش متأكد إيه المطلوب');
    }
    if (cmd.table != null) bits.add('الطاولة: ${cmd.table!['name']}');
    if (cmd.askWhich) bits.add('الطاولة: لسه محتاجة تحديد');
    if (cmd.customer.isNotEmpty) bits.add('العميل: ${cmd.customer}');
    if (cmd.lines.isNotEmpty) bits.add('الأصناف: ${cmd.lines.map((l) => '${l.qty} ${l.item['name']}').join('، ')}');
    if (cmd.query.isNotEmpty) bits.add('السؤال: ${cmd.query}');
    if (cmd.arg.isNotEmpty && cmd.kind != 'query') bits.add('التفاصيل: ${cmd.arg}');
    if (cmd.amount > 0) bits.add('المبلغ: ${money(cmd.amount)}');
    return bits.join(' · ');
  }

  void notAllowed(List<String> keys) {
    final label = keys.map((k) => permLabels[k]).whereType<String>().join(' أو ');
    say('معلش يا ${Session.name}، العملية دي محتاجة صلاحية «$label». كلم المدير يفعّلها لك.', keys: []);
  }

  /// A voice note: the audio goes to the model as an audio part, and the model's own
  /// sentence (plus the تأكيد card for anything that changes data) is the confirmation.
  Future<void> toggleNote() async {
    if (noteRec) {
      final note = await VoiceNote.stop();
      if (mounted) setState(() => noteRec = false);
      if (note == null) {
        say(VoiceNote.lastError ?? 'الرسالة الصوتية قصيرة أوي، جرّب تاني.', keys: ['not_understood']);
        return;
      }
      add(_Msg('🎤 ملاحظة صوتية (${note.seconds} ث)', true));
      final done = await toolTurn('', parts: [
        {
          'inlineData': {'mimeType': note.mime, 'data': note.b64}
        }
      ]);
      if (!done) say('مش عارف أفهم الملاحظة دلوقتي. جرّب تاني أو اكتب.', keys: ['not_understood']);
      return;
    }
    try {
      await Voice.stop();
    } catch (_) {}
    if (await VoiceNote.start()) {
      if (mounted) setState(() => noteRec = true);
      say('سجل يا معلمي، واضغط الزرار تاني عشان أبعت.', keys: ['ok']);
    } else {
      say(VoiceNote.lastError ?? 'مش عارف أسجل دلوقتي. جرّب تاني أو اكتب.', keys: ['mic_off']);
    }
  }

  /// The model turn: it streams into the chat as it arrives, runs the read-only tools
  /// itself, and stops at any tool that changes data until the user says تأكيد.
  Future<bool> toolTurn(String t, {List<Map<String, Object?>> parts = const []}) async {
    final c = chat;
    var streamed = false;
    var idx = -1;
    LlmTurn? turn;
    try {
      turn = await c.ask(t, parts: parts, onText: (soFar) {
        if (!mounted) return;
        if (!streamed) {
          streamed = true;
          idx = msgs.length;
          add(_Msg(soFar, false));
        } else if (idx >= 0 && idx < msgs.length) {
          setState(() => msgs[idx].text = soFar);
        }
      });
    } catch (_) {
      return false;
    }
    if (turn == null) return false;
    if (turn.text.trim().isEmpty && turn.steps.isEmpty && turn.proposal == null) return false;
    _showTurn(t, turn, streamed: streamed, idx: idx);
    return true;
  }

  /// Puts a model turn in the chat: the sentence, the tools it ran, and the card that
  /// asks for a yes before anything changes.
  void _showTurn(String t, LlmTurn turn, {bool streamed = false, int idx = -1}) {
    if (turn.answeredBy != null) {
      add(_Msg('رد عليك بـ ${turn.answeredBy} لأن الموديل اللي اخترته مش شغال دلوقتي.', false));
    }
    final rec = lastTurn ?? AgentTurn(t, 'القهوجي');
    for (final s in turn.steps) {
      if (!rec.steps.contains(s)) rec.steps.add(s);
    }
    lastTurn = rec;
    final text = turn.text.trim();
    if (streamed && idx >= 0 && idx < msgs.length) {
      if (text.isNotEmpty) setState(() => msgs[idx].text = text);
    } else if (text.isNotEmpty) {
      add(_Msg(text, false));
    }
    if (text.isNotEmpty && voiceReply) Voice.say(text);
    final p = turn.proposal;
    if (p != null) {
      add(_Msg(p.line, false, [
        ('تأكيد', () => _confirmTool()),
        ('تعديل', () => _editTool()),
        ('إلغاء', () => _cancelTool()),
      ]));
    } else if (rec.steps.isNotEmpty) {
      add(_Msg('شفت ${rec.steps.length} أداة', false, [('التفاصيل', () => AgentInspectorSheet.show(context, rec))]));
    }
  }

  Future<void> _confirmTool() async {
    final c = chat;
    if (c.pending == null) return;
    var streamed = false;
    var idx = -1;
    LlmTurn? turn;
    try {
      turn = await c.confirm(onText: (soFar) {
        if (!mounted) return;
        if (!streamed) {
          streamed = true;
          idx = msgs.length;
          add(_Msg(soFar, false));
        } else if (idx >= 0 && idx < msgs.length) {
          setState(() => msgs[idx].text = soFar);
        }
      });
    } catch (_) {}
    if (turn != null && (turn.text.trim().isNotEmpty || turn.steps.isNotEmpty)) {
      _showTurn('', turn, streamed: streamed, idx: idx);
    }
  }

  /// Puts the proposal back in the text box so he can change a word and send it again.
  void _editTool() {
    final p = chat.pending;
    if (p == null) return;
    chat.cancel();
    input.text = p.line;
    setState(() {});
  }

  void _cancelTool() {
    chat.cancel();
    say('تمام، لغيتها.', keys: ['cancelled']);
  }

  Future<void> handle(String t) async {
    final n = norm(t);
    // follow-up: pending order waiting for a table
    if (pending != null && pending!.table == null && pending!.kind == 'order') {
      final c2 = await parseCommand(t);
      if (c2.newTable) {
        pending!.newTable = true;
        pending!.newNumber = c2.newNumber;
        if (c2.customer.isNotEmpty) pending!.customer = c2.customer;
        return confirmOrder(pending!);
      }
      if (c2.table != null) {
        pending!.table = c2.table;
        if (c2.customer.isNotEmpty) pending!.customer = c2.customer;
        return confirmOrder(pending!);
      }
      // a bare number answers "على أنهي طاولة؟"
      final only = int.tryParse(n);
      if (only != null) {
        final tb = await _tableByNumber(only);
        if (tb != null) {
          pending!.table = tb;
          return confirmOrder(pending!);
        }
      }
      if (c2.customer.isNotEmpty) {
        pending!.customer = c2.customer;
        return confirmOrder(pending!);
      }
      // "ترابيزة جديدة" is not a table: ask again instead of inventing one
      if (c2.askWhich) return askTable(pending!);
    }
    if (RegExp(r'^(لا|الغي|الغاء|كنسل|سيبك)').hasMatch(n)) {
      pending = null;
      return say('تمام، لغيت.', keys: ['cancelled']);
    }
    // teach: "X يعني Y"
    final teach = RegExp(r'(.+?)\s+(?:يعني|معناها|يعنى)\s+(.+)').firstMatch(t);
    if (teach != null) return teachAlias(teach.group(1)!.trim(), teach.group(2)!.trim());

    var cmd = await parseCommand(t);
    var via = cmd.kind == 'unknown' ? 'none' : 'local';
    // AI-first when he turned it on: the local rules only keep the sentences they fully resolved
    // (a real table + real items). Everything else goes learned-store -> AI -> local fallback.
    final localConfident = (cmd.kind == 'order' || cmd.kind == 'open' || cmd.kind == 'remove') &&
        cmd.table != null &&
        !cmd.askWhich &&
        !cmd.newTable;
    if (!localConfident) {
      // 1) something the AI taught us before: local, free, no token
      final learned = await learnedCommand(t);
      if (learned != null) {
        cmd = learned;
        via = 'learned';
      } else {
        final cfg = await AiConfig.load();
        if (cfg.ready) {
          // 2) outside the app's business? refuse locally, never spend a token
          final items = [for (final i in await ParseCache.items()) '${i['name']}'];
          final tables = [for (final x in await ParseCache.tables()) '${x['name']}'];
          if (!inScope(t, items, tables)) {
            return say('ده خارج اختصاصي يا معلم. أنا مساعد الكاشير بس: الطاولات والطلبات والمنيو والمخزون والمبيعات.', keys: ['out_of_scope']);
          }
          // 3) the model decides and calls the real tools; anything it cannot
          //    answer stays on the old JSON-intent path below.
          if (await toolTurn(t)) return;
          if (chat.capped) {
            chat.capped = false;
            return say('القهوجي مشغول شوية من كتر الطلبات، جرّب تاني بعد دقيقة.', keys: ['not_understood']);
          }
          if (chat.lastError != null) {
            // Both models failed: show Google's own words, then carry on with the local
            // rules so the sentence is still handled by what the app knows by heart.
            final why = chat.lastError!;
            chat.lastError = null;
            add(_Msg('جوجل مردتش على الطلب: $why', false));
          } else {
            // 4) ask the AI, and remember the answer so the next time is local
            final ai = await aiCommand(t);
            if (ai != null) {
              cmd = ai;
              via = 'ai';
            }
          }
        }
      }
    }
    try {
      await recordStat(norm(t), via);
    } catch (_) {}

    // "ضيف عليها كمان ..." continues on the last table we used
    if (!cmd.newTable && cmd.table == null && lastTableId != null && (cmd.kind == 'order' || cmd.kind == 'unknown') && RegExp(r'(عليها|عليه|نفسها|كمان|كمل|ضيف علي)').hasMatch(n)) {
      cmd.table = await _tableById(lastTableId);
    }
    // what the inspector shows as "فهمت"
    lastTurn = AgentTurn(t, _describe(cmd));
    // every action runs on the logged-in user's own permissions: no more, no less
    final need = permsFor(cmd.kind, cmd.query);
    if (!canAny(need)) return notAllowed(need);
    switch (cmd.kind) {
      case 'order':
        pending = cmd;
        if (cmd.newTable) return confirmOrder(cmd);
        if (cmd.table == null) return askTable(cmd);
        return confirmOrder(cmd);
      case 'open_new':
        pending = cmd;
        return confirmOrder(cmd);
      case 'remove':
        return removeLines(cmd);
      case 'open':
        final tb = cmd.table!;
        say('فتحت ${tb['name']}', keys: ['opened'], tail: '${tb['name']}');
        if (!mounted) return;
        Navigator.pop(context);
        navKey.currentState?.push(MaterialPageRoute(builder: (_) => TableDetail(tableId: '${tb['id']}', name: '${tb['name']}', isRental: tb['type'] == 'rental')));
        return;
      case 'query':
        return answerQuery(cmd.query);
      case 'salary':
        return paySalaryByName(cmd.arg);
      case 'expense':
        return addExpenseByVoice(cmd.arg, cmd.amount);
      case 'customer':
        if (cmd.table != null) return setCustomerByVoice(cmd.table, cmd.arg);
        return askTable(cmd);
      default:
        return notUnderstood(t);
    }
  }

  /// Not understood: ask which item he means, and remember the answer as an alias.
  Future<void> notUnderstood(String raw) async {
    final text = norm(raw);
    final items = await ParseCache.items();
    final toks = text.split(' ').where((w) => w.length > 2 && numberOf(w) == null).toList();
    final scored = <(Map<String, Object?>, int)>[];
    for (final it in items) {
      final nm = norm('${it['name']}');
      var sc = 0;
      for (final tk in toks) {
        if (nm.contains(tk) || tk.contains(nm)) {
          sc += 3;
        } else {
          var common = 0;
          for (final ch in tk.split('')) {
            if (nm.contains(ch)) common++;
          }
          if (common >= 2) sc += 1;
        }
      }
      if (sc > 0) scored.add((it, sc));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    final top = scored.take(4).toList();
    if (top.isEmpty) {
      return say('مفهمتش قصدك. جرب تقول: "واحد قهوة واتنين شاي على ترابيزة جديدة وخلي اسمها السنطة" أو "ضيف 2 قهوة على ترابيزة 3" أو "مبيعات النهارده".', keys: ['not_understood']);
    }
    final word = toks.isEmpty ? raw : toks.first;
    say('مفهمتش "$word". تقصد أنهي صنف؟',
        keys: ['not_understood'],
        actions: [
          for (final e in top)
            (
              '${e.$1['name']}',
              () async {
                await learnAlias(word, 'item', '${e.$1['name']}');
                say('تمام، حفظت إن "$word" يعني ${e.$1['name']}. قول طلبك تاني.', keys: ['ok']);
              }
            ),
        ]);
  }

  Future<void> teachAlias(String word, String target) async {
    final items = await ParseCache.items();
    final tables = await ParseCache.tables();
    final tn = norm(target);
    final it = items.where((i) => norm('${i['name']}') == tn || norm('${i['name']}').contains(tn)).toList();
    final tb = tables.where((i) => norm('${i['name']}') == tn || norm('${i['name']}').contains(tn)).toList();
    if (it.isEmpty && tb.isEmpty) return say('مش لاقي "$target" في الأصناف ولا الطاولات.', keys: ['not_understood']);
    final kind = it.isNotEmpty ? 'item' : 'table';
    final name = it.isNotEmpty ? '${it.first['name']}' : '${tb.first['name']}';
    await learnAlias(norm(word), kind, name);
    say('تمام، من دلوقتي "$word" يعني $name.', keys: ['ok']);
  }

  /// Optional AI mode: turns free speech into a command. Returns null when AI is off or fails.
  Future<ParsedCommand?> _fromPayload(Map<String, dynamic> res) => commandFromPayload(res);

  /// A sentence the AI already taught us: answered from the local store, no AI call.
  Future<ParsedCommand?> learnedCommand(String text) async {
    final payload = await recallPhrase(norm(text));
    if (payload == null) return null;
    return _fromPayload(payload);
  }

  Future<ParsedCommand?> aiCommand(String text) async {
    final cfg = await AiConfig.load();
    if (!cfg.ready) return null;
    final items = [for (final i in await ParseCache.items()) '${i['name']}'];
    final tables = [for (final t in await ParseCache.tables()) '${t['name']}'];
    final res = await aiInterpret(text, items, tables);
    if (res == null) return null;
    final cmd = await _fromPayload(res);
    // AI is a teacher: whatever it understood is stored and reused next time for free.
    if (cmd != null) await rememberPhrase(norm(text), res);
    return cmd;
  }

  /// Never invent a table: list every table with its free/busy mark and let him pick.
  Future<void> askTable(ParsedCommand cmd) async {
    final tables = await Db.q("SELECT * FROM tables_config WHERE COALESCE(is_active,1)=1 ORDER BY CAST(sort_order AS INTEGER), name");
    final occ = {for (final r in await Db.q('SELECT table_id, COUNT(*) c FROM orders GROUP BY table_id')) '${r['table_id']}': int0(r['c'])};
    final rent = {for (final r in await Db.q("SELECT table_id FROM rental_tables WHERE status='active'")) '${r['table_id']}'};
    bool busy(Map<String, Object?> t) => (occ['${t['id']}'] ?? 0) > 0 || rent.contains('${t['id']}');
    final what = cmd.lines.isNotEmpty
        ? 'فهمت ${cmd.lines.map((l) => '${l.qty} ${l.item['name']}').join('، ')}. على أنهي طاولة؟'
        : (cmd.customer.isNotEmpty ? 'أحط ${cmd.customer} على أنهي طاولة؟' : 'على أنهي طاولة؟');
    if (tables.isEmpty) return say('مفيش طاولات متعرفة. ضيفها من إعدادات الطاولات الأول.', keys: ['not_understood']);
    final acts = <(String, VoidCallback)>[
      for (final t in tables)
        (
          '${t['name']} ${busy(t) ? '• مشغولة' : '✓ فاضية'}',
          () async {
            final tb = await Db.one('SELECT * FROM tables_config WHERE id=?', [t['id']]);
            if (tb == null) return;
            if (cmd.kind == 'customer') return setCustomerByVoice(tb, cmd.customer);
            cmd.table = tb;
            cmd.newTable = false;
            return confirmOrder(cmd);
          }
        ),
      // creating is offered only when he explicitly asked to add a table
      if (cmd.addTable)
        (
          'ضيف طاولة جديدة',
          () async {
            cmd.newTable = true;
            cmd.table = null;
            await confirmOrder(cmd);
          }
        ),
    ];
    say(what, keys: ['which_table'], actions: acts);
  }

  Future<void> confirmOrder(ParsedCommand cmd) async {
    if (!canAny(permsFor('order'))) return notAllowed(permsFor('order'));
    final desc = cmd.lines.map((l) => '${l.qty} ${l.item['name']}').join('، ');
    final who = cmd.customer.isEmpty ? '' : ' باسم ${cmd.customer}';
    final where = cmd.newTable ? 'طاولة جديدة$who' : '${cmd.table?['name']}$who';
    final head = cmd.lines.isEmpty ? 'هفتح $where' : 'هضيف $desc على $where';
    say('$head. أأكد؟',
        keys: ['adding'],
        tail: cmd.lines.isEmpty ? '' : '${cmd.lines.map((l) => '${l.qty} ${l.item['name']}').join(' و ')} ${cmd.table?['name'] ?? ''}',
        actions: [
          (
            'تأكيد',
            () async {
              pending = null;
              var table = cmd.table;
              if (cmd.newTable) {
                table = await createTable(number: cmd.newNumber);
                cmd.newTable = false;
                cmd.table = table;
              }
              if (table == null) {
                say('محتاج أعرف الطاولة الأول.', keys: ['not_understood']);
                return;
              }
              final turn = lastTurn ?? AgentTurn('', '');
              if (cmd.customer.isNotEmpty) {
                turn.steps.add(await AgentTools.call('set_customer', {'table': '${table['id']}', 'name': cmd.customer}));
              }
              if (cmd.lines.isNotEmpty) {
                turn.steps.add(await AgentTools.call('add_items', {
                  'table': '${table['id']}',
                  'lines': [
                    for (final l in cmd.lines) {'item': '${l.item['name']}', 'qty': l.qty}
                  ],
                }));
              }
              lastTableId = '${table['id']}';
              final failed = turn.steps.where((s) => !s.result.ok).toList();
              if (failed.isNotEmpty) {
                say(failed.last.result.say, keys: ['not_understood']);
                return;
              }
              final done = cmd.lines.isEmpty ? 'فتحت ${table['name']}$who' : 'اتضاف $desc على ${table['name']}$who';
              say('تمام يا معلمي، $done.',
                  keys: ['added'],
                  tail: cmd.lines.isEmpty ? '${table['name']}' : desc,
                  actions: [
                    ('شفت ${turn.steps.length} أداة · التفاصيل', () => AgentInspectorSheet.show(context, turn)),
                  ]);
            }
          ),
          (
            'إلغاء',
            () {
              pending = null;
              say('تمام، لغيت الطلب.', keys: ['cancelled']);
            }
          ),
        ]);
  }

  /// "شيل الشاي" / "امسح القهوة": reduces or deletes order lines on the table.
  Future<void> removeLines(ParsedCommand cmd) async {
    if (!canAny(permsFor('order'))) return notAllowed(permsFor('order'));
    var table = cmd.table;
    table ??= await _tableById(lastTableId);
    if (table == null) return say('قول على أنهي طاولة أشيل منها.', keys: ['not_understood']);
    final t = table;
    final desc = cmd.lines.map((l) => '${l.qty} ${l.item['name']}').join('، ');
    say('هشيل $desc من ${t['name']}. أأكد؟', keys: ['adding'], actions: [
      (
        'تأكيد',
        () async {
          for (final l in cmd.lines) {
            final row = await Db.one('SELECT * FROM orders WHERE table_id=? AND item_name=?', [t['id'], l.item['name']]);
            if (row == null) continue;
            final left = int0(row['quantity']) - l.qty;
            if (left <= 0) {
              await Db.delete('orders', 'id=?', [row['id']], rowId: '${row['id']}');
            } else {
              await Db.update('orders', {'quantity': left}, 'id=?', [row['id']], rowId: '${row['id']}');
            }
          }
          await clearCustomerIfEmpty('${t['id']}');
          lastTableId = '${t['id']}';
          say('تمام، شلت $desc من ${t['name']}.', keys: ['ok']);
        }
      ),
      ('إلغاء', () => say('تمام، لغيت.', keys: ['cancelled'])),
    ]);
  }

  Future<void> paySalaryByName(String name) async {
    if (!canAny(permsFor('salary'))) return notAllowed(permsFor('salary'));
    if (Session.shift == null) return say('افتح وردية الأول.', keys: ['no_shift']);
    final emps = await Db.q('SELECT * FROM salary_employees');
    final n = norm(name);
    final hits = emps.where((e) => norm('${e['employee_name']}').contains(n) || n.contains(norm('${e['employee_name']}'))).toList();
    if (hits.isEmpty) return say('مفيش موظف اسمه $name. الموظفين: ${emps.map((e) => '${e['employee_name']}').join('، ')}', keys: ['not_understood']);
    final e = hits.first;
    final amt = num0(e['daily_salary']);
    final bd = bizDate();
    final dup = await Db.one('SELECT id FROM salaries WHERE business_date=? AND employee_id=?', [bd, e['id']]);
    say(dup == null
        ? 'هصرف ${money(amt)} لـ ${e['employee_name']}. أأكد؟'
        : '${e['employee_name']} اتصرفله النهارده قبل كده. تصرف تاني ${money(amt)}؟', keys: ['adding'], actions: [
      (
        'تأكيد',
        () async {
          final turn = lastTurn ?? AgentTurn('', '');
          final step = await AgentTools.call('pay_salary', {'employee': '${e['employee_name']}'});
          turn.steps.add(step);
          say(step.result.say,
              keys: [step.result.ok ? 'ok' : 'not_understood'],
              tail: '${e['employee_name']}',
              actions: [('شفت أداة · التفاصيل', () => AgentInspectorSheet.show(context, turn))]);
        }
      ),
      ('إلغاء', () => say('تمام، لغيت.', keys: ['cancelled'])),
    ]);
  }

  Future<void> addExpenseByVoice(String desc, double amount) async {
    if (!canAny(permsFor('expense'))) return notAllowed(permsFor('expense'));
    if (Session.shift == null) return say('افتح وردية الأول.', keys: ['no_shift']);
    if (amount <= 0 || desc.isEmpty) return say('محتاج وصف المصروف والمبلغ. مثال: سجل مصروف كهربا 200', keys: ['not_understood']);
    say('هسجل مصروف $desc بمبلغ ${money(amount)}. أأكد؟', keys: ['adding'], tail: '$desc $amount', actions: [
      (
        'تأكيد',
        () async {
          final turn = lastTurn ?? AgentTurn('', '');
          final step = await AgentTools.call('add_expense', {'description': desc, 'amount': amount});
          turn.steps.add(step);
          say(step.result.say,
              keys: [step.result.ok ? 'ok' : 'not_understood'],
              tail: desc,
              actions: [('شفت أداة · التفاصيل', () => AgentInspectorSheet.show(context, turn))]);
        }
      ),
      ('إلغاء', () => say('تمام، لغيت.', keys: ['cancelled'])),
    ]);
  }

  Future<void> setCustomerByVoice(Map<String, Object?>? table, String name) async {
    if (!canAny(permsFor('customer'))) return notAllowed(permsFor('customer'));
    var t = table;
    t ??= await _tableById(lastTableId);
    if (t == null) return say('قول رقم الطاولة كمان. مثال: عميل ترابيزة 3 اسمه محمد', keys: ['not_understood']);
    final tb = t;
    await Db.update('tables_config', {'customer_name': name}, 'id=?', [tb['id']], rowId: '${tb['id']}');
    await Db.update('orders', {'customer_name': name}, 'table_id=?', [tb['id']]);
    lastTableId = '${tb['id']}';
    say('تمام، ${tb['name']} بقى باسم $name.', keys: ['ok'], tail: name);
  }

  Future<void> answerQuery(String q) async {
    final turn = lastTurn ?? AgentTurn('', '');
    final (tool, args, keys) = switch (q) {
      'sales' => ('sales_today', <String, dynamic>{}, ['sales_today']),
      'sales_y' => ('summary', {'day': 'yesterday'}, ['sales_today']),
      'drawer' => ('drawer_cash', <String, dynamic>{}, ['drawer_is']),
      'low' => ('low_stock', <String, dynamic>{}, ['low_intro']),
      'open' => ('open_tables', <String, dynamic>{}, ['open_intro']),
      'expenses' => ('expenses_today', <String, dynamic>{}, ['sales_today']),
      'salary' => ('salaries_today', <String, dynamic>{}, ['sales_today']),
      'top' => ('top_items', <String, dynamic>{}, ['open_intro']),
      'summary' => ('summary', {'day': 'today'}, ['sales_today']),
      'summary_y' => ('summary', {'day': 'yesterday'}, ['sales_today']),
      _ => ('sales_today', <String, dynamic>{}, ['sales_today']),
    };
    final step = await AgentTools.call(tool, args);
    turn.steps.add(step);
    say(step.result.say,
        keys: step.result.ok ? keys : ['not_understood'],
        actions: [('شفت أداة · التفاصيل', () => AgentInspectorSheet.show(context, turn))]);
  }

  @override
  Widget build(BuildContext c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
        child: Container(
          height: MediaQuery.of(c).size.height * 0.72,
          decoration: const BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF34261D), Color(0xFF1B120C)]),
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              border: Border(top: BorderSide(color: gold, width: 1.5))),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
              child: Row(children: [
                Container(padding: const EdgeInsets.all(8), decoration: const BoxDecoration(shape: BoxShape.circle, color: gold), child: const Icon(Icons.coffee_rounded, color: Color(0xFF241912))),
                const SizedBox(width: 10),
                const Expanded(child: Text('القهوجي', style: TextStyle(color: gold, fontSize: 20, fontWeight: FontWeight.bold))),
                if (offline)
                  Container(
                    margin: const EdgeInsets.only(right: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                        color: const Color(0xFF4A382B),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0x88D4AF37))),
                    child: const Text('أوفلاين · القواعد المحلية', style: TextStyle(fontSize: 10, color: Color(0xFFD4AF37))),
                  ),
                IconButton(
                    tooltip: 'الرد الصوتي',
                    icon: Icon(voiceReply ? Icons.volume_up : Icons.volume_off, color: voiceReply ? gold : Colors.white38),
                    onPressed: () {
                      setState(() => voiceReply = !voiceReply);
                      if (!voiceReply) Voice.stop();
                    }),
                IconButton(icon: const Icon(Icons.close, color: Colors.white70), onPressed: () => Navigator.pop(c)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(children: [
                Text('التعلم $learnPct%', style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
                const SizedBox(width: 8),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: learnPct / 100,
                      minHeight: 6,
                      backgroundColor: const Color(0x33D4AF37),
                      color: gold,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text('$learnPhrases جملة', style: const TextStyle(fontSize: 11, color: Colors.white54)),
              ]),
            ),
            const Divider(color: Color(0x44D4AF37), height: 1),
            Expanded(
              child: ListView(controller: scroll, padding: const EdgeInsets.all(12), children: [
                for (final m in msgs)
                  Align(
                    alignment: m.mine ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
                    child: Container(
                      constraints: BoxConstraints(maxWidth: MediaQuery.of(c).size.width * 0.78),
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: m.mine ? const Color(0xFF5A4030) : const Color(0xFF2E2118),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: m.mine ? Colors.transparent : const Color(0x55D4AF37)),
                      ),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(m.text, style: const TextStyle(fontSize: 14.5, height: 1.4)),
                        if (m.actions.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Wrap(spacing: 8, children: [
                              for (final a in m.actions)
                                a.$1 == 'تأكيد'
                                    ? FilledButton(
                                        style: FilledButton.styleFrom(
                                            backgroundColor: gold,
                                            foregroundColor: const Color(0xFF241912),
                                            padding: const EdgeInsets.symmetric(horizontal: 18)),
                                        onPressed: a.$2,
                                        child: Text(a.$1, style: const TextStyle(fontWeight: FontWeight.bold)))
                                    : OutlinedButton(
                                        style: OutlinedButton.styleFrom(
                                            foregroundColor: gold,
                                            side: const BorderSide(color: Color(0x88D4AF37)),
                                            padding: const EdgeInsets.symmetric(horizontal: 14)),
                                        onPressed: a.$2,
                                        child: Text(a.$1)),
                            ]),
                          ),
                      ]),
                    ),
                  ),
              ]),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                child: Row(children: [
                  Expanded(
                      child: TextField(
                    controller: input,
                    onSubmitted: (_) => send(),
                    decoration: InputDecoration(
                        hintText: listening ? 'بسمعك... $recSec ث' : 'اكتب طلبك هنا',
                        isDense: true,
                        prefixIcon: listening
                            ? Padding(
                                padding: const EdgeInsets.all(10),
                                child: Container(width: 10, height: 10, decoration: const BoxDecoration(color: Colors.redAccent, shape: BoxShape.circle)),
                              )
                            : null,
                        prefixIconConstraints: const BoxConstraints(minWidth: 30, minHeight: 30)),
                  )),
                  const SizedBox(width: 6),
                  IconButton.filled(
                      style: IconButton.styleFrom(backgroundColor: gold, foregroundColor: const Color(0xFF241912)),
                      onPressed: send,
                      icon: const Icon(Icons.send)),
                  const SizedBox(width: 4),
                  IconButton.filled(
                      style: IconButton.styleFrom(backgroundColor: listening ? Colors.redAccent : gold, foregroundColor: Colors.black),
                      onPressed: listen,
                      icon: Icon(listening ? Icons.stop : Icons.mic)),
                  if (aiReady) ...[
                    const SizedBox(width: 4),
                    IconButton.filled(
                        tooltip: 'ملاحظة صوتية',
                        style: IconButton.styleFrom(
                            backgroundColor: noteRec ? Colors.redAccent : const Color(0xFF4A382B),
                            foregroundColor: noteRec ? Colors.white : gold),
                        onPressed: toggleNote,
                        icon: Icon(noteRec ? Icons.stop_circle : Icons.graphic_eq)),
                  ],
                ]),
              ),
            ),
          ]),
        ),
      );
}
