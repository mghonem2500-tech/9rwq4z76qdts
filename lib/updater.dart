import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'core.dart';

/// Must match the number after "+" in pubspec.yaml (a test checks this).
/// 1.0.0 -> 1000000, and every later release is major*1000000 + minor*1000 + patch.
const int kBuildNumber = 1000004;

/// What is shown and compared: the build number Android reports for the installed package (set at startup).
int currentBuild = kBuildNumber;

/// GitHub "owner/repo" that publishes releases. Can be overridden from app_kv key `update_repo`.
const String kUpdateRepo =
    String.fromEnvironment('UPDATE_REPO', defaultValue: '');

class UpdateInfo {
  final int build;
  final String tag, url, notes;
  final int size;
  const UpdateInfo(this.build, this.tag, this.url, this.size, this.notes);
}

class UpdateResult {
  final UpdateInfo? update; // null = up to date
  final String? error; // Arabic message when something failed
  const UpdateResult({this.update, this.error});
}

class Updater {
  static final available = ValueNotifier<UpdateInfo?>(null);

  /// Release convention: tag "v<build>" (e.g. v22) and one asset ending in .apk.
  static int buildFromTag(String tag) {
    final t = tag.trim();
    final sem =
        RegExp(r'^v(\d+)\.(\d+)\.(\d+)$', caseSensitive: false).firstMatch(t);
    if (sem == null) {
      final legacy = RegExp(r'^v(\d+)$', caseSensitive: false).firstMatch(t);
      final code = int.tryParse(legacy?.group(1) ?? '') ?? 0;
      return code > 0 && code <= 2100000000 ? code : 0;
    }
    final major = int.tryParse(sem.group(1)!);
    final minor = int.tryParse(sem.group(2)!);
    final patch = int.tryParse(sem.group(3)!);
    if (major == null ||
        minor == null ||
        patch == null ||
        major > 2100 ||
        minor >= 1000 ||
        patch >= 1000) return 0;
    final code = major * 1000000 + minor * 1000 + patch;
    return code <= 2100000000 ? code : 0;
  }

  /// Accept only published release entries, and only this repository's
  /// versioned APK. A tray of attachments or a draft is not an update.
  static UpdateInfo? parseRelease(Map<String, dynamic> j, int current,
      {String? repository}) {
    if (j['draft'] == true) return null;
    final tag = '${j['tag_name'] ?? ''}';
    final b = buildFromTag(tag);
    if (b <= current || b <= 0 || j['assets'] is! List) return null;
    for (final a in j['assets'] as List) {
      if (a is! Map || (a['state'] != null && a['state'] != 'uploaded'))
        continue;
      final n = '${a['name'] ?? ''}';
      final u = Uri.tryParse('${a['browser_download_url'] ?? ''}');
      if (!n.toLowerCase().endsWith('.apk') || u == null || u.scheme != 'https')
        continue;
      if (repository != null &&
          (n != 'cafe_cashier_update_v${b}_public.apk' ||
              u.host != 'github.com' ||
              u.userInfo.isNotEmpty ||
              u.hasPort ||
              u.hasQuery ||
              u.hasFragment ||
              u.path != '/$repository/releases/download/$tag/$n' ||
              a['size'] is! int ||
              (a['size'] as int) <= 0)) continue;
      return UpdateInfo(b, tag, u.toString(), (a['size'] as num?)?.toInt() ?? 0,
          '${j['body'] ?? ''}');
    }
    return null;
  }

  static UpdateResult selectRelease(
      List<dynamic> list, int current, String repository) {
    var best = current;
    UpdateInfo? result;
    for (final value in list) {
      if (value is! Map<String, dynamic> || value['draft'] == true) continue;
      final code = buildFromTag('${value['tag_name'] ?? ''}');
      if (code <= best) continue;
      best = code;
      result = parseRelease(value, current, repository: repository);
    }
    if (best > current && result == null) {
      return const UpdateResult(
          error: 'فيه إصدار أحدث، بس ملف التحديث لسه مش متاح. جرب بعد شوية.');
    }
    return UpdateResult(update: result);
  }

