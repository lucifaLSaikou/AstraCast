package com.astracast.astracast

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val captureChannelName = "com.astracast/capture"
    private val notifReqCode = 47791
    private val audioReqCode = 47792
    private val nativeProjReqCode = 47793

    private var captureChannel: MethodChannel? = null
    private var pendingNotifResult: MethodChannel.Result? = null
    private var pendingAudioResult: MethodChannel.Result? = null
    private var pendingProjResult: MethodChannel.Result? = null
    private var pendingProjArgs: Map<String, Any?>? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, captureChannelName)
        captureChannel = channel

        AstraScreenCaptureService.onNativeBroadcastStopped = { reason ->
            runOnUiThread {
                captureChannel?.invokeMethod(
                    "onNativeBroadcastStopped",
                    mapOf("reason" to (reason ?: "stopped"))
                )
            }
        }

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "prepareScreenCapture" -> {
                    val title = call.argument<String>("title") ?: "AstraCast 星穹映界正在共享屏幕"
                    val desc = call.argument<String>("description") ?: "1080p60 硬件加速投映中"
                    AstraScreenCaptureService.start(this, title, desc) { ok, err ->
                        runOnUiThread {
                            if (ok) {
                                result.success(true)
                            } else {
                                result.error("FGS_ERROR", err ?: "无法启动录屏前台服务", null)
                            }
                        }
                    }
                }
                "stopScreenCapture" -> {
                    AstraScreenCaptureService.stop(this)
                    result.success(true)
                }
                "startNativeAndroidBroadcast" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                        result.success(mapOf("ok" to false, "reason" to "requires_api_29"))
                        return@setMethodCallHandler
                    }
                    if (pendingProjResult != null) {
                        result.success(mapOf("ok" to false, "reason" to "already_requesting"))
                        return@setMethodCallHandler
                    }
                    val args = call.arguments as? Map<String, Any?> ?: emptyMap()
                    pendingProjArgs = args
                    pendingProjResult = result
                    try {
                        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                        @Suppress("DEPRECATION")
                        startActivityForResult(mpm.createScreenCaptureIntent(), nativeProjReqCode)
                    } catch (e: Exception) {
                        pendingProjResult = null
                        pendingProjArgs = null
                        result.success(mapOf("ok" to false, "reason" to (e.message ?: "intent_failed")))
                    }
                }
                "stopNativeAndroidBroadcast" -> {
                    AstraScreenCaptureService.stop(this)
                    result.success(true)
                }
                "requestAudioCapturePermission" -> {
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.RECORD_AUDIO
                    ) == PackageManager.PERMISSION_GRANTED
                    if (granted) {
                        result.success(true)
                    } else if (pendingAudioResult != null) {
                        result.success(false)
                    } else {
                        pendingAudioResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            audioReqCode
                        )
                    }
                }
                "checkNotificationPermission" -> {
                    result.success(resolveNotificationStatus())
                }
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.POST_NOTIFICATIONS
                        ) == PackageManager.PERMISSION_GRANTED
                        if (granted) {
                            AstraScreenCaptureService.ensureAlertChannel(this)
                            result.success(true)
                        } else if (pendingNotifResult != null) {
                            result.success(false)
                        } else {
                            pendingNotifResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                notifReqCode
                            )
                        }
                    } else {
                        AstraScreenCaptureService.ensureAlertChannel(this)
                        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                        result.success(nm.areNotificationsEnabled())
                    }
                }
                "openNotificationSettings" -> {
                    try {
                        AstraScreenCaptureService.ensureAlertChannel(this)
                        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                putExtra(Settings.EXTRA_CHANNEL_ID, AstraScreenCaptureService.ALERT_CHANNEL_ID)
                            }
                        } else {
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.fromParts("package", packageName, null)
                            }
                        }
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        try {
                            val fallback = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(fallback)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "showDuelNotice" -> {
                    val id = call.argument<String>("id") ?: ""
                    val title = call.argument<String>("title") ?: "AstroDX 赛场提示"
                    val body = call.argument<String>("body") ?: ""
                    AstraScreenCaptureService.postDuelAlert(this, title, body, id)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun resolveNotificationStatus(): String {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        AstraScreenCaptureService.ensureAlertChannel(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val perm = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!perm) return "denied"
        }
        if (!nm.areNotificationsEnabled()) return "denied"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = nm.getNotificationChannel(AstraScreenCaptureService.ALERT_CHANNEL_ID)
            if (ch != null && ch.importance < NotificationManager.IMPORTANCE_HIGH) {
                return "channel_muted"
            }
        }
        return "granted"
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        when (requestCode) {
            notifReqCode -> {
                if (granted) AstraScreenCaptureService.ensureAlertChannel(this)
                val cb = pendingNotifResult
                pendingNotifResult = null
                cb?.success(granted)
            }
            audioReqCode -> {
                val cb = pendingAudioResult
                pendingAudioResult = null
                cb?.success(granted)
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == nativeProjReqCode) {
            val cb = pendingProjResult
            val args = pendingProjArgs
            pendingProjResult = null
            pendingProjArgs = null
            if (cb == null) return

            if (resultCode != Activity.RESULT_OK || data == null) {
                cb.success(mapOf("ok" to false, "reason" to "cancelled"))
                return
            }

            val host = args?.get("host") as? String ?: ""
            val port = (args?.get("port") as? Number)?.toInt() ?: 0
            val token = args?.get("token") as? String ?: ""
            val width = (args?.get("width") as? Number)?.toInt() ?: 1280
            val height = (args?.get("height") as? Number)?.toInt() ?: 720
            val fps = (args?.get("fps") as? Number)?.toInt() ?: 60
            val bitrateKbps = (args?.get("bitrateKbps") as? Number)?.toInt() ?: 4000
            val captureAudio = (args?.get("captureAudio") as? Boolean) ?: true
            val title = args?.get("title") as? String ?: "AstraCast 星穹映界正在共享屏幕"
            val desc = args?.get("description") as? String ?: "硬件加速音画同步投映中"

            AstraScreenCaptureService.startNative(
                context = this,
                title = title,
                description = desc,
                resultCode = resultCode,
                resultData = data,
                host = host,
                port = port,
                token = token,
                width = width,
                height = height,
                fps = fps,
                bitrateKbps = bitrateKbps,
                captureAudio = captureAudio
            ) { ok, hasAudio, err ->
                runOnUiThread {
                    if (ok) {
                        cb.success(mapOf("ok" to true, "hasAudio" to hasAudio))
                    } else {
                        cb.success(mapOf("ok" to false, "reason" to (err ?: "native_start_failed")))
                    }
                }
            }
        }
    }

    override fun onDestroy() {
        AstraScreenCaptureService.onNativeBroadcastStopped = null
        super.onDestroy()
    }
}
