import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'core.dart';

/// What القهوجي learns from the conversation, kept in the app's own database and fed back
/// as a glossary in later prompts. It never answers a sentence and never filters one: it
/// is context, so the model's answer always wins and a new sentence always beats an old
/// note.
///
/// Learning runs after the reply, on its own, with a short timeout. If it fails, nothing
/// happens and nothing is said.
class AgentMemory {
  /// Set by the app to a small model call that extracts extra facts. Left null in tests
  /// and whenever the AI is off: the heuristics below still work without it.
  static Future<List<String>> Function(String prompt)? extractor;

  static Future<void> ensure() => Db.d.execute('CREATE TABLE IF NOT EXISTS assistant_facts ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'kind TEXT NOT NULL, '
      'subject TEXT NOT NULL, '
      'text TEXT NOT NULL, '
      'source TEXT, '
      'created_at TEXT NOT NULL, '
      'updated_at TEXT NOT NULL, '
      'UNIQUE(kind, subject))');

  static Future<List<Map<String, Object?>>> all({int limit = 60}) async {
    await ensure();
    try {
      return await Db.q('SELECT * FROM assistant_facts ORDER BY updated_at DESC, id DESC LIMIT ?', [limit]);
    } catch (_) {
      return [];
    }
  }

  static Future<void> forget(int id) async {
    await ensure();
    try {
      await Db.d.delete('assistant_facts', where: 'id=?', whereArgs: [id]);
    } catch (_) {}
  }

  static Future<void> clear() async {
    await ensure();
    try {
      await Db.d.delete('assistant_facts');
    } catch (_) {}
  }

  /// One fact. A new statement about the same subject replaces the old one, so what he
  /// said last is always what the app remembers.
  static Future<void> record(String kind, String subject, String text, {String source = 'chat'}) async {
    final k = kind.trim();
    final sub = subject.trim();
    final t = text.trim();
    if (k.isEmpty || sub.isEmpty || t.isEmpty) return;
    await ensure();
    final now = ts(DateTime.now());
    try {
      await Db.d.rawInsert(
          'INSERT INTO assistant_facts (kind, subject, text, source, created_at, updated_at) VALUES (?,?,?,?,?,?) '
          'ON CONFLICT(kind, subject) DO UPDATE SET text=excluded.text, source=excluded.source, updated_at=excluded.updated_at',
          [k, sub, t, source, now, now]);
    } catch (_) {}
  }

  /// The lines that go into the prompt. Empty when nothing has been learned.
  static Future<String> glossary({int limit = 30}) async {
    final rows = await all(limit: limit);
    if (rows.isEmpty) return '';
    final lines = <String>[];
    for (final r in rows) {
      final text = '${r['text'] ?? ''}'.trim();
      if (text.isEmpty) continue;
      lines.add('- $text');
    }
    return lines.join('\n');
  }

  /// Reads one exchange and keeps what is worth keeping. Never throws, never blocks the
  /// reply, and gives up quickly.
  static Future<void> learnFrom(String said, String reply, {String source = 'chat'}) async {
    try {
      await _heuristics(said);
    } catch (_) {}
    final ex = extractor;
    if (ex == null) return;
    try {
      final prompt = 'اقرأ الجملة والرد ده من كاشير كافيه، واستخرج بس اللي يستاهل يتفتكر عن المستخدم: '
          'أسماء الأصناف زي ما بيقولها، تصحيحاته، أسماء العملاء، أي حقيقة عن الكافيه قالها بنفسه. '
          'ارجع كل حاجة في سطر بالشكل: kind|subject|text و kind واحدة من term أو name أو fact أو correction. '
          'لو مفيش حاجة تستاهل ارجع فاضي.\nجملته: $said\nالرد: $reply';
      final lines = await ex(prompt).timeout(const Duration(seconds: 6));
      for (final line in lines) {
        final parts = line.split('|');
        if (parts.length < 3) continue;
        await record(parts[0], parts[1], parts[2], source: source);
      }
    } catch (_) {}
  }

  /// The free part: corrections and "X يعني Y" need no model at all.
  static Future<void> _heuristics(String said) async {
    final s = said.trim();
    if (s.isEmpty) return;
    final term = RegExp(r'(.+?)\s+(?:يعني|يعنى|معناها|معناه)\s+(.+)').firstMatch(s);
    if (term != null) {
      final a = term.group(1)!.trim();
      final b = term.group(2)!.trim();
      if (a.isNotEmpty && b.isNotEmpty && a.length < 40 && b.length < 60) {
        await record('term', a, '$a = $b', source: 'قالها بنفسه');
      }
    }
    final name = RegExp(r'(?:اسمه|اسمها|اسم العميل|العميل اسمه|باسم)\s+([^\s،.]+(?:\s[^\s،.]+)?)').firstMatch(s);
    if (name != null) {
      final n = name.group(1)!.trim();
      if (n.isNotEmpty && n.length < 30) await record('name', 'customer', 'العميل اسمه $n', source: 'قالها بنفسه');
    }
    if (RegExp(r'^(لا|لأ|لاء|مش كده|غلط)\b').hasMatch(s)) {
      await record('correction', 'last', 'صحّح كلامي: $s', source: 'تصحيح');
    }
  }

  /// The model pass, used by the app: one small call, no tools, no streaming.
  static Future<List<String>> modelExtractor(String key, String modelId, String prompt) async {
    final text = await simpleText(key, modelId, prompt);
    return [
      for (final line in text.split('\n'))
        if (line.contains('|')) line.trim(),
    ];
  }
}

/// A tiny non-streaming call used only for background learning. Returns '' on any failure.
Future<String> simpleText(String key, String modelId, String prompt) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  try {
    final req = await client.postUrl(
        Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$modelId:generateContent'));
    req.headers
      ..set('x-goog-api-key', key.trim())
      ..set('content-type', 'application/json');
    req.add(utf8.encode(jsonEncode({
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': prompt}
          ]
        }
      ],
      'generationConfig': {'temperature': 0, 'maxOutputTokens': 160},
    })));
    final res = await req.close().timeout(const Duration(seconds: 6));
    if (res.statusCode >= 300) {
      await res.drain().catchError((_) {});
      return '';
    }
    final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 6));
    final j = jsonDecode(body);
    final cands = j['candidates'];
    if (cands is! List || cands.isEmpty) return '';
    final parts = cands.first['content']?['parts'];
    if (parts is! List) return '';
    final out = StringBuffer();
    for (final p in parts) {
      if (p is Map && p['text'] is String) out.write('${p['text']}');
    }
    return out.toString();
  } catch (_) {
    return '';
  } finally {
    client.close();
  }
}
