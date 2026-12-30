import 'dart:convert';
import 'dart:io';

import 'native.dart';

/// A voice note sent to the model as audio, not as text: the phone's speech engine
/// mangles the Egyptian dialect, the model does not.
///
/// The recording itself is the app's own Android code (AudioRecord + a wav header), so
/// there is no extra plugin to break: [Native.startNote] starts it and [Native.stopNote]
/// hands back the file path.
class VoiceNote {
  static DateTime? _started;
  static bool _on = false;
  static String? lastError;

  static bool get recording => _on;
  static int get seconds => _started == null ? 0 : DateTime.now().difference(_started!).inSeconds;

  static Future<bool> start() async {
    if (_on) return true;
    lastError = null;
    final ok = await Native.startNote();
    if (!ok) {
      lastError = 'محتاج إذن الميكروفون عشان أسجل ملاحظة صوتية.';
      return false;
    }
    _on = true;
    _started = DateTime.now();
    return true;
  }

  /// Stops and returns the audio as base64 for the model, plus how long it ran.
  /// Anything under a second, or over a minute, is refused with a reason.
  static Future<({String b64, String mime, int seconds})?> stop() async {
    final started = _started;
    _on = false;
    _started = null;
    lastError = null;
    final path = await Native.stopNote();
    if (path == null || path.isEmpty) {
      lastError = 'مسمعتش حاجة. جرّب تاني واتكلم أقرب للميكروفون.';
      return null;
    }
    try {
      final f = File(path);
      if (!f.existsSync()) {
        lastError = 'الملاحظة ضاعت وأنا بسجل. جرّب تاني.';
        return null;
      }
      final bytes = await f.readAsBytes();
      try {
        f.deleteSync();
      } catch (_) {}
      final secs = started == null ? 0 : DateTime.now().difference(started).inSeconds;
      if (bytes.length < 6000) {
        lastError = 'الرسالة الصوتية قصيرة أوي، جرّب تاني.';
        return null;
      }
      if (bytes.length > 3200000) {
        lastError = 'الرسالة طويلة أوي، خليها أقل من دقيقة.';
        return null;
      }
      return (b64: base64Encode(bytes), mime: 'audio/wav', seconds: secs);
    } catch (_) {
      lastError = 'مش عارف أقرا التسجيل. جرّب تاني.';
      return null;
    }
  }

  static Future<void> cancel() async {
    _on = false;
    _started = null;
    try {
      await Native.stopNote();
    } catch (_) {}
  }
}
