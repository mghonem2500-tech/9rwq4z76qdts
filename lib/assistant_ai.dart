import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:url_launcher/url_launcher.dart';
import 'agent_memory.dart';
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
/// The model ids this build knows work, best first. The app never asks Google for the
/// models list to start a call: it uses the id it already saved, and only walks this
/// table when Google itself answers 404 for that id. The list call was the reason a
/// phone with a working key and working WiFi was told «مفيش نت».
const knownFlashModels = <String>[
  'gemini-3.8-flash',
  'gemini-3.6-flash',
  'gemini-flash-latest',
  'gemini-3.5-flash-lite',
  'gemini-3.1-flash-lite',
];
const knownGemmaModels = <String>[
  'gemma-4-26b-a4b-it',
  'gemma-3-27b-it',
  'gemma-3-12b-it',
];

List<String> knownModels(String family) => family == 'gemma4' ? knownGemmaModels : knownFlashModels;

String firstKnownModel(String family) => knownModels(family).first;

/// Every id worth trying for one model, the saved one first.
List<String> modelCandidates(String family, String saved) {
  final out = <String>[];
  final s = saved.trim();
  if (s.isNotEmpty) out.add(s);
  for (final id in knownModels(family)) {
    if (!out.contains(id)) out.add(id);
  }
  return out;
}

class AiConfig {
  bool on = false;
  String family = 'gemma4'; // 'gemma4' | 'gemini_flash'
  String key = '';
  String resolved = ''; // the real API model id, discovered from the key

  // The API key is a secret and must never reach the server: it lives in app_kv,
  // which is local to this phone. `settings` syncs, so the key never goes there.
  static const keyKv = 'ai_key'; // the shared key, used by a section with no key of its own
  static const modelKv = 'ai_model_id';
  static const families = ['gemma4', 'gemini_flash'];

  /// Each model keeps its own key, its own resolved id and its own last test result, so
  /// one broken model can never make the other look broken.
  final Map<String, String> sectionKeys = {};
  final Map<String, String> sectionModels = {};
  final Map<String, Map<String, Object?>> sectionStatus = {};

  static String keyKvFor(String f) => f == 'gemma4' ? 'ai_key_gemma' : 'ai_key_flash';
  static String modelKvFor(String f) => f == 'gemma4' ? 'ai_model_gemma' : 'ai_model_flash';
  static String statusKvFor(String f) => f == 'gemma4' ? 'ai_status_gemma' : 'ai_status_flash';

  /// The key this model actually uses: its own if he typed one, else the shared key.
  String keyFor(String f) {
    final own = (sectionKeys[f] ?? '').trim();
    return own.isNotEmpty ? own : key.trim();
  }

  String resolvedFor(String f) {
    final own = (sectionModels[f] ?? '').trim();
    if (own.isNotEmpty) return own;
    final legacy = f == family ? resolved.trim() : '';
    return legacy.isNotEmpty ? legacy : firstKnownModel(f);
  }

  Map<String, Object?> statusFor(String f) => sectionStatus[f] ?? const {};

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
    for (final f in families) {
      c.sectionKeys[f] = await Db.kv(keyKvFor(f)) ?? '';
      c.sectionModels[f] = await Db.kv(modelKvFor(f)) ?? '';
      try {
        final raw = await Db.kv(statusKvFor(f)) ?? '';
        if (raw.trim().isNotEmpty) {
          final j = jsonDecode(raw);
          if (j is Map) c.sectionStatus[f] = j.cast<String, Object?>();
        }
      } catch (_) {}
    }
    if (c.resolved.trim().isEmpty) {
      final legacy = '${(await Db.one('SELECT value FROM settings WHERE `key`=?', [modelKv]))?['value'] ?? ''}'.trim();
      if (legacy.isNotEmpty) {
        c.resolved = legacy;
        await Db.setKv(modelKv, legacy);
      }
    }
    if (c.resolved.trim().isNotEmpty && (c.sectionModels[c.family] ?? '').isEmpty) {
      c.sectionModels[c.family] = c.resolved; // the id found before sections existed
    }
    return c;
  }

  /// Saves one model's own key / id / status. Never touches the other section.
  Future<void> saveSection(String f, {String? key, String? model, Map<String, Object?>? status}) async {
    if (key != null) {
      sectionKeys[f] = key.trim();
      await Db.setKv(keyKvFor(f), key.trim());
    }
    if (model != null) {
      sectionModels[f] = model.trim();
      await Db.setKv(modelKvFor(f), model.trim());
      if (f == family) {
        resolved = model.trim();
        await Db.setKv(modelKv, model.trim());
      }
    }
    if (status != null) {
      sectionStatus[f] = status;
      await Db.setKv(statusKvFor(f), jsonEncode(status));
    }
    if (f == family) await save();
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
  bool get ready => on && keyFor(family).isNotEmpty && !Prefs.offline.value;
  String get familyLabel => family == 'gemma4' ? 'Gemma 4' : 'Gemini Flash';
}

