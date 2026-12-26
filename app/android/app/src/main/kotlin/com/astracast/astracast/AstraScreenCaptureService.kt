package com.astracast.astracast

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * Foreground service of type `mediaProjection` required on Android 10-15.
 * Must be started ONLY AFTER the user grants the MediaProjection consent dialog
 * (which grants the `android:project_media` app-op), and BEFORE calling getMediaProjection().
 */
class AstraScreenCaptureService : Service() {
    companion object {
        private const val TAG = "AstraCaptureService"
        private const val CHANNEL_ID = "astracast_screen_capture"
        private const val ALERT_CHANNEL_ID = "astracast_duel_alerts"
        private const val NOTIFICATION_ID = 47788
        private const val ALERT_NOTIFICATION_BASE_ID = 47790
        private var alertSeq = 0
        const val EXTRA_TITLE = "title"
        const val EXTRA_DESC = "description"

        fun postDuelAlert(context: Context, title: String, body: String) {
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    val ch = NotificationChannel(
                        ALERT_CHANNEL_ID,
                        "AstroDX 对决阶段提醒",
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        description = "结算排名、下一局就绪与推流异常实时提醒"
                        enableVibration(true)
                        lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    }
                    nm.createNotificationChannel(ch)
                }

                val openIntent = Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                }
                val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pi = PendingIntent.getActivity(context, 1, openIntent, piFlags)

                val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Notification.Builder(context, ALERT_CHANNEL_ID)
                } else {
                    @Suppress("DEPRECATION")
                    Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH)
                }

                val notif = builder
                    .setContentTitle(title)
                    .setContentText(body)
                    .setStyle(Notification.BigTextStyle().bigText(body))
                    .setSmallIcon(android.R.drawable.ic_dialog_info)
                    .setContentIntent(pi)
                    .setAutoCancel(true)
                    .build()

                val nid = ALERT_NOTIFICATION_BASE_ID + ((alertSeq++) % 4)
                nm.notify(nid, notif)
            } catch (se: SecurityException) {
                Log.w(TAG, "POST_NOTIFICATIONS denied; skipping duel alert", se)
            } catch (e: Exception) {
                Log.w(TAG, "Failed posting duel alert", e)
            }
        }

        @Volatile
        private var pendingReadyCallback: ((Boolean, String?) -> Unit)? = null

        fun start(
            context: Context,
            title: String,
            description: String,
            onReady: (Boolean, String?) -> Unit
        ) {
            pendingReadyCallback = onReady
            val intent = Intent(context, AstraScreenCaptureService::class.java).apply {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_DESC, description)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start foreground service", e)
                val cb = pendingReadyCallback
                pendingReadyCallback = null
                cb?.invoke(false, e.message ?: "无法启动录屏前台服务")
            }
        }

        fun stop(context: Context) {
            pendingReadyCallback = null
            context.stopService(Intent(context, AstraScreenCaptureService::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "AstraCast 星穹映界正在共享屏幕"
        val desc = intent?.getStringExtra(EXTRA_DESC) ?: "1080p60 硬件加速投映中"

        createChannelIfNeeded()
        val notification = buildNotification(title, desc)

        val cb = pendingReadyCallback
        pendingReadyCallback = null

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            cb?.invoke(true, null)
        } catch (se: SecurityException) {
            Log.e(TAG, "SecurityException starting mediaProjection FGS", se)
            stopSelf()
            cb?.invoke(false, "系统录屏权限未生效：${se.message}")
        } catch (e: Exception) {
            Log.e(TAG, "Unexpected error starting mediaProjection FGS", e)
            stopSelf()
            cb?.invoke(false, e.message)
        }

        return START_NOT_STICKY
    }

    private fun createChannelIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val ch = NotificationChannel(
                CHANNEL_ID,
                "AstraCast 屏幕共享服务",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "保持 AstraCast 屏幕共享在后台流畅运行"
            }
            nm.createNotificationChannel(ch)
        }
    }

    private fun buildNotification(title: String, desc: String): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pi = PendingIntent.getActivity(this, 0, openIntent, piFlags)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        return builder
            .setContentTitle(title)
            .setContentText(desc)
            .setSmallIcon(android.R.drawable.presence_video_online)
            .setContentIntent(pi)
            .setOngoing(true)
            .build()
    }
}