  static Future<String> repo() async {
    final k = (await Db.kv('update_repo'))?.trim() ?? '';
    return k.isNotEmpty ? k : kUpdateRepo;
  }

  static Future<UpdateResult> check() async {
    final hc = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final r = await repo();
      if (!RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(r)) {
        return const UpdateResult(
            error: 'مكان التحديثات لسه متضبطش في التطبيق.');
      }
      final latest = <dynamic>[];
      // Pagination follows the official GitHub link headers. Reuse only its
      // next marker, never a URL supplied by a response body or header.
      for (var page = 1; page <= 5; page++) {
        final req = await hc.getUrl(Uri.https('api.github.com',
            '/repos/$r/releases', {'per_page': '100', 'page': '$page'}));
        req.headers.set('Accept', 'application/vnd.github+json');
        req.headers.set('User-Agent', 'cafe-cashier-updater');
        final res = await req.close().timeout(const Duration(seconds: 12));
        if (res.statusCode != 200)
          return const UpdateResult(
              error: 'تعذر فحص التحديثات دلوقتي. جرب بعد شوية.');
        final body = await res
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 12));
        final releases = jsonDecode(body);
        if (releases is! List)
          return const UpdateResult(
              error: 'تعذر قراءة قائمة الإصدارات. جرب بعد شوية.');
        latest.addAll(releases);
        if (!(res.headers.value('link') ?? '').contains('rel="next"')) {
          return selectRelease(latest, currentBuild, r);
        }
      }
      return const UpdateResult(error: 'تعذر فحص كل الإصدارات. جرب بعد شوية.');
    } on SocketException {
      return const UpdateResult(error: 'مفيش اتصال بالإنترنت.');
    } on TimeoutException {
      return const UpdateResult(error: 'الاتصال بطيء، جرب تاني.');
    } catch (_) {
      return const UpdateResult(
          error: 'تعذر فحص التحديثات دلوقتي. جرب بعد شوية.');
    } finally {
      hc.close(force: true);
    }
  }

  /// Silent at startup: never shows errors, only sets [available].
  static Future<void> silentCheck() async {
    try {
      final r = await check();
      available.value = r.update;
    } catch (_) {}
  }

  /// Downloads the apk and opens the Android installer. Returns an Arabic error message, or null on success.
  static Future<String?> downloadAndInstall(
      UpdateInfo u, void Function(double) onProgress) async {
    final hc = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/cafe_update_${u.build}.apk');
      if (f.existsSync()) f.deleteSync();
      final req = await hc.getUrl(Uri.parse(u.url));
      req.headers.set('User-Agent', 'cafe-cashier-updater');
      final res = await req.close();
      if (res.statusCode != 200)
        return 'فشل تحميل التحديث (كود ${res.statusCode}).';
      final total = res.contentLength > 0 ? res.contentLength : u.size;
      var got = 0;
      final sink = f.openWrite();
      await for (final chunk in res) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) onProgress(got / total);
      }
      await sink.flush();
      await sink.close();
      if (u.size > 0 && f.lengthSync() != u.size) {
        f.deleteSync();
        return 'التحميل ماكملش (الحجم مش مظبوط). جرب تاني.';
      }
      final head = await f.openRead(0, 2).first;
      if (head.length < 2 || head[0] != 0x50 || head[1] != 0x4B) {
        f.deleteSync();
        return 'الملف اللي اتحمل مش ملف تطبيق سليم.';
      }
      final r = await OpenFilex.open(f.path,
          type: 'application/vnd.android.package-archive');
      if (r.type != ResultType.done) {
        return 'مقدرتش أفتح شاشة التثبيت (${r.message}). افتح الإعدادات واسمح للكاشير بتثبيت التطبيقات، وجرب تاني.';
      }
      return null;
    } on SocketException {
      return 'النت قطع أثناء التحميل. جرب تاني.';
    } catch (e) {
      return 'فشل التحديث: $e';
    } finally {
      hc.close(force: true);
    }
  }
}