/// What actually went wrong, because a busy model is not a rejected key.
enum AgentFail { busy, quota, auth, notFound, network, other }

AgentFail classifyFailure(String why) {
  final w = why.toLowerCase();
  final code = RegExp(r'http (\d{3})').firstMatch(w);
  final status = code == null ? null : int.tryParse(code.group(1)!);
  if (status == 429 || w.contains('resource_exhausted') || w.contains('resource exhausted') || w.contains('quota') || w.contains('rate limit')) {
    return AgentFail.quota;
  }
  // Google answers 400 API_KEY_INVALID for a model id that this key cannot use, so a 400
  // is a model refusal that is worth walking to the next id. Only 401/403 mean the key
  // itself was refused.
  if (status == 400 && (w.contains('api key not valid') || w.contains('api_key_invalid'))) {
    return AgentFail.notFound;
  }
  if (status == 401 || status == 403 || w.contains('permission_denied') || w.contains('unauthenticated')) {
    return AgentFail.auth;
  }
  if (status == 404 || w.contains('not found') || w.contains('not supported')) return AgentFail.notFound;
  if (status == 503 || status == 502 || status == 500 || status == 504 || w.contains('high demand') || w.contains('overload') || w.contains('unavailable') || w.contains('try again')) {
    return AgentFail.busy;
  }
  if (status == null || w.contains('socket') || w.contains('connection') || w.contains('timeout') || w.contains('network') || w.contains('مش قادر أوصل')) {
    return AgentFail.network;
  }
  return AgentFail.other;
}

/// One short Arabic line for each case, worded for what it is.
String failureMessage(String why) {
  switch (classifyFailure(why)) {
    case AgentFail.busy:
      return 'الموديل مشغول دلوقتي عند جوجل (high demand). جرّب بعد شوية.';
    case AgentFail.quota:
      return 'ليمت المفتاح خلص. بيرجع تاني يوم بتوقيت UTC، أو استخدم الموديل التاني.';
    case AgentFail.auth:
      return 'المفتاح مرفوض من جوجل. افتح إعدادات القهوجي واتأكد منه.';
    case AgentFail.notFound:
      return 'الموديل ده مش متاح على المفتاح ده. التطبيق بيجرب موديل تاني.';
    case AgentFail.network:
      return 'مفيش نت أو جوجل مش متاحة دلوقتي.';
    case AgentFail.other:
      return why;
  }
}

/// The short word for the section chip.
String failLabel(AgentFail f) {
  switch (f) {
    case AgentFail.busy:
      return 'مشغول';
    case AgentFail.quota:
      return 'الليمت خلص';
    case AgentFail.auth:
      return 'المفتاح مرفوض';
    case AgentFail.notFound:
      return 'الموديل مش موجود';
    case AgentFail.network:
      return 'مفيش نت';
    case AgentFail.other:
      return 'مش شغال';
  }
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

/// One-tap connection check: resolves the model and sends a tiny prompt.
/// Returns (ok, message) in Arabic for the settings screen.
/// Set in tests so one round trip can be faked. Null in the app: a real request goes out.
typedef AiSend = Future<(int, String)> Function(String id, String key, String body);

/// The key travels in the x-goog-api-key header and nowhere else. No URL in this app ever
/// carries a key, so a key can never end up in a log, a proxy or a crash report. A test
/// asserts that nothing in lib/ builds a key query parameter.
Uri _genUri(String id) => Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$id:generateContent');

class AiProbe {
  static AiSend? send;
}

Future<(int, String)> _realGenerate(String id, String key, String body) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final r = await c.postUrl(_genUri(id));
    r.headers
      ..set('x-goog-api-key', key.trim())
      ..set('content-type', 'application/json');
    r.add(utf8.encode(body));
    final res = await r.close().timeout(const Duration(seconds: 25));
    final text = await res.transform(utf8.decoder).join();
    return (res.statusCode, text);
  } finally {
    c.close();
  }
}

