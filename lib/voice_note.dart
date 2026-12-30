import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// A voice note sent to the model as audio, not as text: the phone's speech engine
/// mangles the Egyptian dialect, the model does not. The file is wav (16k mono) because
/// that is what the model takes without a container argument.
class VoiceNote {
  static AudioRecorder? _rec;
  static String? _path;
  static DateTime? _started;

  static bool get recording => _path != null;
  static int get seconds => _started == null ? 0 : DateTime.now().difference(_started!).inSeconds;

  /// True when the phone will let us record at all.
  static Future<bool> allowed() async {
    try {
      final r = _rec ??= AudioRecorder();
      return await r.hasPermission();
    } catch (_) {
      return false;
    }
  }

  static Future<bool> start() async {
    if (recording) return true;
    try {
      final r = _rec ??= AudioRecorder();
      if (!await r.hasPermission()) return false;
      final dir = await getTemporaryDirectory();
      final p = '${dir.path}/note_${DateTime.now().millisecondsSinceEpoch}.wav';
      await r.start(const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1), path: p);
      _path = p;
      _started = DateTime.now();
      return true;
    } catch (_) {
      _path = null;
      _started = null;
      return false;
    }
  }

  /// Stops and returns the audio as base64 for the model, plus how long it ran.
  static Future<({String b64, String mime, int seconds})?> stop() async {
    final p = _path;
    final started = _started;
    _path = null;
    _started = null;
    if (p == null) return null;
    try {
      await (_rec ??= AudioRecorder()).stop();
      final f = File(p);
      if (!f.existsSync()) return null;
      final bytes = await f.readAsBytes();
      try {
        f.deleteSync();
      } catch (_) {}
      if (bytes.length < 2000) return null; // a tap, not a sentence
      final secs = started == null ? 0 : DateTime.now().difference(started).inSeconds;
      return (b64: base64Encode(bytes), mime: 'audio/wav', seconds: secs);
    } catch (_) {
      return null;
    }
  }

  static Future<void> cancel() async {
    final p = _path;
    _path = null;
    _started = null;
    try {
      await (_rec ??= AudioRecorder()).stop();
    } catch (_) {}
    if (p != null) {
      try {
        File(p).deleteSync();
      } catch (_) {}
    }
  }
}
