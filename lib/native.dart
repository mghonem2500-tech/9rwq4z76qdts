import 'package:flutter/services.dart';

/// Thin wrapper over the app's own Android code. Every call is safe: if anything fails the app simply carries on without it.
class Native {
  static const _c = MethodChannel('cafe/native');
  static bool serviceOn = false;

  static Future<int?> versionCode() async {
    try {
      return await _c.invokeMethod<int>('versionCode');
    } catch (_) {
      return null;
    }
  }

  static Future<bool> startSync(String text) async {
    try {
      final ok = await _c.invokeMethod<bool>('startSync', {'text': text}) ?? false;
      serviceOn = ok;
      return ok;
    } catch (_) {
      serviceOn = false;
      return false;
    }
  }

  static Future<void> stopSync() async {
    if (!serviceOn) return;
    serviceOn = false;
    try {
      await _c.invokeMethod('stopSync');
    } catch (_) {}
  }

  static Future<bool> notifGranted() async {
    try {
      return await _c.invokeMethod<bool>('notifGranted') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> askNotif() async {
    try {
      await _c.invokeMethod('askNotif');
    } catch (_) {}
  }
}
