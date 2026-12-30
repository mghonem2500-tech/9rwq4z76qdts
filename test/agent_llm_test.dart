import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'package:cafe_cashier/agent_llm.dart';
import 'package:cafe_cashier/agent_memory.dart';
import 'package:cafe_cashier/agent_tools.dart';
import 'package:cafe_cashier/assistant_ai.dart'
    show
        AgentFail,
        AiConfig,
        AiProbe,
        classifyFailure,
        failureMessage,
        googleError,
        knownFlashModels,
        modelCandidates,
        pickFlash,
        pickGemma,
        testAiConnection;
import 'package:cafe_cashier/home.dart' show Prefs;
import 'package:cafe_cashier/pages3.dart' show putSetting;
import 'package:cafe_cashier/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

// The model-facing layer: every tool the app can run must be declared to the model with
// the same name and the same parameters, streaming arguments must merge, and a turn must
// never run a tool that changes data without the user's yes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUpAll(() async {
    open.overrideFor(OperatingSystem.linux, () => DynamicLibrary.open('libsqlite3.so.0'));
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    dir = Directory.systemTemp.createTempSync('cafe-llm');
    final path = '${dir.path}/cafe.db';
    await Db.createEmptyFromSchema(path, File('assets/schema.sql').readAsStringSync());
    await Db.openAt(path, freshSeed: true);
  });

  test('every tool is declared to the model, with its parameters', () {
    final decls = toolDeclarations();
    expect(decls.length, AgentTools.all.length);
    for (final t in AgentTools.all) {
      final d = decls.firstWhere((x) => x['name'] == t.name, orElse: () => <String, dynamic>{});
      expect(d['name'], t.name, reason: 'tool ${t.name} is missing from the declarations');
      expect('${d['description']}'.trim().isNotEmpty, true);
      if (t.params.isEmpty) {
        // a tool that takes nothing sends no schema at all
        expect(d.containsKey('parameters'), isFalse, reason: 'tool ${t.name} should have no parameters');
        continue;
      }
      final params = d['parameters'] as Map<String, dynamic>;
      final props = params['properties'] as Map<String, dynamic>;
      expect(props.keys.toSet(), t.params.keys.toSet(), reason: 'tool ${t.name} params drift');
      expect((params['required'] as List).toSet(), t.params.keys.toSet());
    }
  });

  test('the declaration types match the app types', () {
    final decls = {for (final d in toolDeclarations()) d['name']: d};
    Map<String, dynamic> props(String name) =>
        (decls[name]!['parameters'] as Map<String, dynamic>)['properties'] as Map<String, dynamic>;
    expect((props('add_items')['lines'] as Map)['type'], 'ARRAY');
    expect(((props('add_items')['lines'] as Map)['items'] as Map)['type'], 'OBJECT');
    expect((props('add_expense')['amount'] as Map)['type'], 'NUMBER');
    expect((props('open_table')['table'] as Map)['type'], 'STRING');
  });

  test('streaming function arguments merge instead of overwriting', () {
    final first = <String, dynamic>{'table': 'table3'};
    final second = <String, dynamic>{'lines': [{'item': 'قهوة', 'qty': 2}]};
    final merged = mergeArgs(first, second);
    expect(merged['table'], 'table3');
    expect((merged['lines'] as List).length, 1);

    // a later chunk that only fills a field must not wipe the earlier ones
    final a = <String, dynamic>{'customer': 'أحمد', 'table': 'table1'};
    final b = <String, dynamic>{'customer': ''};
    expect(mergeArgs(a, b)['customer'], 'أحمد');

    // a longer list wins, a shorter one is a partial echo and is ignored
    final l1 = <String, dynamic>{'lines': [{'item': 'شاي', 'qty': 1}, {'item': 'قهوة', 'qty': 1}]};
    final l2 = <String, dynamic>{'lines': [{'item': 'شاي', 'qty': 1}]};
    expect((mergeArgs(l1, l2)['lines'] as List).length, 2);
  });

  test('a tool that changes data is never run without the user', () async {
    final chat = AgentChat();
    expect(chat.pending, null);
    expect(chat.steps, isEmpty);
    // the model's own sentence is not a permission slip: without a proposal there is
    // nothing to confirm and the turn does nothing.
    final none = await chat.confirm();
    expect(none, null);
    // every tool that moves money or closes something waits for the user; the rest
    // (reading, opening a table, naming its customer) run straight away.
    const mustAsk = {
      'add_items',
      'remove_item',
      'close_table',
      'open_shift',
      'close_shift',
      'add_expense',
      'pay_salary',
      'edit_price',
      'add_customer',
      'treasury_add',
      'pay_supplier',
      'new_purchase_invoice',
      'add_product',
      'mark_prepared',
      'set_stock',
      'set_permission',
      'set_shop_name',
      'set_tax',
      'set_receipt_footer',
      'start_rental',
      'adjust_stock',
      'staff_consumption',
      'sales_return',
    };
    for (final t in AgentTools.all) {
      expect(t.needsConfirm, mustAsk.contains(t.name), reason: 'needsConfirm wrong for ${t.name}');
    }
    for (final n in mustAsk) {
      expect(AgentTools.byName(n), isNotNull, reason: '$n is gone');
    }
  });

  test('the prompt keeps the assistant inside the cashier', () {
    final p = agentSystemPrompt('محمد', const ['view_pos']);
    expect(p.contains('كافيه فلوتر'), true);
    expect(p.contains('محمد'), true);
    expect(p.contains('ممنوع تخترع'), true);
    expect(p.contains('view_pos'), true);
  });

  test('the Flash model is picked from what Google serves today', () {
    // the list Google returns for a normal key (a real subset, as of the ids the docs list)
    const ids = [
      'gemini-2.5-flash',
      'gemini-2.5-flash-image',
      'gemini-2.5-flash-lite',
      'gemini-2.5-flash-preview-tts',
      'gemini-3.1-flash-lite',
      'gemini-3.5-flash-lite',
      'gemini-3.6-flash',
      'gemini-3.8-flash',
      'gemini-3.8-flash-tts',
      'gemini-flash-latest',
      'gemini-3.8-pro',
    ];
    expect(pickFlash(ids), 'gemini-flash-latest');
    // without the alias the newest numbered flash wins, never a lite/tts/image one
    final noAlias = [for (final i in ids) if (i != 'gemini-flash-latest') i];
    expect(pickFlash(noAlias), 'gemini-3.8-flash');
    // a key with only a lite flash still gets a working model rather than an error
    expect(pickFlash(const ['gemini-3.5-flash-lite']), 'gemini-3.5-flash-lite');
    // a key with no flash at all is reported, not faked
    expect(pickFlash(const ['gemini-3.8-pro', 'gemma-4-26b-a4b-it']), null);
    expect(pickGemma(const ['gemini-3.8-flash', 'gemma-4-26b-a4b-it']), 'gemma-4-26b-a4b-it');
  });

  test('a Google error is shown in Google\'s own words', () {
    const body = '{"error":{"code":404,"message":"models/gemini-3.5-flash is not found for API version v1beta, or is not supported for generateContent.","status":"NOT_FOUND"}}';
    final msg = googleError(body, 404);
    expect(msg.contains('is not found for API version v1beta'), isTrue);
    expect(msg.contains('HTTP 404'), isTrue);
    // a non-JSON body still gives something readable instead of an empty string
    expect(googleError('gateway timeout', 504).contains('gateway timeout'), isTrue);
  });

  test('a quota failure on the chosen model fails over and rests it', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', 'gemini-3.8-flash');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      if (id.contains('flash')) {
        chat.lastError = 'You exceeded your current quota, please check your plan (HTTP 429)';
        return AgentRound.fail();
      }
      onText?.call('تمام يا معلمي');
      return AgentRound(text: 'تمام يا معلمي');
    });
    final turn = await chat.ask('افتح تربيزة');
    expect(turn, isNotNull, reason: 'the other model must answer instead of failing');
    expect(turn!.text, 'تمام يا معلمي');
    expect(turn.answeredBy, 'Gemma 4');
    final cfg = await AiConfig.load();
    expect(AgentChat.resting(cfg, 'gemini_flash'), isTrue, reason: 'a quota failure rests until the next day');
    expect('${cfg.statusFor('gemini_flash')['reason']}', 'quota');
    expect(AgentChat.resting(cfg, 'gemma4'), isFalse, reason: 'the working model is not punished');
  });

  test('a 404 on the saved id walks the built-in table, with no list call', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', 'gemini-3.5-flash');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    final asked = <String>[];
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      asked.add(id);
      if (id == 'gemini-3.5-flash') {
        chat.lastError = 'models/gemini-3.5-flash is not found for API version v1beta (HTTP 404)';
        return AgentRound.fail();
      }
      return AgentRound(text: 'ماشي');
    });
    final turn = await chat.ask('كاش الدرج كام');
    expect(turn, isNotNull);
    expect(asked.first, 'gemini-3.5-flash', reason: 'the saved id is always tried first');
    expect(asked.length, 2, reason: 'one dead id, then the next id this build knows');
    expect(asked[1], knownFlashModels.first);
    final cfg = await AiConfig.load();
    expect(cfg.resolvedFor('gemini_flash'), knownFlashModels.first,
        reason: 'the id that answered is the one saved for next time');
  });

  test('when every known id is gone the other model answers', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', 'gemini-9-nope');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      if (id.contains('gemma')) return AgentRound(text: 'أهلاً');
      chat.lastError = 'models/$id is not found for API version v1beta (HTTP 404)';
      return AgentRound.fail();
    });
    final turn = await chat.ask('كاش الدرج كام');
    expect(turn, isNotNull);
    expect(turn!.answeredBy, 'Gemma 4');
  });

  test('the connection test is a real round trip and never lists models', () async {
    final asked = <String>[];
    AiProbe.send = (id, key, body) async {
      asked.add(id);
      return (200, '{"candidates":[{"content":{"parts":[{"text":"تمام"}]}}]}');
    };
    final (ok, msg, id) = await testAiConnection('AQ.test-key', 'gemini_flash');
    AiProbe.send = null;
    expect(ok, isTrue, reason: 'the probe answered, so the model works');
    expect(id, knownFlashModels.first);
    expect(asked.length, 1, reason: 'one generateContent and nothing else');
    expect(asked.first.contains('models?'), isFalse);
    expect(msg.contains('قائمة الموديلات'), isFalse, reason: 'the list is not part of the test');
  });

  test('a 404 walks the table; only a socket failure says no network', () async {
    final asked = <String>[];
    AiProbe.send = (id, key, body) async {
      asked.add(id);
      if (id == 'gemini-9-nope') {
        return (404, '{"error":{"message":"models/gemini-9-nope is not found for API version v1beta","code":404}}');
      }
      return (200, '{"candidates":[{"content":{"parts":[{"text":"تمام"}]}}]}');
    };
    final (ok, msg, id) = await testAiConnection('AQ.test-key', 'gemini_flash', model: 'gemini-9-nope');
    expect(ok, isTrue);
    expect(id, knownFlashModels.first);
    expect(asked.first, 'gemini-9-nope');
    expect(asked.length, 2);
    AiProbe.send = (id, key, body) async => throw const SocketException('failed host lookup');
    final (ok2, msg2, _) = await testAiConnection('AQ.test-key', 'gemini_flash');
    AiProbe.send = null;
    expect(ok2, isFalse);
    expect(classifyFailure(msg2), AgentFail.network);
    expect(msg2.contains('مفيش نت'), isTrue);
  });

  test('a refused section key is retried with the shared key', () async {
    AiProbe.send = (id, key, body) async {
      if (key == 'AQ.bad') {
        return (400, '{"error":{"message":"API key not valid. Please pass a valid API key.","code":400}}');
      }
      return (200, '{"candidates":[{"content":{"parts":[{"text":"تمام"}]}}]}');
    };
    final (ok, msg, id) = await testAiConnection('AQ.bad', 'gemini_flash', altKey: 'AQ.good');
    AiProbe.send = null;
    expect(ok, isTrue, reason: 'the shared key works, so the model is not broken');
    expect(id, knownFlashModels.first);
    expect(msg.contains('بمفتاح تاني'), isTrue, reason: 'it must say the section key was the refused one');
  });

  test('a refused key on the selected model fails over to the other model', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_key_flash', '');
    await Db.setKv('ai_model_flash', knownFlashModels.first);
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      if (id.contains('gemma')) return AgentRound(text: 'أهلاً');
      chat.lastError = 'API key not valid. Please pass a valid API key. (HTTP 400)';
      return AgentRound.fail();
    });
    final turn = await chat.ask('كاش الدرج كام');
    expect(turn, isNotNull, reason: 'a refused key on Flash must not stop the request');
    expect(turn!.answeredBy, 'Gemma 4');
    final cfg = await AiConfig.load();
    expect('${cfg.statusFor('gemini_flash')['reason']}', 'notFound',
        reason: 'a 400 API_KEY_INVALID is a model refusal, so it walks and falls over');
  });

  test('a 400 API_KEY_INVALID on the first id walks to the next id', () async {
    final asked = <String>[];
    AiProbe.send = (id, key, body) async {
      asked.add(id);
      if (id == knownFlashModels.first) {
        return (400, '{"error":{"message":"API key not valid. Please pass a valid API key.","code":400}}');
      }
      return (200, '{"candidates":[{"content":{"parts":[{"text":"تمام"}]}}]}');
    };
    final (ok, msg, id) = await testAiConnection('AQ.same', 'gemini_flash');
    AiProbe.send = null;
    expect(ok, isTrue, reason: 'the next id answered, so the model is not broken');
    expect(id, knownFlashModels[1]);
    expect(asked.length, 2);
    expect(msg.contains('المفتاح مرفوض'), isFalse, reason: 'never blame the key for a model refusal');
  });

  test('a manual model id from the field is tried first', () async {
    final asked = <String>[];
    AiProbe.send = (id, key, body) async {
      asked.add(id);
      return (200, '{"candidates":[{"content":{"parts":[{"text":"تمام"}]}}]}');
    };
    final (ok, msg, id) = await testAiConnection('AQ.same', 'gemini_flash', model: 'gemini-9.9-flash');
    AiProbe.send = null;
    expect(ok, isTrue);
    expect(id, 'gemini-9.9-flash');
    expect(asked.first, 'gemini-9.9-flash', reason: 'what he pasted wins over the table');
  });

  test('a genuine 401 still says the key is refused', () async {
    AiProbe.send = (id, key, body) async =>
        (401, '{"error":{"message":"Request had invalid authentication credentials.","code":401}}');
    final (ok, msg, _) = await testAiConnection('AQ.bad', 'gemini_flash', altKey: 'AQ.other');
    AiProbe.send = null;
    expect(ok, isFalse);
    expect(classifyFailure(msg), AgentFail.auth);
    expect(msg.contains('المفتاح مرفوض'), isTrue);
  });

  test('the chat tries the other stored key before giving up on a model', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'good-key');
    await Db.setKv('ai_key_flash', 'bad-key');
    await Db.setKv('ai_model_flash', knownFlashModels.first);
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    final keys = <String>[];
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      keys.add(key);
      if (key == 'bad-key') {
        chat.lastError = 'Request had invalid authentication credentials. (HTTP 401)';
        return AgentRound.fail();
      }
      return AgentRound(text: 'ماشي');
    });
    final turn = await chat.ask('كاش الدرج كام');
    expect(turn, isNotNull, reason: 'the shared key still works');
    expect(keys.first, 'bad-key', reason: 'the section key is tried first');
    expect(keys.contains('good-key'), isTrue, reason: 'then the shared key, before the other model');
    expect(turn!.answeredBy, null, reason: 'the same model answered, so no failover happened');
  });

  test('no code path puts an API key in a URL', () {
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        if (RegExp(r'[?&]key=').hasMatch(code) || RegExp(r'api[_-]?key=').hasMatch(code)) {
          hits.add('${f.path}:${i + 1}');
        }
      }
    }
    expect(hits, isEmpty, reason: 'the key travels in x-goog-api-key only:\n${hits.join('\n')}');
  });

  test('a refused key says the key is refused, never no network', () async {
    AiProbe.send = (id, key, body) async =>
        (403, '{"error":{"message":"API key not valid. Please pass a valid API key.","code":403}}');
    final (ok, msg, _) = await testAiConnection('AQ.bad', 'gemini_flash');
    AiProbe.send = null;
    expect(ok, isFalse);
    expect(classifyFailure(msg), AgentFail.auth);
    expect(msg.contains('المفتاح مرفوض'), isTrue);
  });

  test('the chat starts from the built-in table when nothing is saved', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', '');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    await Db.update('settings', {'value': ''}, '`key`=?', ['ai_model_id']);
    final asked = <String>[];
    final chat = AgentChat(streamer: (key, id, onText) async {
      asked.add(id);
      return AgentRound(text: 'تمام');
    });
    final turn = await chat.ask('كاش الدرج كام');
    expect(turn, isNotNull);
    expect(asked.first, knownFlashModels.first, reason: 'no list call, the table is the answer');
  });

  test('both models failing gives Google\'s words and no fake answer', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', 'gemini-3.8-flash');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      chat.lastError = 'API key not valid. Please pass a valid API key. (HTTP 400)';
      return AgentRound.fail();
    });
    final turn = await chat.ask('افتح تربيزة');
    expect(turn, null, reason: 'no answer is invented when every model fails');
    expect('${chat.lastError}'.contains('API key not valid'), isTrue);
    expect(isQuotaFailure('${chat.lastError}'), isFalse, reason: 'a bad key is not a quota problem');
  });

  test('nothing local answers a sentence any more', () async {
    // the assistant path must be AI only: this fails the moment a rule is put back in front
    final src = File('lib/assistant.dart').readAsStringSync();
    final at = src.indexOf('Future<void> handle(String t) async {');
    expect(at, greaterThan(0));
    final body = src.substring(at, src.indexOf('/// Not understood', at));
    expect(body.contains('toolTurn'), isTrue, reason: 'the model path must be the one that answers');
    expect(body.contains('parseCommand'), isFalse, reason: 'a local rule was put back in front of the model');
    expect(body.contains('learnedCommand'), isFalse, reason: 'a learned phrase was put back in front of the model');
    expect(body.contains('aiCommand'), isFalse, reason: 'the old JSON-intent path is back');
    expect(body.contains('Prefs.offline'), isTrue, reason: 'offline must be refused plainly');
  });

  test('offline refuses with a message and never calls the model', () async {
    await putSetting('ai_enabled', '1');
    await Db.setKv('ai_key', 'test-key');
    var called = false;
    final chat = AgentChat(streamer: (key, id, onText) async {
      called = true;
      return AgentRound(text: 'مش المفروض نوصل هنا');
    });
    Prefs.offline.value = true;
    final cfg = await AiConfig.load();
    expect(cfg.ready, isFalse, reason: 'offline means the model is off');
    final turn = await chat.ask('كاش الدرج كام');
    expect(turn, null);
    expect(called, isFalse, reason: 'no network call at all when offline');
    Prefs.offline.value = false;
  });

  test('a write the model asks for still waits for the card', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemma4');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    await Db.d.rawDelete('DELETE FROM orders');
    final call = {
      'name': 'add_items',
      'args': {
        'table': '3',
        'lines': [
          {'item': 'قهوة', 'qty': 1}
        ]
      }
    };
    final chat = AgentChat(streamer: (key, id, onText) async => AgentRound(
          calls: [call],
          modelParts: [
            {'functionCall': call}
          ],
        ));
    final turn = await chat.ask('ضيف قهوة على ٣');
    expect(turn, isNotNull);
    expect(turn!.proposal, isNotNull, reason: 'the model cannot write on its own');
    expect(turn.proposal!.tool, 'add_items');
    expect(await Db.q('SELECT * FROM orders'), isEmpty, reason: 'nothing is written before the user taps');
  });

  test('a busy model is retried once and then answers', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', 'gemini-3.8-flash');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    var calls = 0;
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      calls++;
      if (calls == 1) {
        chat.lastError = 'The model is overloaded. Please try again later. (HTTP 503)';
        return AgentRound.fail();
      }
      return AgentRound(text: 'تمام');
    });
    final turn = await chat.ask('كاش الدرج كام');
    expect(turn, isNotNull, reason: 'one retry must save a busy model');
    expect(turn!.answeredBy, null, reason: 'the chosen model answered after the retry');
    expect(calls, 2);
  });

  test('busy on the chosen model hands over to the other one', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', 'gemini-3.8-flash');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      if (id.contains('flash')) {
        chat.lastError = 'This model is currently experiencing high demand. (HTTP 503)';
        return AgentRound.fail();
      }
      return AgentRound(text: 'ماشي يا معلمي');
    });
    final turn = await chat.ask('المبيعات النهاردة كام');
    expect(turn, isNotNull);
    expect(turn!.answeredBy, 'Gemma 4');
    expect(turn.text, 'ماشي يا معلمي');
    expect(chat.lastModel, 'Gemma 4', reason: 'the attribution under the reply names the model that answered');
  });

  test('both busy says busy, not a rejected key', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', 'gemini-3.8-flash');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      chat.lastError = 'This model is currently experiencing high demand. (HTTP 503)';
      return AgentRound.fail();
    });
    final turn = await chat.ask('كاش الدرج');
    expect(turn, null);
    final msg = failureMessage('${chat.lastError}');
    expect(msg.contains('مشغول'), isTrue, reason: 'a busy model must be called busy');
    expect(msg.contains('المفتاح'), isFalse, reason: 'a busy model is never blamed on the key');
    expect(classifyFailure('${chat.lastError}').name, 'busy');
  });

  test('a rejected key says so, and only then', () {
    // A 401 is the key itself being refused. A 400 API_KEY_INVALID is Google refusing a
    // model id for this key, which is walkable and must never read as a bad key.
    const unauth = 'Request had invalid authentication credentials. (HTTP 401)';
    expect(classifyFailure(unauth).name, 'auth');
    expect(failureMessage(unauth).contains('المفتاح مرفوض'), isTrue);
    const modelRefused = 'API key not valid. Please pass a valid API key. (HTTP 400)';
    expect(classifyFailure(modelRefused).name, 'notFound',
        reason: 'a 400 API_KEY_INVALID is a model refusal, so it walks the table');
    expect(failureMessage(modelRefused).contains('المفتاح مرفوض'), isFalse);
    expect(classifyFailure('RESOURCE_EXHAUSTED: quota exceeded (HTTP 429)').name, 'quota');
    expect(classifyFailure('model is overloaded (HTTP 503)').name, 'busy');
    expect(classifyFailure('مش قادر أوصل بجوجل. اتأكد من النت.').name, 'network');
  });

  test('an order sentence sent while the chosen model is busy still gets a real answer', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemini_flash');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_flash', 'gemini-3.8-flash');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    await Db.d.rawDelete('DELETE FROM orders');
    late AgentChat chat;
    chat = AgentChat(streamer: (key, id, onText) async {
      if (id.contains('flash')) {
        chat.lastError = 'This model is currently experiencing high demand. (HTTP 503)';
        return AgentRound.fail();
      }
      final call = {
        'name': 'add_items',
        'args': {
          'table': '3',
          'lines': [
            {'item': 'قهوة', 'qty': 2}
          ]
        }
      };
      onText?.call('هضيف ٢ قهوة على ترابيزة ٣.');
      return AgentRound(text: 'هضيف ٢ قهوة على ترابيزة ٣.', calls: [call], modelParts: [
        {'functionCall': call}
      ]);
    });
    final turn = await chat.ask('ضيف ٢ قهوة على ترابيزة ٣');
    expect(turn, isNotNull, reason: 'the chat must fail over, not just the settings test');
    expect(turn!.answeredBy, 'Gemma 4');
    expect(turn.text, isNotEmpty);
    expect(turn.proposal, isNotNull, reason: 'the order still stops at the confirm card');
    expect(turn.proposal!.tool, 'add_items');
    expect(await Db.q('SELECT * FROM orders'), isEmpty, reason: 'nothing is written before the tap');
  });

  test('the request carries only the tools and the recent turns it needs', () {
    final plain = toolsForSentence('كاش الدرج كام');
    final all = toolDeclarations();
    expect(plain.length, lessThan(all.length), reason: 'a plain question must not ship all 54 tools');
    expect(plain.any((t) => t['name'] == 'drawer_cash'), isTrue);
    final supplier = toolsForSentence('عليا كام لمورد الخير');
    expect(supplier.any((t) => t['name'] == 'supplier_balance' || t['name'] == 'unpaid_invoices'), isTrue);
    final salary = toolsForSentence('اصرف راتب أحمد');
    expect(salary.any((t) => t['name'] == 'pay_salary'), isTrue);
    // nothing recognised: everything goes, so a tool is never lost
    expect(toolsForSentence('حاجة غريبة خالص').length, all.length);
    // an action word with no known family also gets everything
    expect(toolsForSentence('اعمل حاجة ب ٢٠٠').length, all.length);
  });

  test('only the recent turns go back to the model', () async {
    final chat = AgentChat();
    for (var i = 0; i < 20; i++) {
      chat.contents.add({
        'role': i.isEven ? 'user' : 'model',
        'parts': [
          {'text': 'turn $i'}
        ]
      });
    }
    final sent = chat.recentContents();
    expect(sent.length, lessThanOrEqualTo(8));
    expect('${(sent.last['parts'] as List).first['text']}', 'turn 19', reason: 'the newest turn is always kept');
  });

  test('talk stays talk: no tools offered, nothing written', () async {
    await Db.setKv('ai_status_flash', '');
    await Db.setKv('ai_status_gemma', '');
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemma4');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    await Db.d.rawDelete('DELETE FROM orders');
    expect(classifyIntent('الجو عامل ايه النهاردة'), AgentIntent.chat);
    expect(classifyIntent('جاهز'), AgentIntent.ambiguous);
    expect(classifyIntent('ضيف ٢ قهوة على ٣'), AgentIntent.action);
    final chat = AgentChat(streamer: (key, id, onText) async {
      onText?.call('الحمد لله، تمام. تحب نعمل حاجة؟');
      return AgentRound(text: 'الحمد لله، تمام. تحب نعمل حاجة؟');
    });
    final turn = await chat.ask('الجو عامل ايه النهاردة');
    expect(turn, isNotNull);
    expect(turn!.text, isNotEmpty);
    expect(turn.proposal, null, reason: 'talk never proposes an action');
    expect(chat.lastToolCount, 0, reason: 'the tool schema is not even sent for talk');
    expect(chat.toolsEnabled, isFalse, reason: 'talk is classified before any tool is offered');
    expect(await Db.q('SELECT * FROM orders'), isEmpty);
  });

  test('a stray word asks instead of acting', () async {
    await putSetting('ai_enabled', '1');
    await putSetting('ai_family', 'gemma4');
    await Db.setKv('ai_key', 'test-key');
    await Db.setKv('ai_model_gemma', 'gemma-4-26b-a4b-it');
    final chat = AgentChat(streamer: (key, id, onText) async => AgentRound(text: 'جاهز لإيه يا معلمي؟'));
    final turn = await chat.ask('جاهز');
    expect(turn, isNotNull);
    expect(turn!.proposal, null);
    expect(chat.lastToolCount, 0);
    expect(chat.toolsEnabled, isFalse);
    expect(turn.text.contains('؟'), isTrue, reason: 'a stray word gets a question, not an action');
  });

  test('learning never touches the reply and keeps the newest statement', () async {
    await AgentMemory.clear();
    AgentMemory.extractor = (_) async => throw StateError('the learner is down');
    // a failing learner must not throw and must not change anything
    await AgentMemory.learnFrom('قهوة يعني قهوجي', 'تمام');
    final facts = await AgentMemory.all();
    expect(facts.any((f) => '${f['text']}'.contains('قهوجي')), isTrue, reason: 'the free pass still learned it');
    // a later statement about the same subject replaces the older one
    await AgentMemory.record('term', 'قهوة', 'قهوة = قهوة سادة');
    final after = await AgentMemory.all();
    final terms = after.where((f) => f['kind'] == 'term' && f['subject'] == 'قهوة').toList();
    expect(terms.length, 1, reason: 'one row per subject, never a pile of contradictions');
    expect('${terms.first['text']}', 'قهوة = قهوة سادة');
    // and it reaches the prompt as context
    final g = await AgentMemory.glossary();
    expect(agentSystemPrompt('محمد', const ['view_pos'], glossary: g).contains('قهوة سادة'), isTrue);
    AgentMemory.extractor = null;
    await AgentMemory.clear();
  });
}
