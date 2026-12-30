import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:url_launcher/url_launcher.dart';
import 'core.dart';
import 'extras.dart';
import 'home.dart';
import 'pages3.dart';

// ================= Voice: recorded Egyptian clips + phone TTS fallback =================
class Voice {
  static AudioPlayer? _pl;
  static bool disabled = false; // set true in headless tests (no audio plugin)
  static AudioPlayer? get _player {
    if (disabled) return null;
    try {
      return _pl ??= AudioPlayer();
    } catch (_) {
      disabled = true;
      return null;
    }
  }
  static final _tts = FlutterTts();
  static Set<String>? _clips;
  static String _loadedVoice = '';
  static bool ttsReady = false;

  /// Voice id in use: 'tts' (phone voice) or a folder under assets/voices/.
  static Future<String> voiceId() async => await getSetting('voice_id', 'male_waiter');

  /// Voice folders shipped in the app, discovered from the asset manifest.
  static Future<List<String>> voices() async {
    try {
      final m = await AssetManifest.loadFromAssetBundle(rootBundle);
      final out = <String>{};
      for (final a in m.listAssets()) {
        final p = a.split('/');
        if (p.length == 4 && p[1] == 'voices' && a.endsWith('.mp3')) out.add(p[2]);
      }
      final l = out.toList()..sort();
      return l;
    } catch (_) {
      return const [];
    }
  }

  static Future<Set<String>> clips() async {
    final id = await voiceId();
    if (_clips != null && _loadedVoice == id) return _clips!;
    _loadedVoice = id;
    if (id == 'tts') return _clips = {};
    try {
      final m = await AssetManifest.loadFromAssetBundle(rootBundle);
      final pre = 'assets/voices/$id/';
      _clips = {
        for (final a in m.listAssets())
          if (a.startsWith(pre) && a.endsWith('.mp3')) a.substring(pre.length).replaceAll('.mp3', '')
      };
    } catch (_) {
      _clips = {};
    }
    return _clips!;
  }

  static String get assetPrefix => 'voices/$_loadedVoice/';

  static void resetClips() {
    _clips = null;
    _loadedVoice = '';
  }

  static List<String> numberKeys(int n) {
    const direct = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 500, 1000};
    if (direct.contains(n)) return ['n$n'];
    if (n > 20 && n < 100) {
      return ['n${n ~/ 10 * 10}', 'and', 'n${n % 10}'];
    }
    return [];
  }

  static Future<void> stop() async {
    try {
      await _player?.stop();
      if (!disabled) await _tts.stop();
    } catch (_) {}
  }

  static Future<void> _tts_(String t) async {
    if (disabled) return;
    try {
      if (!ttsReady) {
        await _tts.setLanguage('ar-EG');
        await _tts.setSpeechRate(0.5);
        await _tts.setPitch(1.0);
        // Wait for the phone voice to finish instead of guessing a delay afterwards.
        await _tts.awaitSpeakCompletion(true);
        ttsReady = true;
      }
      await _tts.speak(t);
    } catch (_) {}
  }

  /// Plays recorded [keys] in order. [tail] (dynamic names) and any missing clip use phone TTS.
  /// Returns true when recorded clips were used.
  static Future<bool> say(String fallbackText, {List<String> keys = const [], String tail = '', List<String> after = const []}) async {
    if (disabled) return false;
    await stop();
    final pl = _player;
    if (pl == null) return false;
    final have = await clips();
    if (keys.isEmpty || !keys.every(have.contains) || !after.every(have.contains)) {
      await _tts_(fallbackText);
      return false;
    }
    try {
      for (final k in keys) {
        final done = Completer<void>();
        final sub = pl.onPlayerComplete.listen((_) => done.complete(), onError: (_) => done.complete());
        await pl.play(AssetSource('$assetPrefix$k.mp3'));
        await done.future.timeout(const Duration(seconds: 8), onTimeout: () {});
        await sub.cancel();
      }
    } catch (_) {
      await _tts_(fallbackText);
      return false;
    }
    if (tail.isNotEmpty) {
      // speak() now resolves when the phone voice is actually done, so the next clip
      // starts right away instead of after a guessed pause
      await _tts_(tail);
    }
    for (final k in after) {
      try {
        final done = Completer<void>();
        final sub = pl.onPlayerComplete.listen((_) => done.complete(), onError: (_) => done.complete());
        await pl.play(AssetSource('$assetPrefix$k.mp3'));
        await done.future.timeout(const Duration(seconds: 8), onTimeout: () {});
        await sub.cancel();
      } catch (_) {}
    }
    return true;
  }
}

