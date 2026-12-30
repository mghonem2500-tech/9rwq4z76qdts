import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'core.dart';

/// Export and import of the whole local database.
///
/// The app's data lives in one SQLite file, so a backup is that file. Export writes a
/// consistent copy (WAL checkpointed first) with a clear name and opens the system
/// share sheet so he can keep it on Drive or send it to himself. Import validates the
/// file, keeps a safety copy of the current database, then swaps it in.
class DbBackup {
  static String stampName([DateTime? t]) {
    final d = t ?? DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'cafe_backup_${d.year}${two(d.month)}${two(d.day)}_${two(d.hour)}${two(d.minute)}.db';
  }

  /// Copies the live database to [to] after checkpointing the WAL, so the copy is whole.
  static Future<void> copyLiveTo(String to) async {
    await Db.d.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    await File(Db.d.path).copy(to);
  }

  /// Where exports go: the app's own folder on the phone's storage, which a file
  /// manager can open, and which the share sheet can hand to Drive or WhatsApp.
  static Future<Directory> exportDir() async {
    final dir = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
    final out = Directory(p.join(dir.path, 'backups'));
    if (!out.existsSync()) out.createSync(recursive: true);
    return out;
  }

  /// Writes the backup and opens the share/open dialog. Returns the file path.
  static Future<String> export() async {
    final dir = await exportDir();
    final out = p.join(dir.path, stampName());
    await copyLiveTo(out);
    await OpenFilex.open(out);
    return out;
  }

  /// null when the file can be imported, else a sentence for the user.
  /// Refuses a file from a newer app version (its migrations have not run here) and
  /// anything that is not this app's database.
  static Future<String?> validate(String path) async {
    final f = File(path);
    if (!f.existsSync()) return 'الملف مش موجود.';
    Database? probe;
    try {
      probe = await openDatabase(path, readOnly: true);
      final uv = (await probe.rawQuery('PRAGMA user_version')).first.values.first;
      final version = uv is int ? uv : int0(uv);
      if (version > Db.schemaVersion) {
        return 'الملف ده من إصدار أحدث من التطبيق (v$version). حدّث التطبيق الأول وبعدين استورده.';
      }
      final tables = {for (final r in await probe.rawQuery("SELECT name FROM sqlite_master WHERE type='table'")) '${r['name']}'};
      for (final t in ['users', 'items', 'sales', 'tables_config', 'orders']) {
        if (!tables.contains(t)) return 'الملف مش قاعدة بيانات الكاشير (ناقص $t).';
      }
      return null;
    } catch (_) {
      return 'مش قادر أقرا الملف ده كقاعدة بيانات.';
    } finally {
      try {
        await probe?.close();
      } catch (_) {}
    }
  }

  /// Imports [path] over the live database. Returns null on success, else a sentence.
  /// The current database is copied to backups/ first: an import never destroys the
  /// data he has without leaving a copy behind.
  static Future<String?> importFrom(String path) async {
    final problem = await validate(path);
    if (problem != null) return problem;
    final live = Db.d.path;
    try {
      await Db.d.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      final dir = Directory(p.join(p.dirname(live), 'backups'));
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final safety = p.join(dir.path, 'cafe_before_import_${DateTime.now().millisecondsSinceEpoch}.db');
      File(live).copySync(safety);
      await Db.d.close();
      for (final suffix in ['-wal', '-shm']) {
        final side = File('$live$suffix');
        if (side.existsSync()) side.deleteSync();
      }
      File(path).copySync(live);
      await Db.openAt(live);
      return null;
    } catch (e) {
      return 'الاستيراد ماقفش للآخر: $e';
    }
  }

  /// Lets him pick the file, then imports it. Returns null on success or when he cancels.
  static Future<String?> pickAndImport() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.any, withData: false);
    final files = res?.files ?? const [];
    if (files.isEmpty) return null;
    final path = files.first.path;
    if (path == null) return 'مش قادر أوصل للملف اللي اخترته.';
    return importFrom(path);
  }
}
