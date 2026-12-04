package com.cafe.cafe_cashier

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/** Keeps the app process alive (with a visible notification) while data is being uploaded. */
class SyncService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val text = intent?.getStringExtra("text") ?: "جاري المزامنة"
            val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= 26) {
                nm.createNotificationChannel(NotificationChannel("sync", "المزامنة", NotificationManager.IMPORTANCE_LOW))
            }
            val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, "sync") else Notification.Builder(this)
            val n = b.setContentTitle("الكاشير").setContentText(text)
                .setSmallIcon(applicationInfo.icon).setOngoing(true).build()
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(7421, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(7421, n)
            }
        } catch (e: Throwable) {
            stopSelf()
        }
        return START_NOT_STICKY
    }
}