/// A key as a person can recognise it without showing it: first six and last four.
String maskKeyText(String k) {
  final t = k.trim();
  if (t.length <= 10) return t.isEmpty ? '(فاضي)' : t;
  return '${t.substring(0, 6)}…${t.substring(t.length - 4)}';
}

/// Which key a model is actually using, said in a way a person can check on his phone.
String keyLabelFor(AiConfig cfg, String fam) {
  final own = (cfg.sectionKeys[fam] ?? '').trim();
  if (own.isNotEmpty) return 'مفتاح القسم (${maskKeyText(own)})';
  return 'المفتاح المشترك (${maskKeyText(cfg.key)})';
}

/// The test he presses is a real, tiny generateContent on an id the app already knows.
/// It never lists models, and the key goes in the header only. Two things can be wrong
/// about a key and they are now told apart: the section's own key can be refused while the
/// shared key works, so a refusal on one key is retried once with the other stored key.
/// A 404 from Google moves to the next id in the built-in table; only a socket failure is
/// reported as no network. Returns (ok, message, modelId).
Future<(bool, String, String)> testAiConnection(String key, String family, {String? model, String altKey = ''}) async {
  final first = key.trim();
  if (first.isEmpty) return (false, 'حط مفتاح الـ API الأول', '');
  final keys = <String>[first];
  final alt = altKey.trim();
  if (alt.isNotEmpty && alt != first) keys.add(alt);
  final body = jsonEncode({
    'contents': [
      {
        'role': 'user',
        'parts': [
          {'text': 'قول كلمة تمام بس'}
        ]
      }
    ]
  });
  final gone = <String>[];
  String? refused;
  String? refusedWhy;
  for (final k in keys) {
    for (final id in modelCandidates(family, model ?? '')) {
      for (var attempt = 1; attempt <= 2; attempt++) {
        int code;
        String text;
        try {
          final send = AiProbe.send ?? _realGenerate;
          final r = await send(id, k, body);
          code = r.$1;
          text = r.$2;
        } on SocketException catch (e) {
          return (false, 'مفيش نت أو جوجل مش متاحة دلوقتي.\n$e', '');
        } catch (e) {
          if (attempt == 1) {
            await Future<void>.delayed(const Duration(milliseconds: 800));
            continue;
          }
          return (false, 'مش قادر أوصل: $e', '');
        }
        if (code >= 300) {
          final why = googleError(text, code);
          final kind = classifyFailure(why);
          if (kind == AgentFail.notFound) {
            gone.add(id); // this id is gone: try the next id we know
            break;
          }
          if (kind == AgentFail.auth) {
            // this key is refused: the other stored key for this model may be fine
            refused = maskKeyText(k);
            refusedWhy = why;
            break;
          }
          if (attempt == 1 && kind == AgentFail.busy) {
            await Future<void>.delayed(const Duration(milliseconds: 1200));
            continue;
          }
          return (false, '${failureMessage(why)}\nالمفتاح: ${maskKeyText(k)}\nجوجل: $why', '');
        }
        if (k != first) {
          return (
            true,
            'تمام! اتوصلنا بـ $id بمفتاح تاني (${maskKeyText(k)}). المفتاح اللي في القسم مرفوض من جوجل.',
            id
          );
        }
        return (true, 'تمام! اتوصلنا بـ $id (${maskKeyText(k)})', id);
      }
    }
  }
  if (refused != null) {
    final why = refusedWhy ?? 'HTTP 400 API key not valid';
    return (false, '${failureMessage(why)}\nالمفتاح: $refused\nجوجل: $why', '');
  }
  return (
    false,
    'الموديل مش متاح على المفتاح ده: كل الموديلات اللي التطبيق يعرفها اترفضت (${gone.join('، ')}).\n'
        'حط الـ id اللي شايفه في AI Studio في خانة «الموديل» واضغط فحص تاني. المفتاح نفسه مش مرفوض.',
    ''
  );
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
    if (w.length < 4) return null;
    // A learned sentence may only be reused when it is the same sentence in substance:
    // same numbers, same length, near-total word overlap. Otherwise "ضيف ٢ شاي على ٣"
    // would replay a learned "ضيف ٢ قهوة على ٣" and quietly add the wrong item.
    final pNums = RegExp(r'\d+').allMatches(p).map((m) => m.group(0)).toSet();
    if (pNums.isNotEmpty) return null; // anything with a quantity is never fuzzy-matched
    Map<String, Object?>? best;
    var bestScore = 0.0;
    for (final r in all) {
      final phrase = '${r['phrase']}';
      final rNums = RegExp(r'\d+').allMatches(phrase).map((m) => m.group(0)).toSet();
      if (rNums.isNotEmpty || rNums != pNums) continue;
      final rw = _words(phrase);
      if (rw.isEmpty) continue;
      final inter = w.intersection(rw).length;
      final score = inter / (w.union(rw).length);
      if (score > bestScore) {
        bestScore = score;
        best = r;
      }
    }
    if (best == null || bestScore < 0.95) return null;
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
/// Words that only ever come up inside the cafe's work. If one of them is in the
/// sentence it is our business, whatever else it says.
const cafeWords = [
  'طاوله','طاولة','ترابيزه','ترابيزة','طربيزه','طلب','اطلب','ضيف','زود','شيل','الغي','حساب','فاتوره','فاتورة',
  'دفع','كاش','فيزا','كارت','درج','ورديه','وردية','شيفت','مبيعات','بيع','تقفيل','اقفل','قفل','صنف','اصناف','منيو',
  'قهوه','قهوة','شاي','مخزون','خامات','نواقص','بوفيه','مطبخ','كافيه','كافي','كاشير','بار','عصير','ساندوتش','اكل',
  'حلو','مياه','سيلف','سرفيس','خصم','تقرير','ملخص','مصروف','مصاريف','راتب','رواتب','مرتب','موظف','موظفين','خزنه',
  'خزنة','مورد','موردين','مشتريات','فواتير','فاتوره مورد','عميل','عملاء','جرد','ايجار','حجز','صلاحيه','صلاحية',
  'سعر','اسعار','منتجات','صناديق','تحصيل','اجمالي','صافي','ضريبه','ضريبة','طباعه','طباعة','طاولات','ترابيزات',
  'حسابها','حاسبها',
];

/// True only for something clearly outside the cafe: weather, football, news, code,
/// translation, general chit-chat. Everything else is let through to the model, because
/// refusing a real request to save one token is the worse mistake.
bool looksOutOfScope(String raw, List<String> items, List<String> tables) {
  final t = _n(raw);
  for (final w in cafeWords) {
    if (t.contains(_n(w))) return false;
  }
  for (final i in items) {
    final nm = _n(i);
    if (nm.length > 2 && t.contains(nm)) return false;
  }
  for (final x in tables) {
    final nm = _n(x);
    if (nm.length > 2 && t.contains(nm)) return false;
  }
  if (RegExp(r'\d').hasMatch(t)) return false; // numbers are always our business
  const outside = [
    'طقس','الجو','مطر','حراره','كوره','ماتش','مباراه','دوري','لاعب','فريق','اخبار','سياسه','رئيس','انتخابات',
    'فيلم','مسلسل','اغنيه','اغاني','موسيقي','كود','برمجه','بايثون','جافا','ترجمه','ترجم','قصيده','نكته',
    'فلسفه','دين','فتوي','سعر الدولار','العمله','بورصه','اسهم','بتاع مين','انت مين','اسمك ايه','عامل ايه',
  ];
  for (final w in outside) {
    if (t.contains(_n(w))) return true;
  }
  return false;
}

/// Kept for the older callers: a sentence is "in scope" unless it is clearly outside.
bool inScope(String raw, List<String> items, List<String> tables) => !looksOutOfScope(raw, items, tables);

Future<Map<String, dynamic>?> aiInterpret(String text, List<String> items, List<String> tables) async {
  final cfg = await AiConfig.load();
  if (!cfg.ready) return null;
  final id = cfg.resolvedFor(cfg.family);
  if (id.isEmpty) return null;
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
    r.headers..set('x-goog-api-key', cfg.keyFor(cfg.family).trim())..set('content-type', 'application/json');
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
  List<Map<String, Object?>> facts = [];
  List<String> voices = [];
  String voice = 'tts';
  bool loaded = false, hide = true, testing = false, testOk = false, saving = false;
  String testMsg = '';
  String savedKey = ''; // what is actually stored, so the test never lies about which key it used
  final gemmaKey = TextEditingController();
  final flashKey = TextEditingController();
  final Map<String, bool> secTesting = {};
  final Map<String, bool> secOk = {};
  final Map<String, String> secMsg = {};

  TextEditingController ctrlFor(String f) => f == 'gemma4' ? gemmaKey : flashKey;

  /// The exact model id he pastes from AI Studio. Saved with the section and tried first,
  /// so a model Google renamed is one paste away instead of a new build.
  final Map<String, TextEditingController> modelCtrl = {};
  TextEditingController modelFor(String f) => modelCtrl.putIfAbsent(f, () => TextEditingController());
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
    gemmaKey.text = cfg.sectionKeys['gemma4'] ?? '';
    flashKey.text = cfg.sectionKeys['gemini_flash'] ?? '';
    for (final f in AiConfig.families) {
      modelFor(f).text = cfg.sectionModels[f] ?? '';
    }
    for (final f in AiConfig.families) {
      final st = cfg.statusFor(f);
      secOk[f] = st['ok'] == true;
      secMsg[f] = '${st['msg'] ?? ''}';
    }
    aliases = await loadAliases();
    try {
      facts = await AgentMemory.all();
    } catch (_) {
      facts = [];
    }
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

  static String maskKey(String k) => maskKeyText(k);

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

  static String stamp(DateTime t) =>
      '${two(t.day)}/${two(t.month)} ${two(t.hour)}:${two(t.minute)}';

  String sectionTitle(String f) => f == 'gemma4' ? 'Gemma 4' : 'Gemini Flash';

  String sectionState(String f) {
    final st = cfg.statusFor(f);
    if (st.isEmpty) return 'لسه متجربش';
    final ok = st['ok'] == true;
    final model = '${st['model'] ?? ''}';
    final at = '${st['at'] ?? ''}';
    final reasonName = '${st['reason'] ?? ''}';
    final kind = AgentFail.values.firstWhere((e) => e.name == reasonName, orElse: () => AgentFail.other);
    final rest = '${st['rest_until'] ?? ''}';
    String restText() {
      final t = DateTime.tryParse(rest);
      if (t == null || !t.isAfter(DateTime.now().toUtc())) return '';
      final l = t.toLocal();
      return ' · بيرتاح لحد ${two(l.day)}/${two(l.month)} ${two(l.hour)}:${two(l.minute)}';
    }

    final bits = <String>[
      ok ? 'شغال' : failLabel(kind),
      if (model.isNotEmpty) model,
      if (at.isNotEmpty) 'آخر فحص $at',
      if (!ok) restText(),
    ];
    return bits.join(' · ');
  }

  Widget msgBox(bool ok, String msg) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: ok ? const Color(0xFF14361F) : const Color(0xFF3A1A17),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: ok ? const Color(0xFF7BD88F) : const Color(0xFFE07A70)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(ok ? Icons.check_circle : Icons.error_outline,
              color: ok ? const Color(0xFF7BD88F) : const Color(0xFFE07A70), size: 18),
          const SizedBox(width: 8),
          Expanded(
              child: Text(msg,
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: ok ? const Color(0xFF9BE8AC) : const Color(0xFFF0A79E)))),
        ]),
      );

  Widget _modelSection(String fam, String title, IconData icon) {
    final st = cfg.statusFor(fam);
    final hasStatus = st.isNotEmpty;
    final ok = st['ok'] == true;
    final live = cfg.family == fam;
    final reasonName = '${st['reason'] ?? ''}';
    final kind = AgentFail.values.firstWhere((e) => e.name == reasonName, orElse: () => AgentFail.other);
    // A busy model is not a dead key: each case gets its own word and its own colour.
    final chip = !hasStatus
        ? const Color(0xFF6B6B6B)
        : ok
            ? const Color(0xFF2E7D46)
            : kind == AgentFail.busy || kind == AgentFail.quota
                ? const Color(0xFFB07A1E)
                : kind == AgentFail.network
                    ? const Color(0xFF5A5A5A)
                    : const Color(0xFF9B3A32);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: .03),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: live ? const Color(0x99D4AF37) : const Color(0x33FFFFFF)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 16, color: gold),
          const SizedBox(width: 6),
          Text(title, style: const TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 13.5)),
          const SizedBox(width: 6),
          if (live)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: const Color(0x33D4AF37), borderRadius: BorderRadius.circular(20)),
              child: Text(live && hasStatus && !ok ? 'المستخدم دلوقتي · واقع' : 'المستخدم دلوقتي',
                  style: const TextStyle(fontSize: 9.5, color: Color(0xFFD4AF37))),
            ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: chip, borderRadius: BorderRadius.circular(20)),
            child: Text(hasStatus ? (ok ? 'شغال' : failLabel(kind)) : 'لسه متجربش',
                style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ]),
        const SizedBox(height: 4),
        Text(sectionState(fam), style: const TextStyle(color: Colors.white60, fontSize: 11)),
        const SizedBox(height: 6),
        TextField(
          controller: ctrlFor(fam),
          obscureText: hide,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: 'مفتاح $title (فاضي = المفتاح المشترك)',
            hintText: cfg.key.trim().isEmpty ? 'AIza...' : 'بيستخدم المفتاح المشترك',
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: modelFor(fam),
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: 'الموديل (اختياري)',
            hintText: cfg.resolvedFor(fam),
            helperText: 'الصق الـ id من AI Studio لو عايز موديل معين. فاضي = التطبيق يجرب اللي يعرفه.',
            helperMaxLines: 2,
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: secTesting[fam] == true ? null : () => saveSectionKey(fam),
              icon: const Icon(Icons.save_outlined, size: 16),
              label: const FittedBox(fit: BoxFit.scaleDown, child: Text('حفظ')),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: secTesting[fam] == true ? null : () => testSection(fam),
              icon: secTesting[fam] == true
                  ? const StaticSpinner(size: 14)
                  : const Icon(Icons.wifi_tethering, size: 16),
              label: FittedBox(fit: BoxFit.scaleDown, child: Text(secTesting[fam] == true ? 'بيفحص...' : 'فحص الاتصال')),
            ),
          ),
        ]),
        if ((cfg.sectionKeys[fam] ?? '').trim().isNotEmpty && cfg.key.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: OutlinedButton.icon(
              onPressed: secTesting[fam] == true ? null : () => useSharedKey(fam),
              icon: const Icon(Icons.key_outlined, size: 16),
              label: const FittedBox(fit: BoxFit.scaleDown, child: Text('استخدم المفتاح المشترك')),
            ),
          ),
        if ((secMsg[fam] ?? '').isNotEmpty) msgBox(secOk[fam] == true, secMsg[fam]!),
      ]),
    );
  }

  /// Drops this model's own key so it falls back to the shared one. The other section keeps
  /// its own key: this only clears the field for this model.
  Future<void> useSharedKey(String fam) async {
    final fresh = await AiConfig.load();
    await fresh.saveSection(fam, key: '');
    ctrlFor(fam).clear();
    if (!mounted) return;
    setState(() {
      secOk[fam] = false;
      secMsg[fam] = 'شال مفتاح القسم ده. بقى بيستخدم المفتاح المشترك (${maskKeyText(fresh.key)}). اضغط «فحص الاتصال» عشان نتأكد.';
    });
  }

  /// Saves this model's own key. Never reads or writes the other model's key, and never
  /// waits for a test.
  Future<void> saveSectionKey(String fam) async {
    final typed = ctrlFor(fam).text.trim();
    final modelTyped = modelFor(fam).text.trim();
    setState(() => secMsg[fam] = '');
    await cfg.saveSection(fam, key: typed, model: modelTyped.isEmpty ? null : modelTyped);
    if (!mounted) return;
    final effective = cfg.keyFor(fam);
    setState(() {
      secOk[fam] = effective.isNotEmpty;
      secMsg[fam] = effective.isEmpty
          ? 'مفيش مفتاح للقسم ده ولا مفتاح مشترك. حط مفتاح هنا أو فوق في المشترك.'
          : typed.isEmpty
              ? 'اتحفظ: القسم ده بيستخدم المفتاح المشترك (${maskKey(cfg.key)}). اضغط «فحص الاتصال» عشان نتأكد.'
              : 'اتحفظ مفتاح ${sectionTitle(fam)} (${maskKey(typed)}). اضغط «فحص الاتصال» عشان نتأكد إنه شغال.';
    });
    toast(context, 'اتحفظ', ok: effective.isNotEmpty);
  }

  /// Tests this model only, and keeps the result on the section (survives leaving the
  /// screen), so he can see which of the two is the broken one.
  Future<void> testSection(String fam) async {
    final typed = ctrlFor(fam).text.trim();
    final fresh = await AiConfig.load();
    final effective = fresh.keyFor(fam);
    if (effective.isEmpty) {
      setState(() {
        secOk[fam] = false;
        secMsg[fam] = 'مفيش مفتاح محفوظ للقسم ده ولا مشترك. احفظ مفتاح الأول.';
      });
      return;
    }
    final own = (fresh.sectionKeys[fam] ?? '').trim();
    final unsaved = typed.isNotEmpty && typed != own;
    final note = unsaved ? 'بفحص المفتاح المحفوظ (${maskKey(own.isEmpty ? effective : own)}) — اللي في الخانة لسه متحفظش.\n' : '';
    setState(() {
      secTesting[fam] = true;
      secMsg[fam] = '';
    });
    final ownKey = (fresh.sectionKeys[fam] ?? '').trim();
    final altKey = ownKey.isNotEmpty ? fresh.key.trim() : '';
    final (ok, msg, testedId) = await testAiConnection(effective, fam, model: fresh.resolvedFor(fam), altKey: altKey);
    final String? id = ok ? testedId : null;
    final at = stamp(DateTime.now());
    await cfg.saveSection(fam,
        model: id,
        status: {
          'ok': ok,
          'model': id ?? '',
          'at': at,
          'msg': ok ? 'اتوصلنا بـ ${id ?? ''}' : msg,
          'reason': ok ? '' : classifyFailure(msg).name,
        });
    if (!mounted) return;
    setState(() {
      secTesting[fam] = false;
      secOk[fam] = ok;
      secMsg[fam] = note +
          (ok
              ? 'تمام! ${sectionTitle(fam)} شغال.\nالموديل: ${id ?? cfg.resolvedFor(fam)}\nآخر فحص: $at'
              : '${failureMessage(msg)}\nجوجل: $msg') +
          (ok || altKey.isEmpty ? '' : '\n\nالقسم ده فيه مفتاح خاص بيه ومرفوض. جرّب «استخدم المفتاح المشترك» تحت.');
    });
    toast(context, ok ? '${sectionTitle(fam)}: الاتصال نجح' : '${sectionTitle(fam)}: الاتصال فشل', ok: ok);
  }

  @override
  Widget build(BuildContext c) {
    if (!loaded) return const Center(child: StaticSpinner(size: 26));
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
          subtitle: Text(cfg.ready
              ? 'شغال دلوقتي بـ ${cfg.familyLabel}${cfg.resolvedFor(cfg.family).isEmpty ? '' : ' (${cfg.resolvedFor(cfg.family)})'}'
              : 'محتاج مفتاح محفوظ للموديل المختار'),
          value: cfg.on,
          onChanged: (v) async {
            setState(() => cfg.on = v);
            await cfg.save();
          }),
      const SizedBox(height: 6),
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0x22D4AF37),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0x66D4AF37)),
        ),
        child: Row(children: [
          const Icon(Icons.play_circle_outline, size: 18, color: gold),
          const SizedBox(width: 8),
          Expanded(
              child: Text(
                  'القهوجي بيستخدم دلوقتي: ${cfg.familyLabel}${cfg.resolvedFor(cfg.family).isEmpty ? ' (لسه مفيش موديل متأكد منه)' : ' — ${cfg.resolvedFor(cfg.family)}'}',
                  style: const TextStyle(fontSize: 12.5, height: 1.4, fontWeight: FontWeight.bold))),
        ]),
      ),
      const SizedBox(height: 8),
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
        onSelectionChanged: (sel) async {
          setState(() {
            cfg.family = sel.first;
            testMsg = '';
          });
          await putSetting('ai_family', cfg.family);
          await cfg.save();
        },
      ),
      const SizedBox(height: 6),
      Text('Gemma 4: ليمت يومي كبير جداً ومناسب للكافيه. Gemini Flash: فهم عربي أحسن شوية وليمت أقل. القهوجي بيشتغل بواحد بس في المرة، واللي تختاره فوق هو اللي بيستخدمه.',
          style: TextStyle(color: Colors.white54, fontSize: 11.5, height: 1.4)),
      const SizedBox(height: 12),
      const Text('طريقة الربط في ٣ خطوات', style: TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 14)),
      const SizedBox(height: 8),
      SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: testing ? null : openConnectPage,
          icon: const Icon(Icons.open_in_new, size: 18),
          label: const FittedBox(fit: BoxFit.scaleDown, child: Text('١. ربط جوجل (افتح صفحة المفاتيح)')),
        ),
      ),
      const SizedBox(height: 4),
      const Text('هيفتح لك صفحة مفاتيح جوجل في المتصفح. اعمل مفتاح، انسخه، وارجع للتطبيق تاني.',
          style: TextStyle(color: Colors.white60, fontSize: 11.5, height: 1.4)),
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .03),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0x44D4AF37)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('المفتاح المشترك (اختياري)', style: TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 13.5)),
          const SizedBox(height: 2),
          const Text('لو المفتاح واحد للحالتين، حطه هنا مرة واحدة. أي قسم فاضي بيستخدمه. لو حطيت مفتاح جوه قسم، هو اللي يغلب.',
              style: TextStyle(color: Colors.white54, fontSize: 11, height: 1.4)),
          const SizedBox(height: 6),
          TextField(
            controller: key,
            obscureText: hide,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: 'المفتاح المشترك',
              hintText: 'AIza...',
              isDense: true,
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(tooltip: 'لصق', icon: const Icon(Icons.content_paste), onPressed: testing ? null : pasteKey),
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
              child: FilledButton.icon(
                onPressed: saving || testing ? null : saveKey,
                icon: saving
                    ? const StaticSpinner(size: 16)
                    : const Icon(Icons.save_outlined, size: 18),
                label: const FittedBox(fit: BoxFit.scaleDown, child: Text('حفظ المفتاح المشترك')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: testing ? null : pasteKey,
                icon: const Icon(Icons.content_paste, size: 18),
                label: const FittedBox(fit: BoxFit.scaleDown, child: Text('لصق')),
              ),
            ),
          ]),
          if (testMsg.isNotEmpty) ...[
            const SizedBox(height: 8),
            msgBox(testOk, testMsg),
          ],
        ]),
      ),
      const SizedBox(height: 12),
      _modelSection('gemma4', 'Gemma 4', Icons.bolt),
      const SizedBox(height: 10),
      _modelSection('gemini_flash', 'Gemini Flash', Icons.auto_awesome),
      const SizedBox(height: 6),
      const Text('كل قسم بيتحفظ لوحده وبيتفحص لوحده: حفظ Gemma مش بيلمس Flash والعكس، وفشل واحد مبيخليش التاني يبان بايظ. المفتاح بيتحفظ على الموبايل ده بس، ومش بيتزامن ومش جوه التطبيق.',
          style: TextStyle(color: Colors.white54, fontSize: 11.5, height: 1.4)),
      const SizedBox(height: 8),
      const SizedBox(height: 4),
      const Text('القهوجي بقى ذكاء اصطناعي بس: مفيش قواعد محلية بتحكم الرد، فكل جملة بتروح للموديل.',
          style: TextStyle(color: Colors.white54, fontSize: 11.5, height: 1.4)),
      const Divider(height: 30),
      Row(children: [
        const Icon(Icons.menu_book_outlined, size: 17, color: gold),
        const SizedBox(width: 6),
        const Expanded(
            child: Text('اللي القهوجي اتعلمه من كلامك', style: TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 15))),
        if (facts.isNotEmpty)
          TextButton(
            onPressed: () async {
              await AgentMemory.clear();
              final f = await AgentMemory.all();
              if (mounted) setState(() => facts = f);
            },
            child: const Text('مسح الكل'),
          ),
      ]),
      const Text('دي خلفية بيساعد بيها نفسه في الردود، مش قواعد بتمنع رد. أي حاجة تقولها بعد كده تغلبها.',
          style: TextStyle(color: Colors.white54, fontSize: 11, height: 1.4)),
      if (facts.isEmpty)
        const Padding(padding: EdgeInsets.all(10), child: Text('لسه مفيش حاجة.', style: TextStyle(color: Colors.white60))),
      for (final f in facts)
        ListTile(
          dense: true,
          leading: Icon(
              '${f['kind']}' == 'term'
                  ? Icons.translate
                  : '${f['kind']}' == 'name'
                      ? Icons.person_outline
                      : '${f['kind']}' == 'correction'
                          ? Icons.edit_note
                          : Icons.info_outline,
              size: 18,
              color: gold),
          title: Text('${f['text']}', style: const TextStyle(fontSize: 12.5)),
          subtitle: Text('${f['source'] ?? ''} · ${'${f['updated_at'] ?? ''}'.split('T').first}',
              style: const TextStyle(fontSize: 10.5)),
          trailing: IconButton(
              icon: const Icon(Icons.delete_outline, size: 18),
              onPressed: () async {
                await AgentMemory.forget(int0(f['id']));
                final list = await AgentMemory.all();
                if (mounted) setState(() => facts = list);
              }),
        ),
    ]);
  }
}
