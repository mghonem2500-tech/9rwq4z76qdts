import 'dart:convert';
import 'dart:io';

import 'agent_tools.dart';
import 'assistant_ai.dart' show AiConfig, googleError, resolveModel;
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
  LlmTurn(this.text, this.steps, [this.proposal]);
}

class _Round {
  final bool ok;
  final String text;
  final List<Map<String, dynamic>> calls;
  final List<Map<String, dynamic>> modelParts;
  _Round({this.ok = true, this.text = '', this.calls = const [], this.modelParts = const []});
  static _Round fail() => _Round(ok: false);
}

/// What the model sees about the app and about the person using it.
String agentSystemPrompt(String userName, List<String> perms) => '''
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
''';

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

/// One chat with the model: it keeps the conversation so "ضيف عليها كمان" lands on the
/// same table, and it owns the tool loop.
class AgentChat {
  AgentChat({this.maxRounds = 4});
  final int maxRounds;
  final List<Map<String, dynamic>> contents = [];
  final List<AgentStep> steps = [];
  AgentProposal? pending;
  List<Map<String, dynamic>> _pendingModel = const [];
  String? modelId;
  /// Last round failed because this key/model has no function calling (Gemma).
  bool debugNoTools = false;

  /// Set when the per-minute cap stopped a call, so the screen can say why.
  bool capped = false;

  /// Google's own words when a call failed, so the chat can show the real reason.
  String? lastError;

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

  /// Sends [text] (plus any audio parts) and streams the answer back through [onText].
  /// Returns null when the AI is off, offline, or the model/key cannot do this: the
  /// caller then keeps its own local rules.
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
    final id = await _model(cfg);
    if (id == null) {
      lastError = 'مفيش موديل متاح على المفتاح ده. جرّب Gemma 4 من إعدادات القهوجي.';
      return null;
    }
    contents.add({
      'role': 'user',
      'parts': [
        if (text.trim().isNotEmpty) {'text': text.trim()},
        ...parts,
      ],
    });
    return _loop(cfg, id, onText);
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
    final id = modelId;
    // The tool already ran: if the model is gone (net dropped, offline switched on)
    // the app still says what happened, in the tool's own words.
    if (id == null || !cfg.ready) return LlmTurn(step.result.say, List.of(steps));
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
    return _loop(cfg, id, onText);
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
  }

  Future<String?> _model(AiConfig cfg) async {
    if (modelId != null && modelId!.isNotEmpty) return modelId;
    var id = cfg.resolved.trim();
    if (id.isEmpty) {
      id = await resolveModel(cfg.key, cfg.family) ?? '';
      if (id.isEmpty) return null;
      cfg.resolved = id;
      try {
        await cfg.save();
      } catch (_) {}
    }
    modelId = id;
    return id;
  }

  Future<LlmTurn?> _loop(AiConfig cfg, String id, void Function(String)? onText) async {
    var round = 0;
    var said = '';
    while (round < maxRounds) {
      round++;
      final r = await _stream(cfg, id, onText);
      if (!r.ok) return null;
      if (r.text.isNotEmpty) said = r.text;
      if (r.calls.isEmpty) return LlmTurn(said.trim(), List.of(steps));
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

  Future<_Round> _stream(AiConfig cfg, String id, void Function(String)? onText) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$id:streamGenerateContent?alt=sse');
      final req = await client.postUrl(uri);
      req.headers
        ..set('x-goog-api-key', cfg.key.trim())
        ..set('content-type', 'application/json');
      req.add(utf8.encode(jsonEncode({
        'systemInstruction': {
          'parts': [
            {'text': agentSystemPrompt(Session.name, _perms())}
          ]
        },
        'tools': [
          {'functionDeclarations': toolDeclarations()}
        ],
        'contents': contents,
        'generationConfig': {'temperature': 0.2, 'maxOutputTokens': 500},
      })));
      final res = await req.close().timeout(const Duration(seconds: 45));
      if (res.statusCode >= 300) {
        final body = await res.transform(utf8.decoder).join().catchError((_) => '');
        // The reason Google gave, kept verbatim for the screen.
        lastError = googleError(body, res.statusCode);
        // A model id saved by an older build may no longer exist on this key: forget it
        // so the next turn resolves a fresh one instead of failing forever.
        if (res.statusCode == 404 || body.contains('not found') || body.contains('not supported')) {
          modelId = null;
          try {
            final fresh = await AiConfig.load();
            fresh.resolved = '';
            await fresh.save();
          } catch (_) {}
        }
        // Gemma and some keys have no function calling: the caller falls back to the
        // app's own rules, so nothing breaks, it just answers the old way.
        debugNoTools = res.statusCode == 400 && (body.contains('tool') || body.contains('function'));
        return _Round.fail();
      }
      final text = StringBuffer();
      final calls = <Map<String, dynamic>>[];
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
      final modelParts = <Map<String, dynamic>>[
        if (text.isNotEmpty) {'text': text.toString()},
        for (final c in calls)
          {
            'functionCall': {'name': c['name'], 'args': c['args']}
          },
      ];
      return _Round(text: text.toString(), calls: calls, modelParts: modelParts);
    } catch (_) {
      return _Round.fail();
    } finally {
      client.close();
    }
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
}
