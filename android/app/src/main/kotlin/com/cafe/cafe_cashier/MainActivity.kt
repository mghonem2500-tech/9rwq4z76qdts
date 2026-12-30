package com.cafe.cafe_cashier

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile

class MainActivity : FlutterActivity() {
    // ---- voice note: raw pcm from the mic, wrapped in a wav header when it stops ----
    private var noteRec: AudioRecord? = null
    private var noteFile: File? = null
    private var noteThread: Thread? = null
    private var noteBytes = 0

    override fun onResume() {
        super.onResume()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun onPause() {
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (noteRec != null) stopNote()
        super.onPause()
    }

    private fun startNote(): Boolean {
        if (noteRec != null) return true
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 92)
            return false
        }
        val rate = 16000
        val min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val buf = if (min > 0) min * 2 else 8192
        val ar = try {
            AudioRecord(MediaRecorder.AudioSource.MIC, rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, buf)
        } catch (e: Throwable) {
            return false
        }
        if (ar.state != AudioRecord.STATE_INITIALIZED) {
            try { ar.release() } catch (e: Throwable) {}
            return false
        }
        val dir = File(cacheDir, "notes")
        try { dir.mkdirs() } catch (e: Throwable) {}
        val f = File(dir, "note_" + System.currentTimeMillis() + ".wav")
        return try {
            val out = FileOutputStream(f)
            out.write(ByteArray(44))
            out.flush()
            ar.startRecording()
            noteRec = ar
            noteFile = f
            noteBytes = 0
            noteThread = Thread {
                val chunk = ByteArray(4096)
                try {
                    while (noteRec === ar) {
                        val n = ar.read(chunk, 0, chunk.size)
                        if (n > 0) {
                            out.write(chunk, 0, n)
                            noteBytes += n
                        }
                    }
                } catch (e: Throwable) {
                }
                try { out.close() } catch (e: Throwable) {}
                writeWavHeader(f, noteBytes)
            }
            noteThread?.start()
            true
        } catch (e: Throwable) {
            try { ar.release() } catch (e2: Throwable) {}
            noteRec = null
            noteFile = null
            false
        }
    }

    private fun stopNote(): String? {
        val ar = noteRec ?: return null
        noteRec = null
        try { ar.stop() } catch (e: Throwable) {}
        try { ar.release() } catch (e: Throwable) {}
        try { noteThread?.join(2000) } catch (e: Throwable) {}
        noteThread = null
        val f = noteFile
        noteFile = null
        if (f == null || !f.exists()) return null
        if (noteBytes < 6000) {
            try { f.delete() } catch (e: Throwable) {}
            return null
        }
        return f.absolutePath
    }

    private fun writeWavHeader(f: File, dataLen: Int) {
        try {
            RandomAccessFile(f, "rw").use { raf ->
                val h = ByteArray(44)
                fun str(off: Int, v: String) {
                    for (i in v.indices) h[off + i] = v[i].code.toByte()
                }
                fun i32(off: Int, v: Int) {
                    h[off] = (v and 0xff).toByte()
                    h[off + 1] = ((v shr 8) and 0xff).toByte()
                    h[off + 2] = ((v shr 16) and 0xff).toByte()
                    h[off + 3] = ((v shr 24) and 0xff).toByte()
                }
                fun i16(off: Int, v: Int) {
                    h[off] = (v and 0xff).toByte()
                    h[off + 1] = ((v shr 8) and 0xff).toByte()
                }
                str(0, "RIFF"); i32(4, 36 + dataLen); str(8, "WAVE")
                str(12, "fmt "); i32(16, 16); i16(20, 1); i16(22, 1)
                i32(24, 16000); i32(28, 32000); i16(32, 2); i16(34, 16)
                str(36, "data"); i32(40, dataLen)
                raf.seek(0)
                raf.write(h)
            }
        } catch (e: Throwable) {
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cafe/native").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "versionCode" -> {
                        val p = packageManager.getPackageInfo(packageName, 0)
                        result.success(if (Build.VERSION.SDK_INT >= 28) p.longVersionCode.toInt() else @Suppress("DEPRECATION") p.versionCode)
                    }
                    "startSync" -> {
                        val i = Intent(this, SyncService::class.java)
                        i.putExtra("text", call.argument<String>("text") ?: "جاري المزامنة")
                        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                        result.success(true)
                    }
                    "stopSync" -> {
                        stopService(Intent(this, SyncService::class.java))
                        result.success(true)
                    }
                    "notifGranted" -> {
                        result.success(Build.VERSION.SDK_INT < 33 ||
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)
                    }
                    "startNote" -> result.success(startNote())
                    "stopNote" -> result.success(stopNote())
                    "askNotif" -> {
                        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 91)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Throwable) {
                result.success(false)
            }
        }
    }
}