// ================= Learned aliases =================
Future<void> ensureAliasTable() => Db.d.execute('CREATE TABLE IF NOT EXISTS assistant_aliases (id INTEGER PRIMARY KEY AUTOINCREMENT, alias TEXT UNIQUE, kind TEXT, target TEXT, uses INTEGER DEFAULT 1, created_at TEXT)');

Future<void> learnAlias(String alias, String kind, String target) async {
  await ensureAliasTable();
  await Db.d.rawInsert('INSERT INTO assistant_aliases (alias, kind, target, created_at) VALUES (?,?,?,?) ON CONFLICT(alias) DO UPDATE SET target=excluded.target, kind=excluded.kind, uses=uses+1', [alias, kind, target, ts(DateTime.now())]);
  Db.catalogV++; // the parser's alias cache must reload
}

Future<List<Map<String, Object?>>> loadAliases() async {
  await ensureAliasTable();
  return Db.q('SELECT * FROM assistant_aliases ORDER BY LENGTH(alias) DESC');
}

// ================= Optional AI mode =================
class AiConfig {
  bool on = false;
  String family = 'gemma4'; // 'gemma4' | 'gemini_flash'
  String key = '';
  String resolved = ''; // the real API model id, discovered from the key

  // The API key is a secret and must never reach the server: it lives in app_kv,
  // which is local to this phone. `settings` syncs, so the key never goes there.
  static const keyKv = 'ai_key';
  static const modelKv = 'ai_model_id';

  static Future<AiConfig> load() async {
    final c = AiConfig();
    c.on = await getSetting('ai_enabled', '0') == '1';
    c.family = await getSetting('ai_family', 'gemma4');
    c.key = await Db.kv(keyKv) ?? '';
    c.resolved = await Db.kv(modelKv) ?? '';
    // A key saved by an older build (which wrote it into the synced settings table)
    // is adopted locally so it keeps working, then dropped from the synced table.
    if (c.key.trim().isEmpty) {
      final legacy = '${(await Db.one('SELECT value FROM settings WHERE `key`=?', [keyKv]))?['value'] ?? ''}'.trim();
      if (legacy.isNotEmpty) {
        c.key = legacy;
        await Db.setKv(keyKv, legacy);
      }
    }
    if (c.resolved.trim().isEmpty) {
      final legacy = '${(await Db.one('SELECT value FROM settings WHERE `key`=?', [modelKv]))?['value'] ?? ''}'.trim();
      if (legacy.isNotEmpty) {
        c.resolved = legacy;
        await Db.setKv(modelKv, legacy);
      }
    }
    return c;
  }

  Future<void> save() async {
    await putSetting('ai_enabled', on ? '1' : '0');
    await putSetting('ai_family', family);
    await Db.setKv(keyKv, key.trim());
    await Db.setKv(modelKv, resolved);
  }

  /// One-time repair for phones that already pushed the key: copy it into local
  /// storage, then blank the synced row.
  /// The row is overwritten with an empty value, never deleted: the server's key is
  /// allowed to update settings but not to delete rows, so a DELETE would fail on
  /// every sync and leave the queue stuck. Blanking travels as a normal update.
  static Future<bool> moveOffSync() async {
    var touched = false;
    try {
      final rows = await Db.q('SELECT `key`, value FROM settings WHERE `key` IN (?,?)', [keyKv, modelKv]);
      for (final r in rows) {
        final k = '${r['key']}';
        final v = '${r['value'] ?? ''}'.trim();
        if (v.isEmpty) continue;
        if (((await Db.kv(k)) ?? '').trim().isEmpty) await Db.setKv(k, v);
        await Db.update('settings', {'value': ''}, '`key`=?', [k]);
        touched = true;
      }
    } catch (_) {}
    return touched;
  }

  // In offline mode القهوجي keeps working on its local rules only: no network calls.
  bool get ready => on && key.trim().isNotEmpty && !Prefs.offline.value;
  String get familyLabel => family == 'gemma4' ? 'Gemma 4' : 'Gemini Flash';
}

/// Google's own words for a failed call, so the screen can show the real reason
/// instead of a guess. Falls back to the raw body when it is not the usual error shape.
String googleError(String body, int code) {
  try {
    final j = jsonDecode(body);
    if (j is Map) {
      final e = j['error'];
      if (e is Map && e['message'] is String && '${e['message']}'.trim().isNotEmpty) {
        return '${e['message']} (HTTP $code)';
      }
      if (j['message'] is String && '${j['message']}'.trim().isNotEmpty) return '${j['message']} (HTTP $code)';
    }
  } catch (_) {}
  final t = body.trim().replaceAll(RegExp(r'\s+'), ' ');
  return '${t.length > 240 ? t.substring(0, 240) : t} (HTTP $code)';
}

