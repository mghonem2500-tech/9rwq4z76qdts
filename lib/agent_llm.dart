import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'agent_memory.dart';
import 'agent_tools.dart';
import 'assistant_ai.dart'
    show AgentFail, AiConfig, cafeWords, classifyFailure, failureMessage, googleError, keyLabelFor, modelCandidates;
import 'core.dart';
import 'home.dart' show Prefs;
import 'main.dart' show can;

/// A tool the model asked for that changes data. It is never run on the model's word:
/// the sheet shows what will happen and waits for the user's تأكيد.
class AgentProposal {
  final String tool;
  final String label;
  final Map<String, dynamic> args;
  final String line; // one sentence for the card
  const AgentProposal(this.tool, this.label, this.args, this.line);
}

/// One turn of the model: the sentence it streamed, every tool that ran, and the
/// proposal still waiting for a yes.
class LlmTurn {
  final String text;
  final List<AgentStep> steps;
  final AgentProposal? proposal;

  /// Set only when the answer came from the model he did not pick, so the chat can say
  /// so in one line. Null when the chosen model answered.
  final String? answeredBy;
  LlmTurn(this.text, this.steps, [this.proposal, this.answeredBy]);
}

/// One streamed round of the model: the text so far, the tool calls it asked for, and the
/// exact model turn to echo back with the tool results.
class AgentRound {
  final bool ok;
  final String text;
  final List<Map<String, dynamic>> calls;
  final List<Map<String, dynamic>> modelParts;
  AgentRound({this.ok = true, this.text = '', this.calls = const [], this.modelParts = const []});
  static AgentRound fail() => AgentRound(ok: false);
}

/// Sends one round and streams the text. Injectable so the failover can be tested
/// without a network.
typedef AgentStreamer = Future<AgentRound> Function(String key, String modelId, void Function(String soFar)? onText);


/// What kind of message this is, decided before any tool is offered.
enum AgentIntent { action, ambiguous, chat }

const _ambiguousWords = {
  'جاهز', 'تمام', 'اوك', 'اوكي', 'أوكي', 'ماشي', 'حاضر', 'نعم', 'ايوه', 'أيوه', 'يلا', 'خلاص', 'بس', 'طب',
};

