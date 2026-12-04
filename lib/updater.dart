import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'core.dart';

/// Must match the number after "+" in pubspec.yaml (a test checks this).
const int kBuildNumber = 26;

/// What is shown and compared: the build number Android reports for the installed package (set at startup).
int currentBuild = kBuildNumber;

/// GitHub "owner/repo" that publishes releases. Can be overridden from app_kv key `update_repo`.
const String kUpdateRepo = String.fromEnvironment('UPDATE_REPO', defaultValue: '');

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
    final m = RegExp(r'(\d+)\s*$').firstMatch(tag.trim());
    return m == null ? 0 : int.parse(m.group(1)!);
  }

  /// Pure parser (unit-tested). Returns null when the release is not newer or has no apk.
  static UpdateInfo? parseRelease(Map<String, dynamic> j, int current) {
    final tag = '${j['tag_name'] ?? ''}';
    final b = buildFromTag(tag);
    if (b <= current) return null;
    for (final a in (j['assets'] as List? ?? [])) {
      final n = '${a['name'] ?? ''}'.toLowerCase();
      final u = '${a['browser_download_url'] ?? ''}';
      if (n.endsWith('.apk') && u.startsWith('https://')) {
        return UpdateInfo(b, tag, u, (a['size'] as num?)?.toInt() ?? 0, '${j['body'] ?? ''}');
      }
    }
    return null;
  }

  static Future<String> repo() async {
    final k = (await Db.kv('update_repo'))?.trim() ?? '';
    return k.isNotEmpty ? k : kUpdateRepo;
  }

  static Future<UpdateResult> check() async {
    final r = await repo();
    if (!RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(r)) {
      return const UpdateResult(error: 'مكان التحديثات لسه متضبطش في التطبيق.');
    }
    final hc = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await hc.getUrl(Uri.parse('https://api.github.com/repos/$r/releases/latest'));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'cafe-cashier-updater');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode == 404) return const UpdateResult(error: 'مفيش إصدار منشور لسه على صفحة التحديثات.');
      if (res.statusCode != 200) return UpdateResult(error: 'تعذر فحص التحديثات (كود ${res.statusCode}). جرب بعد شوية.');
      final u = parseRelease(jsonDecode(body) as Map<String, dynamic>, currentBuild);
      return UpdateResult(update: u);
    } on SocketException {
      return const UpdateResult(error: 'مفيش اتصال بالإنترنت.');
    } on TimeoutException {
      return const UpdateResult(error: 'الاتصال بطيء، جرب تاني.');
    } catch (e) {
      return UpdateResult(error: 'تعذر فحص التحديثات: $e');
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
  static Future<String?> downloadAndInstall(UpdateInfo u, void Function(double) onProgress) async {
    final hc = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/cafe_update_${u.build}.apk');
      if (f.existsSync()) f.deleteSync();
      final req = await hc.getUrl(Uri.parse(u.url));
      req.headers.set('User-Agent', 'cafe-cashier-updater');
      final res = await req.close();
      if (res.statusCode != 200) return 'فشل تحميل التحديث (كود ${res.statusCode}).';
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
      final r = await OpenFilex.open(f.path, type: 'application/vnd.android.package-archive');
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