/// Every model id the key can use that actually takes generateContent.
/// Google pages this list (50 by default), so a single request can hide the model we
/// want: the Flash ids sat past the first page and the app said "no model for this key".
Future<List<String>> listModels(String key) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  final out = <String>[];
  try {
    String? page;
    for (var i = 0; i < 5; i++) {
      final uri = Uri.https('generativelanguage.googleapis.com', '/v1beta/models', {
        'pageSize': '1000',
        if (page != null) 'pageToken': page,
      });
      final r = await c.getUrl(uri);
      r.headers.set('x-goog-api-key', key.trim());
      final res = await r.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 300) break;
      final data = jsonDecode(body);
      final models = data['models'];
      if (models is List) {
        for (final m in models) {
          if (m is! Map || m['name'] == null) continue;
          final methods = m['supportedGenerationMethods'];
          final canGenerate = methods is List ? methods.contains('generateContent') : true;
          if (!canGenerate) continue;
          final id = '${m['name']}'.replaceFirst('models/', '');
          if (!out.contains(id)) out.add(id);
        }
      }
      final next = data['nextPageToken'];
      page = next is String && next.isNotEmpty ? next : null;
      if (page == null) break;
    }
  } catch (_) {
  } finally {
    c.close();
  }
  return out;
}

/// The best Gemini Flash id from what the key actually offers.
/// Google renames these as versions roll (3.5 -> 3.6 -> 3.8) and keeps the old names
/// around as lite/preview variants, so never pin a version: rank and take the best.
String? pickFlash(List<String> ids) {
  bool blocked(String n) => ['image', 'tts', 'live', 'audio', 'embedding', 'vision', 'native', 'exp'].any(n.contains);
  int rank(String n) {
    if (n == 'gemini-flash-latest') return 100000; // Google's own pointer to the newest
    final m = RegExp(r'^gemini-(\d+)(?:\.(\d+))?-flash$').firstMatch(n);
    if (m != null) {
      final major = int.tryParse(m.group(1)!) ?? 0;
      final minor = int.tryParse(m.group(2) ?? '0') ?? 0;
      return major * 100 + minor;
    }
    return 1;
  }

  List<String> pool(bool strict) => [
        for (final n in ids)
          if (n.startsWith('gemini') &&
              n.contains('flash') &&
              !blocked(n) &&
              (!strict || (!n.contains('lite') && !n.contains('preview'))))
            n
      ];
  var usable = pool(true);
  if (usable.isEmpty) usable = pool(false);
  if (usable.isEmpty) {
    for (final n in ids) {
      if (n.startsWith('gemini') && n.contains('flash')) usable.add(n);
    }
  }
  if (usable.isEmpty) return null;
  usable.sort((a, b) => rank(b).compareTo(rank(a)));
  return usable.first;
}

/// Gemma first (his usual choice), then anything Gemma.
String? pickGemma(List<String> ids) {
  for (final n in ids) {
    if (n.contains('gemma-4') || n.contains('gemma4') || n.contains('gemma_4')) return n;
  }
  for (final n in ids) {
    if (n.contains('gemma')) return n;
  }
  return null;
}

Future<String?> resolveModel(String key, String family) async {
  final all = await listModels(key);
  if (all.isEmpty) return null;
  return family == 'gemma4' ? pickGemma(all) : pickFlash(all);
}

/// One-tap connection check: resolves the model and sends a tiny prompt.
/// Returns (ok, message) in Arabic for the settings screen.
Future<(bool, String)> testAiConnection(String key, String family) async {
  if (key.trim().isEmpty) return (false, 'حط مفتاح الـ API الأول');
  final id = await resolveModel(key, family);
  if (id == null) {
    final all = await listModels(key);
    if (all.isEmpty) {
      return (false, 'المفتاح مرفوض من جوجل أو مفيش نت. اتأكد إن المفتاح من aistudio.google.com/apikey.');
    }
    final flashy = [for (final n in all) if (n.contains('flash')) n].take(4).join('، ');
    return (
      false,
      'المفتاح شغال بس مفيش موديل ${family == 'gemma4' ? 'Gemma' : 'Flash'} متاح عليه. اللي متاح: ${flashy.isEmpty ? all.take(4).join('، ') : flashy}'
    );
  }
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final r = await c.postUrl(Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$id:generateContent'));
    r.headers..set('x-goog-api-key', key.trim())..set('content-type', 'application/json');
    r.add(utf8.encode(jsonEncode({
      'contents': [
        {'role': 'user', 'parts': [{'text': 'قول كلمة تمام بس'}]}
      ]
    })));
    final res = await r.close().timeout(const Duration(seconds: 25));
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode >= 300) {
      return (false, 'جوجل رفضت الطلب على $id: ${googleError(body, res.statusCode)}');
    }
    return (true, 'تمام! اتوصلنا بـ $id');
  } catch (e) {
    return (false, 'مش قادر أوصل: $e');
  } finally {
    c.close();
  }
}