String _normA(String s) {
  var t = s.toLowerCase();
  t = t.replaceAll(RegExp(r'[\u064B-\u0652\u0640]'), '');
  t = t.replaceAll('أ', 'ا').replaceAll('إ', 'ا').replaceAll('آ', 'ا').replaceAll('ة', 'ه').replaceAll('ى', 'ي');
  const ar = '٠١٢٣٤٥٦٧٨٩';
  for (var i = 0; i < 10; i++) {
    t = t.replaceAll(ar[i], '$i');
  }
  return t.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// A cafe action is something about a table, an order, a bill, a shift, stock, money or a
/// report. Everything else is talk: it gets an answer, never an action.
AgentIntent classifyIntent(String raw) {
  final t = _normA(raw);
  if (t.isEmpty) return AgentIntent.ambiguous;
  final words = t.split(' ').where((w) => w.isNotEmpty).toList();
  if (words.length <= 1 && _ambiguousWords.contains(words.isEmpty ? '' : words.first)) {
    return AgentIntent.ambiguous;
  }
  for (final w in cafeWords) {
    if (t.contains(_normA(w))) return AgentIntent.action;
  }
  final verb = RegExp(r'(ضيف|زود|شيل|امسح|الغي|احذف|اقفل|افتح|حط|غير|عدل|ظبط|سجل|اصرف|ادفع|صرف|احسب|اعمل|ابعت|ارسل|علق|فك|ابدأ)');
  if (verb.hasMatch(t)) return AgentIntent.action;
  if (RegExp(r'\d').hasMatch(t)) return AgentIntent.action;
  return AgentIntent.chat;
}

/// What the model is told about the message, so talk stays talk.
String intentNote(AgentIntent i) {
  switch (i) {
    case AgentIntent.chat:
      return 'الرسالة دي مش شغل كاشير: رد رد قصير طبيعي وودود بالمصري، ومتنفذش أي عملية ومتستدعيش أي أداة.';
    case AgentIntent.ambiguous:
      return 'دي كلمة واحدة مش واضحة: اسأله سؤال واحد قصير توضح هو عايز إيه بالظبط، ومتنفذش أي حاجة.';
    case AgentIntent.action:
      return '';
  }
}

/// What the model sees about the app and about the person using it.
String agentSystemPrompt(String userName, List<String> perms, {String glossary = ''}) {
  final g = glossary.trim();
  final extra = g.isEmpty
      ? ''
      : '\nحاجات اتعلمتها من كلامه قبل كده (خلفية تساعده، مش قاعدة تمنع أي رد):\n$g\n'
          'لو كلامه الجديد يخالف أي حاجة منها، كلامه الجديد هو الصح وحدّث اللي اتعلمته.\n';
  return '''
أنت «القهوجي»، مساعد الكاشير جوه تطبيق كافيه فلوتر. بتكلم صاحب الكاشير بالمصري العامي،
جمل قصيرة، من غير شرح ولا مقدمات ولا إيموجي.
شغلك: الطاولات والطلبات والمنيو والمخزون والوردية والمصاريف والرواتب والتقارير بس.
أي حاجة برة الكاشير (الطقس، الكورة، الأخبار، دردشة عامة، كود، ترجمة) ارفضها في سطر واحد.
قواعد لازم تتبعها:
1. استخدم الأدوات (tools) عشان تعرف أي رقم أو تعمل أي عملية. ممنوع تخترع طاولة أو صنف أو
   موظف أو مبلغ. لو الأداة رجعت إن الحاجة مش موجودة، قول كده للمستخدم ومتعملش حاجة.
2. لو الأداة محتاجة تأكيد، التطبيق هو اللي هيسأل المستخدم. انت متقولش "أأكد؟" بنفسك،
   بس اشرح في سطر واحد هتعمل إيه.
3. متوعدش بحاجة مش في أدواتك. مفيش عندك تحويل طاولة لطاولة تانية ولا حجز ولا فواتير.
4. اللي مش من صلاحيات المستخدم (المذكورة تحت) قوله إن المدير لازم يفعّلها له، ومتحاولش.
5. الأرقام بالجنيه المصري زي ما التطبيق بيعرضها.
مستخدم التطبيق: $userName.
صلاحياته: ${perms.isEmpty ? 'مفيش' : perms.join('، ')}.
النهاردة: ${bizDate()}.
$extra''';
}


/// The tools as Gemini function declarations.
List<Map<String, dynamic>> toolDeclarations() => [
      for (final t in AgentTools.all)
        {
          'name': t.name,
          'description': t.description,
          if (t.params.isNotEmpty)
            'parameters': {
              'type': 'OBJECT',
              'properties': {
                for (final e in t.params.entries) e.key: _prop(e.value),
              },
              'required': t.params.keys.toList(),
            },
        },
    ];

/// Tools whose family the sentence is likely to need, plus the ones every sentence may
/// touch. Falls back to the full list when nothing matches, so a tool is never lost.
List<Map<String, dynamic>> toolsForSentence(String sentence) {
  final all = toolDeclarations();
  final t = sentence.toLowerCase();
  if (t.trim().isEmpty) return all;
  const always = {
    'list_tables',
    'open_tables',
    'open_table',
    'add_items',
    'close_table',
    'set_customer',
    'sales_today',
    'summary',
    'drawer_cash',
    'low_stock',
    'shift_summary',
  };
  final picked = <String>{...always};
  var familyHit = false;
  void add(String family, List<String> words) {
    for (final w in words) {
      if (t.contains(w)) {
        familyHit = true;
        for (final tool in AgentTools.all) {
          if (tool.name.startsWith(family)) picked.add(tool.name);
        }
        return;
      }
    }
  }

  add('pay_supplier', ['مورد', 'موردين']);
  add('new_purchase_invoice', ['مورد', 'فاتوره', 'فاتورة', 'مشتريات']);
  add('supplier', ['مورد', 'موردين', 'عليه باقي', 'كشف']);
  add('unpaid_invoices', ['فاتوره', 'فاتورة', 'باقي', 'مشتريات']);
  add('purchase_orders', ['امر شراء', 'أمر شراء', 'مشتريات']);
  add('treasury', ['خزنه', 'خزنة', 'مصروف ادار', 'خزينة']);
  add('list_users', ['مستخدم', 'مستخدمين', 'صلاحي', 'صلاحية']);
  add('set_permission', ['صلاحي', 'صلاحية']);
  add('list_user_permissions', ['صلاحي', 'صلاحية']);
  add('add_customer', ['عميل', 'عملاء', 'زبون']);
  add('list_customers', ['عميل', 'عملاء', 'زبون']);
  add('add_product', ['صنف جديد', 'منيو', 'منتجات', 'ضيف صنف']);
  add('edit_price', ['سعر', 'اسعار', 'أسعار', 'غير السعر']);
  add('list_products', ['منيو', 'منتجات', 'الاسعار', 'الأسعار']);
  add('set_stock', ['جرد', 'مخزون', 'خامات']);
  add('adjust_stock', ['مخزون', 'خامات', 'زود', 'نقص']);
  add('stock_of', ['رصيد', 'مخزون', 'خامه', 'خامة']);
  add('stock_levels', ['مخزون', 'خامات', 'ارصده', 'أرصدة']);
  add('staff_consumption', ['استهلاك', 'موظف', 'موظفين']);
  add('sales_return', ['مرتجع', 'رجعت', 'ارجاع', 'إرجاع']);
  add('mark_prepared', ['مطبخ', 'خلص', 'جهز']);
  add('kitchen_pending', ['مطبخ', 'اوردرات', 'طلبات المطبخ']);
  add('start_rental', ['ايجار', 'إيجار', 'شيشه', 'بلايستيشن']);
  add('open_rentals', ['ايجار', 'إيجار']);
  add('set_shop_name', ['اسم الكافيه', 'اسم الكافي']);
  add('set_tax', ['ضريبه', 'ضريبة']);
  add('set_receipt_footer', ['فاتوره', 'فاتورة', 'تذييل']);
  add('activity_today', ['سجل', 'حركات', 'مين عمل']);
  add('check_update', ['تحديث', 'اصدار', 'إصدار']);
  add('pay_salary', ['راتب', 'رواتب', 'مرتب']);
  add('salaries_today', ['راتب', 'رواتب', 'مرتب']);
  add('add_expense', ['مصروف', 'مصاريف']);
  add('expenses_list', ['مصروف', 'مصاريف']);
  add('expenses_today', ['مصروف', 'مصاريف']);
  add('sales_by_day', ['مبيعات', 'ايام', 'أيام']);
  add('payment_split', ['كاش', 'فيزا', 'كارت', 'مبيعات']);
  add('top_items', ['اكتر', 'أكتر', 'مبيع']);
  add('remove_item', ['شيل', 'امسح', 'الغي', 'احذف']);
  add('open_shift', ['افتح ورديه', 'افتح وردية', 'ورديه جديدة']);
  add('close_shift', ['اقفل ورديه', 'اقفل وردية', 'تقفيل']);
  final out = [for (final d in all) if (picked.contains(d['name'])) d];
  // Nothing recognised: send everything rather than hide a tool it may need.
  return familyHit ? out : all;
}

Map<String, dynamic> _prop(String kind) {
  switch (kind) {
    case 'number':
      return {'type': 'NUMBER'};
    case 'items':
      return {
        'type': 'ARRAY',
        'items': {
          'type': 'OBJECT',
          'properties': {
            'item': {'type': 'STRING', 'description': 'اسم الصنف من المنيو بالظبط'},
            'qty': {'type': 'NUMBER'},
          },
          'required': ['item', 'qty'],
        },
      };
    case 'table':
      return {'type': 'STRING', 'description': 'رقم الطاولة أو اسمها زي ما المستخدم قاله'};
    default:
      return {'type': 'STRING'};
  }
}

/// Streaming may split one call's arguments over several chunks: merge them.
Map<String, dynamic> mergeArgs(Map a, Map b) {
  final out = <String, dynamic>{};
  for (final k in a.keys) {
    out['$k'] = a[k];
  }
  for (final k in b.keys) {
    final old = out['$k'];
    final now = b[k];
    if (old is Map && now is Map) {
      out['$k'] = mergeArgs(old, now);
    } else if (old is List && now is List && now.length < old.length) {
      continue;
    } else if (now == null) {
      continue;
    } else if (now is String && now.isEmpty && old != null) {
      continue;
    } else {
      out['$k'] = now;
    }
  }
  return out;
}

/// True when Google refused because the day's quota is gone, not because the key is bad.
bool isQuotaFailure(String why) {
  final w = why.toLowerCase();
  return w.contains('429') ||
      w.contains('resource_exhausted') ||
      w.contains('resource exhausted') ||
      w.contains('quota') ||
      w.contains('rate limit');
}

/// One chat with the model: it keeps the conversation so "ضيف عليها كمان" lands on the
/// same table, owns the tool loop, and fails over to the other model when the chosen one
/// is down or out of quota.
class AgentChat {
  AgentChat({this.maxRounds = 4, AgentStreamer? streamer}) : _custom = streamer;

  final int maxRounds;
  final AgentStreamer? _custom;

  Future<AgentRound> _send(String key, String id, void Function(String soFar)? onText) =>
      (_custom ?? _httpStream)(key, id, onText);
  final List<Map<String, dynamic>> contents = [];
  final List<AgentStep> steps = [];
  AgentProposal? pending;
  List<Map<String, dynamic>> _pendingModel = const [];

  /// The model that is actually answering this conversation.
  String activeFamily = '';

  /// Set when the per-minute cap stopped a call, so the screen can say why.
  bool capped = false;

  /// Google's own words when a call failed, so the chat can show the real reason.
  String? lastError;

  /// What the last turn actually cost, so the inspector can show real numbers.
  int lastTtftMs = 0;
  int lastTotalMs = 0;
  String lastModel = '';
  int lastToolCount = 0;
  String glossary = '';
  AgentIntent intent = AgentIntent.action;
  bool toolsEnabled = true;

  /// At most 20 model calls a minute: a stuck loop or a child tapping send cannot burn
  /// the key's free tier. Past that the app answers with its own local rules.
  static final List<DateTime> _calls = [];
  static const int capPerMinute = 20;

  static bool takeCall() {
    final now = DateTime.now();
    _calls.removeWhere((t) => now.difference(t).inSeconds > 60);
    if (_calls.length >= capPerMinute) return false;
    _calls.add(now);
    return true;
  }

  static String labelOf(String family) => family == 'gemma4' ? 'Gemma 4' : 'Gemini Flash';

  static String otherFamily(String f) => f == 'gemma4' ? 'gemini_flash' : 'gemma4';

  /// A model that failed is left alone for a while: until the next UTC day when the quota
  /// is gone, a few minutes for a transient error.
  static bool resting(AiConfig cfg, String family) {
    final until = '${cfg.statusFor(family)['rest_until'] ?? ''}';
    if (until.isEmpty) return false;
    final t = DateTime.tryParse(until);
    return t != null && t.isAfter(DateTime.now().toUtc());
  }

  /// Sends [text] (plus any audio parts) and streams the answer back through [onText].
  /// Returns null when the AI is off, offline, capped, or every model failed: the caller
  /// then keeps its own local rules.
  Future<LlmTurn?> ask(String text, {List<Map<String, Object?>> parts = const [], void Function(String soFar)? onText}) async {
    final cfg = await AiConfig.load();
    if (!cfg.ready || Prefs.offline.value) return null;
    // A new sentence while a card is still open means the user moved on: the card's
    // action is recorded as cancelled so the model's history stays honest.
    if (pending != null) cancel();
    if (!takeCall()) {
      capped = true;
      return null;
    }
    capped = false;
    lastError = null;
    try {
      glossary = await AgentMemory.glossary();
    } catch (_) {
      glossary = '';
    }
    // Classified before anything is offered: talk never gets a tool schema.
    intent = classifyIntent(text);
    toolsEnabled = intent == AgentIntent.action;
    contents.add({
      'role': 'user',
      'parts': [
        if (text.trim().isNotEmpty) {'text': text.trim()},
        ...parts,
      ],
    });
    return _try(cfg, onText);
  }

  /// The user pressed تأكيد: run the tool the model proposed, tell the model the result,
  /// and let it phrase the confirmation.
  Future<LlmTurn?> confirm({void Function(String soFar)? onText}) async {
    final p = pending;
    if (p == null) return null;
    pending = null;
    final step = await AgentTools.call(p.tool, p.args);
    steps.add(step);
    if (!takeCall()) {
      capped = true;
      return LlmTurn(step.result.say, List.of(steps));
    }
    final cfg = await AiConfig.load();
    // The tool already ran: if the model is gone (net dropped, offline switched on)
    // the app still says what happened, in the tool's own words.
    if (!cfg.ready) return LlmTurn(step.result.say, List.of(steps));
    contents.add({'role': 'model', 'parts': _pendingModel});
    contents.add({
      'role': 'user',
      'parts': [
        {
          'functionResponse': {
            'name': p.tool,
            'response': {'result': step.result.say, 'ok': step.result.ok},
          }
        }
      ]
    });
    _pendingModel = const [];
    final turn = await _try(cfg, onText, prefer: activeFamily.isEmpty ? null : activeFamily);
    return turn ?? LlmTurn(step.result.say, List.of(steps));
  }

  /// The user said لا: the proposal is dropped and the model is told, so the next turn
  /// does not think the action happened.
  void cancel() {
    final p = pending;
    pending = null;
    if (p == null) return;
    contents.add({'role': 'model', 'parts': _pendingModel});
    contents.add({
      'role': 'user',
      'parts': [
        {
          'functionResponse': {
            'name': p.tool,
            'response': {'result': 'المستخدم لغى العملية، محصلش أي حاجة.', 'ok': false},
          }
        }
      ]
    });
    _pendingModel = const [];
  }

  void clear() {
    contents.clear();
    steps.clear();
    pending = null;
    _pendingModel = const [];
    activeFamily = '';
  }

  /// The chosen model first, then the other one. A resting model is skipped so a sentence
  /// never waits on a model known to be down.
  Future<LlmTurn?> _try(AiConfig cfg, void Function(String soFar)? onText, {String? prefer}) async {
    final chosen = prefer ?? cfg.family;
    final order = <String>[chosen, otherFamily(chosen)];
    String? firstError;
    final started = DateTime.now();
    lastTtftMs = 0;
    lastModel = '';
    for (final fam in order) {
      if (cfg.keyFor(fam).trim().isEmpty) continue;
      if (resting(cfg, fam)) continue;
      // The saved id first, then the ids this build knows. No list call: a 404 from Google
      // is what moves to the next id, inside the same model.
      final saved = cfg.resolvedFor(fam);
      // The key this model actually uses, then the other stored key: a section's own key
      // can be stale while the shared one still works, and that must not read as a bad key.
      final own = (cfg.sectionKeys[fam] ?? '').trim();
      final shared = cfg.key.trim();
      final keys = <String>[own.isNotEmpty ? own : shared];
      if (shared.isNotEmpty && !keys.contains(shared)) keys.add(shared);
      var spoke = false;
      LlmTurn? turn;
      var usedId = '';
      for (final k in keys) {
        for (final id in modelCandidates(fam, saved)) {
          usedId = id;
          turn = await _loop(cfg, fam, id, (soFar) {
            if (!spoke) lastTtftMs = DateTime.now().difference(started).inMilliseconds;
            spoke = true;
            onText?.call(soFar);
          }, keyOverride: k);
          // A busy model (503 / high demand) is worth one more try before giving up on it.
          if (turn == null && !spoke && classifyFailure(lastError ?? '') == AgentFail.busy) {
            await Future<void>.delayed(const Duration(milliseconds: 900));
            turn = await _loop(cfg, fam, id, (soFar) {
              if (!spoke) lastTtftMs = DateTime.now().difference(started).inMilliseconds;
              spoke = true;
              onText?.call(soFar);
            }, keyOverride: k);
          }
          if (turn != null) break;
          if (spoke) break; // half the sentence is on screen: no second id, no second model
          if (classifyFailure(lastError ?? '') != AgentFail.notFound) break;
        }
        if (turn != null) break;
        if (spoke) break;
        // Only a refused key is worth the other stored key; anything else moves on to the
        // other model instead of hammering Google with the same call.
        if (classifyFailure(lastError ?? '') != AgentFail.auth) break;
      }
      if (turn != null) {
        if (usedId.isNotEmpty && usedId != saved.trim()) {
          try {
            await cfg.saveSection(fam, model: usedId);
          } catch (_) {}
        }
        activeFamily = fam;
        lastModel = labelOf(fam);
        lastTotalMs = DateTime.now().difference(started).inMilliseconds;
        return fam == chosen ? turn : LlmTurn(turn.text, turn.steps, turn.proposal, labelOf(fam));
      }
      // The model failed. If it had already started writing, the sentence is half on
      // screen and a second model would talk over it: stop here and say why.
      if (classifyFailure(lastError ?? '') == AgentFail.auth) {
        // Say which key was refused: two sections can hold two different keys.
        lastError = '${lastError ?? ''}\nالمفتاح: ${keyLabelFor(cfg, fam)}';
      }
      await markFailed(cfg, fam, lastError ?? 'فشل الاتصال');
      firstError ??= lastError;
      if (spoke) break;
    }
    lastError = firstError ?? lastError;
    return null;
  }

  /// The HTTP status inside Google's message, when there is one.
  static int? statusIn(String why) {
    final m = RegExp(r'HTTP (\d{3})').firstMatch(why);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// Records the failure on that model only: the reason and how long it sits out.
  /// A quota failure rests until the next UTC day, a server or network failure a few
  /// minutes. A 4xx that is not a quota problem does not rest at all: a wrong key or a
  /// model that is gone is fixed by him in a minute, and the app must not sit out.
  Future<void> markFailed(AiConfig cfg, String family, String why) async {
    final now = DateTime.now().toUtc();
    final kind = classifyFailure(why);
    final quota = kind == AgentFail.quota;
    // busy / no-network are temporary; a wrong key or a missing model is fixed by him in a
    // minute, so those do not sit out at all.
    final rest = quota || kind == AgentFail.busy || kind == AgentFail.network || kind == AgentFail.other;
    final until = quota
        ? DateTime.utc(now.year, now.month, now.day).add(const Duration(days: 1))
        : now.add(const Duration(minutes: 5));
    try {
      await cfg.saveSection(family, model: '', status: {
        'ok': false,
        'model': '',
        'at': '${two(now.toLocal().day)}/${two(now.toLocal().month)} ${two(now.toLocal().hour)}:${two(now.toLocal().minute)}',
        'msg': why,
        'reason': kind.name,
        'rest_until': rest ? until.toIso8601String() : '',
      });
    } catch (_) {}
  }

  /// The sentence we are answering, for picking the tools it needs.
  String _lastUserText() {
    for (var i = contents.length - 1; i >= 0; i--) {
      final c = contents[i];
      if (c['role'] != 'user') continue;
      final parts = c['parts'];
      if (parts is! List) continue;
      for (final p in parts) {
        if (p is Map && p['text'] is String && '${p['text']}'.trim().isNotEmpty) return '${p['text']}';
      }
    }
    return '';
  }

  /// Only the recent turns go back to the model: the tool loop needs the last few, not
  /// the whole shift's chat. The local copy stays complete for the inspector.
  List<Map<String, dynamic>> recentContents() {
    const keep = 8;
    if (contents.length <= keep) return contents;
    final tail = contents.sublist(contents.length - keep);
    // never start a request with a tool result whose call is missing
    final first = tail.first;
    final parts = first['parts'];
    final isToolResult = parts is List && parts.isNotEmpty && parts.first is Map && (parts.first as Map).containsKey('functionResponse');
    return isToolResult ? contents.sublist(contents.length - keep + 1) : tail;
  }

  Future<LlmTurn?> _loop(AiConfig cfg, String family, String id, void Function(String)? onText, {String? keyOverride}) async {
    var round = 0;
    var said = '';
    final key = (keyOverride ?? cfg.keyFor(family));
    while (round < maxRounds) {
      round++;
      final r = await _send(key, id, onText);
      if (!r.ok) return null;
      if (r.text.isNotEmpty) said = r.text;
      if (r.calls.isEmpty || !toolsEnabled) return LlmTurn(said.trim(), List.of(steps));
      // A tool that changes data waits for the user, always.
      AgentTool? confirmable;
      Map<String, dynamic>? confirmArgs;
      for (final c in r.calls) {
        final tool = AgentTools.byName('${c['name']}');
        if (tool == null) continue;
        if (tool.needsConfirm) {
          confirmable = tool;
          confirmArgs = Map<String, dynamic>.from(c['args'] as Map);
          break;
        }
      }
      if (confirmable != null && confirmArgs != null) {
        pending = AgentProposal(confirmable.name, confirmable.label, confirmArgs, _describeCall(confirmable, confirmArgs));
        _pendingModel = r.modelParts;
        return LlmTurn(said.trim(), List.of(steps), pending);
      }
      // Read-only tools run straight away and their answers go back to the model.
      contents.add({'role': 'model', 'parts': r.modelParts});
      final responses = <Map<String, dynamic>>[];
      for (final c in r.calls) {
        final step = await AgentTools.call('${c['name']}', Map<String, dynamic>.from(c['args'] as Map));
        steps.add(step);
        responses.add({
          'functionResponse': {
            'name': step.tool,
            'response': {'result': step.result.say, 'ok': step.result.ok},
          }
        });
      }
      contents.add({'role': 'user', 'parts': responses});
    }
    return LlmTurn(said.trim(), List.of(steps));
  }

  static bool _isModelGone(String? why) {
    final w = (why ?? '').toLowerCase();
    return w.contains('not found') || w.contains('not supported') || w.contains('404');
  }

  String _describeCall(AgentTool t, Map<String, dynamic> args) {
    final bits = <String>[];
    for (final e in args.entries) {
      if (e.value == null) continue;
      if (e.key == 'lines' && e.value is List) {
        final lines = [for (final l in (e.value as List)) '${(l as Map)['qty']} ${l['item']}'].join(' + ');
        bits.add(lines);
      } else {
        bits.add('${e.value}');
      }
    }
    return '${t.label}: ${bits.join(' · ')}';
  }

  List<String> _perms() {
    final out = <String>[];
    for (final t in AgentTools.all) {
      for (final p in t.permissions) {
        if (can(p) && !out.contains(p)) out.add(p);
      }
    }
    return out;
  }

  /// The HTTP round: SSE streaming so the words land as the model writes them.
  Future<AgentRound> _httpStream(String key, String id, void Function(String soFar)? onText) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    var timedOut = false;
    try {
      final uri = Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$id:streamGenerateContent?alt=sse');
      final req = await client.postUrl(uri);
      req.headers
        ..set('x-goog-api-key', key.trim())
        ..set('content-type', 'application/json');
      final tools = toolsEnabled ? toolsForSentence(_lastUserText()) : <Map<String, dynamic>>[];
      lastToolCount = tools.length;
      req.add(utf8.encode(jsonEncode({
        'systemInstruction': {
          'parts': [
            {'text': '${agentSystemPrompt(Session.name, _perms(), glossary: glossary)}\n${intentNote(intent)}'}
          ]
        },
        if (tools.isNotEmpty)
          'tools': [
            {'functionDeclarations': tools}
          ],
        'contents': recentContents(),
        'generationConfig': {'temperature': 0.2, 'maxOutputTokens': 300},
      })));
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode >= 300) {
        final body = await res.transform(utf8.decoder).join().catchError((_) => '');
        lastError = googleError(body, res.statusCode);
        return AgentRound.fail();
      }
      final text = StringBuffer();
      final calls = <Map<String, dynamic>>[];
      var firstWord = false;
      Timer? watchdog;
      void handle(String line) {
        if (!line.startsWith('data:')) return;
        final payload = line.substring(5).trim();
        if (payload.isEmpty || payload == '[DONE]') return;
        Map<String, dynamic> j;
        try {
          j = jsonDecode(payload) as Map<String, dynamic>;
        } catch (_) {
          return;
        }
        final cands = j['candidates'];
        if (cands is! List || cands.isEmpty) return;
        final first = cands.first;
        if (first is! Map) return;
        final content = first['content'];
        if (content is! Map) return;
        final parts = content['parts'];
        if (parts is! List) return;
        for (final p in parts) {
          if (p is! Map) continue;
          final t = p['text'];
          if (t is String && t.isNotEmpty) {
            if (!firstWord) {
              firstWord = true;
              watchdog?.cancel();
            }
            text.write(t);
            onText?.call(text.toString());
          }
          final fc = p['functionCall'];
          if (fc is Map) {
            final name = '${fc['name']}';
            if (name.isEmpty) continue;
            final raw = fc['args'];
            final args = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
            final at = calls.indexWhere((c) => c['name'] == name);
            if (at < 0) {
              calls.add({'name': name, 'args': args});
            } else {
              calls[at]['args'] = mergeArgs(calls[at]['args'] as Map, args);
            }
          }
        }
      }

      // No first token in nine seconds is a failure, not something to keep waiting on.
      watchdog = Timer(const Duration(seconds: 9), () {
        if (!firstWord) {
          timedOut = true;
          try {
            client.close(force: true);
          } catch (_) {}
        }
      });
      var rest = '';
      await for (final chunk in res.transform(utf8.decoder)) {
        rest += chunk;
        var at = rest.indexOf('\n');
        while (at >= 0) {
          handle(rest.substring(0, at).trimRight());
          rest = rest.substring(at + 1);
          at = rest.indexOf('\n');
        }
      }
      if (rest.trim().isNotEmpty) handle(rest.trimRight());
      watchdog?.cancel();
      if (!firstWord && calls.isEmpty) {
        lastError = 'الموديل اتأخر في الرد (أكتر من ٩ ثواني). جرّب تاني.';
        return AgentRound.fail();
      }
      final modelParts = <Map<String, dynamic>>[
        if (text.isNotEmpty) {'text': text.toString()},
        for (final c in calls)
          {
            'functionCall': {'name': c['name'], 'args': c['args']}
          },
      ];
      return AgentRound(text: text.toString(), calls: calls, modelParts: modelParts);
    } catch (_) {
      lastError = timedOut
          ? 'الموديل اتأخر في الرد (أكتر من ٩ ثواني). جرّب تاني.'
          : 'مش قادر أوصل بجوجل. اتأكد من النت.';
      return AgentRound.fail();
    } finally {
      client.close();
    }
  }

}