// ---------------- learned memory: AI teaches, the app remembers ----------------
Future<void> ensureLearnedTable() => Db.d.execute(
    'CREATE TABLE IF NOT EXISTS assistant_learned (id INTEGER PRIMARY KEY AUTOINCREMENT, phrase TEXT UNIQUE, payload TEXT, uses INTEGER DEFAULT 0, created_at TEXT)');

/// Stores what the AI understood, keyed by the normalized sentence, so the next
/// similar sentence is answered locally without calling the AI.
Future<void> rememberPhrase(String phrase, Map<String, dynamic> payload) async {
  await ensureLearnedTable();
  final p = phrase.trim();
  if (p.isEmpty) return;
  try {
    await Db.d.rawInsert(
        'INSERT INTO assistant_learned (phrase, payload, uses, created_at) VALUES (?,?,1,?) ON CONFLICT(phrase) DO UPDATE SET payload=excluded.payload, uses=uses+1',
        [p, jsonEncode(payload), ts(DateTime.now())]);
  } catch (_) {}
}

Set<String> _words(String s) => s.split(RegExp(r'\s+')).where((w) => w.length > 1).toSet();

/// Finds a previously learned parse for this sentence (exact, else 80% word overlap).
Future<Map<String, dynamic>?> recallPhrase(String phrase) async {
  await ensureLearnedTable();
  final p = phrase.trim();
  if (p.isEmpty) return null;
  try {
    final exact = await Db.one('SELECT * FROM assistant_learned WHERE phrase=?', [p]);
    if (exact != null) {
      await Db.d.rawUpdate('UPDATE assistant_learned SET uses=uses+1 WHERE id=?', [exact['id']]);
      return jsonDecode('${exact['payload']}') as Map<String, dynamic>;
    }
    final all = await Db.q('SELECT * FROM assistant_learned ORDER BY uses DESC LIMIT 200');
    final w = _words(p);
    if (w.length < 3) return null;
    Map<String, Object?>? best;
    var bestScore = 0.0;
    for (final r in all) {
      final rw = _words('${r['phrase']}');
      if (rw.isEmpty) continue;
      final inter = w.intersection(rw).length;
      final score = inter / (w.union(rw).length);
      if (score > bestScore) {
        bestScore = score;
        best = r;
      }
    }
    if (best == null || bestScore < 0.8) return null;
    await Db.d.rawUpdate('UPDATE assistant_learned SET uses=uses+1 WHERE id=?', [best['id']]);
    return jsonDecode('${best['payload']}') as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

Future<int> learnedCount() async {
  await ensureLearnedTable();
  final r = await Db.one('SELECT COUNT(*) n FROM assistant_learned');
  return int0(r?['n']);
}

/// Asks the AI to turn free speech into a structured command. Returns null on any failure (the local matcher then runs).
String _n(String s) => s
    .replaceAll('أ', 'ا')
    .replaceAll('إ', 'ا')
    .replaceAll('آ', 'ا')
    .replaceAll('ى', 'ي')
    .replaceAll('ة', 'ه')
    .replaceAll('ؤ', 'و')
    .replaceAll('ئ', 'ي')
    .replaceAll(RegExp(r'[\u064B-\u0652]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// True when the sentence is about the cafe app itself (menu, tables, orders, stock, sales, drawer, shifts).
/// Anything else is refused locally so no tokens are spent.
bool inScope(String raw, List<String> items, List<String> tables) {
  final t = _n(raw);
  const cafe = [
    'طاولة','ترابيزة','ترابيزه','طربيزة','طلب','اطلب','ضيف','زود','شيل','الغي','حساب','فاتورة','دفع','كاش',
    'درج','وردية','شيفت','مبيعات','تقفيل','صنف','اصناف','منيو','قهوة','شاي','مخزون','نواقص','بوفيه','مطبخ',
    'كافيه','كافي','كاشير','بار','عصير','ساندوتش','اكل','حلو','مياه','سيلف','سرفيس','خصم','تقرير','مصروف'
  ];
  for (final w in cafe) {
    if (t.contains(w)) return true;
  }
  for (final i in items) {
    final nm = _n(i);
    if (nm.length > 2 && t.contains(nm)) return true;
  }
  for (final x in tables) {
    final nm = _n(x);
    if (nm.length > 2 && t.contains(nm)) return true;
  }
  return false;
}

Future<Map<String, dynamic>?> aiInterpret(String text, List<String> items, List<String> tables) async {
  final cfg = await AiConfig.load();
  if (!cfg.ready) return null;
  var id = cfg.resolved;
  if (id.isEmpty) {
    id = await resolveModel(cfg.key, cfg.family) ?? '';
    if (id.isEmpty) return null;
    cfg.resolved = id;
    await cfg.save();
  }
  final sys = 'أنت مساعد كاشير كافيه مصري جوه تطبيق الكاشير بس. ممنوع تجاوب على أي حاجة برة التطبيق '
      '(الطقس، الأخبار، الكورة، دردشة عامة، أسئلة عامة، كود، ترجمة). لو الطلب برة التطبيق ارجع {"intent":"out_of_scope"}. '
      'حوّل كلام المستخدم إلى JSON فقط بدون أي شرح، بالشكل: '
      '{"intent":"order|open|open_new|query|salary|expense|customer|out_of_scope",'
      '"table":"اسم أو رقم الطاولة أو null","customer":"اسم العميل أو null","table_name":"اسم الطاولة الجديدة لو المستخدم سماها أو null","new_table":true|false,'
      '"query":"sales|sales_y|expenses|expenses_y|summary|summary_y|top|drawer|low|open|salary|null",'
      '"lines":[{"item":"اسم صنف من القائمة بالظبط","qty":رقم}]}. '
      'لو قال "ترابيزة جديدة" خلي new_table=true وtable=null. '
      'لو سمى الطاولة نفسها ("اسم التربيزة المعلم" أو "ترابيزة جديدة باسم المعلم") حط الاسم في table_name ومتحطوش في customer. '
      'لو ذكر اسم عميل ("خلي اسمها ..." أو "العميل اسمه ...") حطه في customer. '
      'استخدم أسماء الأصناف والطاولات من القوائم فقط.\nالأصناف: ${items.join('، ')}\nالطاولات: ${tables.join('، ')}';
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final r = await client.postUrl(Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$id:generateContent'));
    r.headers..set('x-goog-api-key', cfg.key.trim())..set('content-type', 'application/json');
    r.add(utf8.encode(jsonEncode({
      'systemInstruction': {
        'parts': [
          {'text': sys}
        ]
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': text}
          ]
        }
      ],
      'generationConfig': {'temperature': 0, 'maxOutputTokens': 400}
    })));
    final res = await r.close().timeout(const Duration(seconds: 20));
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode >= 300) return null;
    final out = '${jsonDecode(body)['candidates'][0]['content']['parts'][0]['text']}';
    final m = RegExp(r'\{[\s\S]*\}').firstMatch(out);
    if (m == null) return null;
    return jsonDecode(m.group(0)!) as Map<String, dynamic>;
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}


// ---------------- learning progress ----------------
Future<void> ensureStats() => Db.d.execute(
    'CREATE TABLE IF NOT EXISTS assistant_stats (id INTEGER PRIMARY KEY AUTOINCREMENT, phrase TEXT, handled_by TEXT, ts TEXT)');

/// Records how one real input was handled: local | learned | ai | none.
Future<void> recordStat(String phrase, String by) async {
  await ensureStats();
  try {
    await Db.d.rawInsert('INSERT INTO assistant_stats (phrase, handled_by, ts) VALUES (?,?,?)', [phrase, by, ts(DateTime.now())]);
    await Db.d.rawDelete('DELETE FROM assistant_stats WHERE id NOT IN (SELECT id FROM assistant_stats ORDER BY id DESC LIMIT 300)');
  } catch (_) {}
}

/// Learning progress: 25% vocabulary (aliases), 35% learned phrasings, 40% of recent
/// inputs answered without the AI. Reaching 100% means it no longer needs the AI.
Future<Map<String, int>> learningStats() async {
  await ensureLearnedTable();
  await ensureStats();
  var al = 0, ph = 0, local = 0, ai = 0, none = 0;
  try {
    al = int0((await Db.one('SELECT COUNT(*) n FROM assistant_aliases'))?['n']);
    ph = int0((await Db.one('SELECT COUNT(*) n FROM assistant_learned'))?['n']);
    final rows = await Db.q('SELECT handled_by b, COUNT(*) n FROM assistant_stats GROUP BY handled_by');
    for (final r in rows) {
      final k = '${r['b']}';
      final n = int0(r['n']);
      if (k == 'local' || k == 'learned') {
        local += n;
      } else if (k == 'ai') {
        ai += n;
      } else {
        none += n;
      }
    }
  } catch (_) {}
  final total = local + ai + none;
  final av = (al / 30).clamp(0.0, 1.0);
  final pv = (ph / 100).clamp(0.0, 1.0);
  final rv = total == 0 ? 0.0 : (local / total);
  final pct = ((av * 0.25 + pv * 0.35 + rv * 0.40) * 100).round().clamp(0, 100);
  return {'pct': pct, 'aliases': al, 'phrases': ph, 'local': local, 'ai': ai, 'total': total};
}

// ================= Settings tab =================
class AssistantSettings extends StatefulWidget {
  const AssistantSettings({super.key});
  @override
  State<AssistantSettings> createState() => _AssistantSettingsState();
}

String _voiceLabel(String id) {
  switch (id) {
    case 'male_waiter':
      return 'صوت مصري طبيعي (راجل - ويتر)';
    case 'female_waiter':
      return 'صوت مصري طبيعي (ست - ويتر)';
    default:
      return id;
  }
}

class _AssistantSettingsState extends State<AssistantSettings> {
  AiConfig cfg = AiConfig();
  final key = TextEditingController();
  List<Map<String, Object?>> aliases = [];
  List<String> voices = [];
  String voice = 'tts';
  bool loaded = false, hide = true, testing = false, testOk = false, saving = false;
  String testMsg = '';
  String savedKey = ''; // what is actually stored, so the test never lies about which key it used
  int learned = 0, learnPct = 0;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    cfg = await AiConfig.load();
    key.text = cfg.key;
    savedKey = cfg.key.trim();
    aliases = await loadAliases();
    final st = await learningStats();
    learned = st['phrases'] ?? 0;
    learnPct = st['pct'] ?? 0;
    voices = await Voice.voices();
    voice = await Voice.voiceId();
    if (mounted) setState(() => loaded = true);
  }

  Future<void> openConnectPage() async {
    final uri = Uri.parse('https://aistudio.google.com/apikey');
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        toast(context, 'مش قادر أفتح المتصفح. افتح اللينك بنفسك: aistudio.google.com/apikey', ok: false);
      }
    } catch (_) {
      if (mounted) toast(context, 'مش قادر أفتح المتصفح. افتح اللينك بنفسك: aistudio.google.com/apikey', ok: false);
    }
  }

  Future<void> pasteKey() async {
    try {
      final d = await Clipboard.getData(Clipboard.kTextPlain);
      final t = (d?.text ?? '').trim();
      if (t.isEmpty) {
        if (mounted) toast(context, 'مفيش حاجة في الكليبورد. انسخ المفتاح من صفحة جوجل الأول', ok: false);
        return;
      }
      setState(() {
        key.text = t;
        hide = false;
        testMsg = '';
      });
      if (mounted) toast(context, 'المفتاح اتلصق. اضغط فحص اتصال');
    } catch (_) {
      if (mounted) toast(context, 'مش قادر أقرا الكليبورد. الصق المفتاح بإيدك', ok: false);
    }
  }

  static String maskKey(String k) {
    final t = k.trim();
    if (t.length <= 10) return t.isEmpty ? '(فاضي)' : t;
    return '${t.substring(0, 6)}…${t.substring(t.length - 4)}';
  }

  /// Saves what is typed, whatever it turns out to be: a wrong key still gets saved so
  /// nothing he pasted is lost. Saving never depends on the connection test.
  Future<void> saveKey() async {
    setState(() {
      saving = true;
      testMsg = '';
    });
    cfg.key = key.text.trim();
    await cfg.save();
    if (!mounted) return;
    setState(() {
      saving = false;
      savedKey = cfg.key;
      testOk = cfg.key.isNotEmpty;
      testMsg = cfg.key.isEmpty
          ? 'المفتاح فاضي. الصق المفتاح واضغط «حفظ المفتاح» تاني.'
          : 'اتحفظ المفتاح (${maskKey(cfg.key)}) والموديل ${cfg.familyLabel}. دلوقتي اضغط «فحص الاتصال» عشان نتأكد إنه شغال.';
    });
    toast(context, cfg.key.isEmpty ? 'المفتاح فاضي' : 'اتحفظ المفتاح', ok: cfg.key.isNotEmpty);
  }

  /// Tests the SAVED key against the chosen model, and says plainly when the box holds
  /// something that has not been saved yet.
  Future<void> checkConnection() async {
    final typed = key.text.trim();
    final fresh = await AiConfig.load();
    final saved = fresh.key.trim();
    if (saved.isEmpty) {
      setState(() {
        testOk = false;
        testMsg = 'مفيش مفتاح محفوظ. اكتب المفتاح واضغط «حفظ المفتاح» الأول، وبعدها افحص.';
      });
      return;
    }
    final unsaved = typed.isNotEmpty && typed != saved;
    final note = unsaved ? 'بفحص المفتاح المحفوظ (${maskKey(saved)}) — اللي في الخانة لسه متحفظش.\n' : '';
    setState(() {
      testing = true;
      testMsg = '';
    });
    final (ok, msg) = await testAiConnection(saved, cfg.family);
    final id = ok ? await resolveModel(saved, cfg.family) : null;
    if (id != null) cfg.resolved = id;
    if (ok) cfg.on = true;
    await cfg.save();
    if (!mounted) return;
    setState(() {
      testing = false;
      testOk = ok;
      testMsg = note +
          (ok
              ? 'تمام! المفتاح شغال مع ${cfg.familyLabel}.\nالموديل اللي وصل له: ${cfg.resolved}\nالقهوجي شغال بيه دلوقتي.'
              : msg);
    });
    toast(context, ok ? 'تمام! الاتصال نجح' : 'الاتصال فشل', ok: ok);
  }

  @override
  Widget build(BuildContext c) {
    if (!loaded) return const Center(child: CircularProgressIndicator());
    return ListView(padding: const EdgeInsets.all(14), children: [
      ValueListenableBuilder<bool>(
          valueListenable: Prefs.buffet,
          builder: (c, on, _) => SwitchListTile(
              title: const Text('البوفيه شغال'), subtitle: const Text('لما يتقفل بيختفي زرار إرسال للبوفيه وصفحة طلبات البوفيه'), value: on, onChanged: (v) => Prefs.setBuffet(v))),
      const Divider(),
      const Text('صوت القهوجي', style: TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 16)),
      const SizedBox(height: 4),
      const Text('اختار الصوت اللي تحبه. الأصوات المسجلة صوت مصري طبيعي، وصوت الموبايل هو الافتراضي الروبوت.', style: TextStyle(color: Colors.white70, fontSize: 12.5, height: 1.4)),
      DropdownButtonFormField<String>(
        value: voices.contains(voice) || voice == 'tts' ? voice : 'tts',
        decoration: const InputDecoration(labelText: 'الصوت'),
        items: [
          for (final v in voices) DropdownMenuItem(value: v, child: Text(_voiceLabel(v))),
          const DropdownMenuItem(value: 'tts', child: Text('صوت الموبايل (TTS)')),
        ],
        onChanged: (v) async {
          setState(() => voice = v ?? 'tts');
          await putSetting('voice_id', voice);
          Voice.resetClips();
          Voice.say('أيوه يا معلمي، اؤمرني عاوز إيه', keys: ['greet']);
        },
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
          onPressed: () => Voice.say('أيوه يا معلمي، اؤمرني عاوز إيه', keys: ['greet']),
          icon: const Icon(Icons.play_arrow),
          label: const Text('اسمع الصوت')),
      const Divider(height: 30),
      const Text('القهوجي: الذكاء الاصطناعي (اختياري)', style: TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 16)),
      const SizedBox(height: 4),
      const Text('القهوجي شغال محلياً من غير نت. لو شغلت الـ AI بيفهم الكلام الحر أحسن، وكل اللي يتعلمه بيتخزن هنا ويستخدمه بعد كده من غير ما ينادي الـ AI تاني.',
          style: TextStyle(color: Colors.white70, fontSize: 12.5, height: 1.4)),
      SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('تشغيل الـ AI'),
          subtitle: Text(cfg.ready ? 'متوصل: ${cfg.familyLabel}${cfg.resolved.isEmpty ? '' : ' (${cfg.resolved})'}' : 'محتاج مفتاح الأول'),
          value: cfg.on,
          onChanged: (v) => setState(() => cfg.on = v)),
      const SizedBox(height: 6),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(
              value: 'gemma4',
              label: FittedBox(fit: BoxFit.scaleDown, child: Text('Gemma 4', maxLines: 1)),
              icon: Icon(Icons.bolt, size: 16)),
          ButtonSegment(
              value: 'gemini_flash',
              label: FittedBox(fit: BoxFit.scaleDown, child: Text('Gemini Flash', maxLines: 1)),
              icon: Icon(Icons.auto_awesome, size: 16)),
        ],
        selected: {cfg.family},
        onSelectionChanged: (s) async {
          setState(() {
            cfg.family = s.first;
            cfg.resolved = '';
            testMsg = '';
          });
          await putSetting('ai_family', cfg.family);
          await cfg.save();
        },
      ),
      const SizedBox(height: 6),
      Text('Gemma 4: ليمت يومي كبير جداً ومناسب للكافيه. Gemini Flash: فهم عربي أحسن شوية وليمت أقل. التطبيق بيختار أحدث نسخة Flash متاحة على مفتاحك.',
          style: TextStyle(color: Colors.white54, fontSize: 11.5, height: 1.4)),
      const SizedBox(height: 4),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.info_outline, size: 15, color: gold),
        const SizedBox(width: 5),
        Expanded(
            child: Text(
                'الموديلين الاتنين شغالين على نفس مفتاح جوجل الواحد، فمفيش لينك ربط تاني ولا مفتاح تاني. بدّل من فوق والزرار والفحص بيشتغلوا على المختار.',
                style: TextStyle(color: Color(0xFFD4AF37).withValues(alpha: .85), fontSize: 11.5, height: 1.4))),
      ]),
      const SizedBox(height: 12),
      const Text('طريقة الربط في ٣ خطوات', style: TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 14)),
      const SizedBox(height: 8),
      SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: testing ? null : openConnectPage,
          icon: const Icon(Icons.open_in_new, size: 18),
          label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('١. ربط جوجل - ${cfg.familyLabel} (افتح صفحة المفاتيح)')),
        ),
      ),
      const SizedBox(height: 4),
      const Text('هيفتح لك صفحة مفاتيح جوجل في المتصفح. اعمل مفتاح جديد، انسخه، وارجع للتطبيق تاني.',
          style: TextStyle(color: Colors.white60, fontSize: 11.5, height: 1.4)),
      const SizedBox(height: 10),
      TextField(
        controller: key,
        obscureText: hide,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(
          labelText: '٢. مفتاح Google AI Studio',
          hintText: 'AIza...',
          helperText: 'الصق المفتاح هنا (زرار اللصق جنبه)',
          helperMaxLines: 2,
          suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
                tooltip: 'لصق',
                icon: const Icon(Icons.content_paste),
                onPressed: testing ? null : pasteKey),
            IconButton(
                tooltip: 'إظهار',
                icon: Icon(hide ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => hide = !hide)),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: testing ? null : pasteKey,
            icon: const Icon(Icons.content_paste, size: 18),
            label: const FittedBox(fit: BoxFit.scaleDown, child: Text('لصق المفتاح من الكليبورد')),
          ),
        ),
      ]),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: saving || testing ? null : saveKey,
            icon: saving
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.save_outlined, size: 18),
            label: const FittedBox(fit: BoxFit.scaleDown, child: Text('حفظ المفتاح')),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: saving || testing ? null : checkConnection,
            icon: testing
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.wifi_tethering, size: 18),
            label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(testing ? 'بيفحص ${cfg.familyLabel}...' : 'فحص الاتصال')),
          ),
        ),
      ]),
      const SizedBox(height: 8),
      if (testMsg.isNotEmpty)
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: testOk ? const Color(0xFF14361F) : const Color(0xFF3A1A17),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: testOk ? const Color(0xFF7BD88F) : const Color(0xFFE07A70)),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(testOk ? Icons.check_circle : Icons.error_outline,
                color: testOk ? const Color(0xFF7BD88F) : const Color(0xFFE07A70), size: 20),
            const SizedBox(width: 8),
            Expanded(
                child: Text(testMsg,
                    style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: testOk ? const Color(0xFF9BE8AC) : const Color(0xFFF0A79E)))),
          ]),
        ),
      const SizedBox(height: 6),
      const Text('«حفظ المفتاح» بيحفظ اللي كتبته والموديل المختار حتى لو المفتاح غلط، و«فحص الاتصال» بيجرب المفتاح المحفوظ بنداء حقيقي ويقولك رد جوجل بنصه واسم الموديل اللي وصل له. المفتاح بيتحفظ على الموبايل ده بس، ومش بيتزامن ومش جوه التطبيق.',
          style: TextStyle(color: Colors.white54, fontSize: 11.5, height: 1.4)),
      const SizedBox(height: 8),
      Row(children: [
        const Icon(Icons.school_outlined, size: 16, color: gold),
        const SizedBox(width: 6),
        Expanded(child: Text('التعلم: $learnPct%  •  $learned جملة من الـ AI', style: const TextStyle(fontSize: 12.5, color: Colors.white70))),
        TextButton(
          onPressed: () async {
            await Db.d.delete('assistant_learned');
            setState(() => learned = 0);
            if (c.mounted) toast(c, 'تمسح اللي اتعلمه');
          },
          child: const Text('مسح'),
        ),
      ]),
      const Divider(height: 30),
      const Text('الكلمات اللي القهوجي اتعلمها', style: TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 16)),
      if (aliases.isEmpty) const Padding(padding: EdgeInsets.all(10), child: Text('لسه مفيش. لما يسألك تقصد أنهي صنف وتختار، بيحفظها هنا.', style: TextStyle(color: Colors.white60))),
      for (final a in aliases)
        ListTile(
          dense: true,
          title: Text('"${a['alias']}"  ←  ${a['target']}'),
          subtitle: Text('${a['kind'] == 'table' ? 'طاولة' : 'صنف'} | استُخدمت ${a['uses']} مرة'),
          trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                await Db.d.delete('assistant_aliases', where: 'id=?', whereArgs: [a['id']]);
                Db.catalogV++;
                refresh();
              }),
        ),
    ]);
  }
}
