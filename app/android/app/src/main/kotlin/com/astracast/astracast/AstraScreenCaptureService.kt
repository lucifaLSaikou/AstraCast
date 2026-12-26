package com.astracast.astracast

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.RingtoneManager
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.Surface
import android.view.WindowManager
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min

/**
 * Dual-mode Android MediaProjection Foreground Service:
 * 1) Keep-alive mode (`start`) for legacy WebRTC fallback on API < 29 or unreachable TCP ingest port.
 * 2) Native hardware mode (`startNative`, API 29+): single MediaProjection token drives BOTH
 *    hardware H.264 VirtualDisplay + AudioPlaybackCapture (Opus with PCM16 fallback) streamed
 *    over the "ASTR" binary TCP protocol, plus reverse TCP 'N' OS heads-up notifications while backgrounded!
 */
class AstraScreenCaptureService : Service() {
    companion object {
        private const val TAG = "AstraCaptureService"
        private const val CHANNEL_ID = "astracast_screen_capture"
        const val ALERT_CHANNEL_ID = "astracast_duel_alerts_v2"
        private const val NOTIFICATION_ID = 47788
        private const val ALERT_NOTIFICATION_BASE_ID = 47790

        private const val FRAME_MAGIC = 0x41535452
        private const val FLAG_KEYFRAME: Byte = 0x01
        private const val FLAG_CONFIG: Byte = 0x02
        private const val FLAG_AUDIO: Byte = 0x04
        private const val CODEC_H264: Byte = 0
        private const val CODEC_OPUS: Byte = 2
        private const val CODEC_PCM16: Byte = 3

        const val EXTRA_TITLE = "title"
        const val EXTRA_DESC = "description"
        const val EXTRA_MODE = "mode"
        const val EXTRA_RESULT_CODE = "resultCode"
        const val EXTRA_RESULT_DATA = "resultData"
        const val EXTRA_HOST = "host"
        const val EXTRA_PORT = "port"
        const val EXTRA_TOKEN = "token"
        const val EXTRA_WIDTH = "width"
        const val EXTRA_HEIGHT = "height"
        const val EXTRA_FPS = "fps"
        const val EXTRA_BITRATE_KBPS = "bitrateKbps"
        const val EXTRA_CAPTURE_AUDIO = "captureAudio"

        private var alertSeq = 0
        private val recentNoticeKeys = ConcurrentHashMap<String, Long>()

        @Volatile
        var onNativeBroadcastStopped: ((String?) -> Unit)? = null

        @Volatile
        private var pendingReadyCallback: ((Boolean, String?) -> Unit)? = null

        @Volatile
        private var pendingNativeCallback: ((Boolean, Boolean, String?) -> Unit)? = null

        fun ensureAlertChannel(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                val existing = nm.getNotificationChannel(ALERT_CHANNEL_ID)
                if (existing != null) return
                val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                val audioAttrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                val ch = NotificationChannel(
                    ALERT_CHANNEL_ID,
                    "AstroDX 对决阶段提醒",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "结算排名、下一局就绪与推流异常系统级横幅提醒"
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0, 120, 80, 120)
                    setSound(soundUri, audioAttrs)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    setBypassDnd(true)
                    setShowBadge(true)
                }
                nm.createNotificationChannel(ch)
            }
        }

        fun postDuelAlert(context: Context, title: String, body: String, noticeId: String = "") {
            try {
                val now = SystemClock.uptimeMillis()
                val dedupeKey = if (noticeId.isNotEmpty()) noticeId else "$title|$body"
                val last = recentNoticeKeys[dedupeKey]
                if (last != null && (now - last) < 3500L) {
                    return
                }
                recentNoticeKeys[dedupeKey] = now
                if (recentNoticeKeys.size > 64) {
                    recentNoticeKeys.entries.removeIf { (now - it.value) > 10_000L }
                }

                ensureAlertChannel(context)
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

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
                    Notification.Builder(context)
                        .setPriority(Notification.PRIORITY_HIGH)
                        .setDefaults(Notification.DEFAULT_ALL)
                }

                val notifBuilder = builder
                    .setContentTitle(title)
                    .setContentText(body)
                    .setStyle(Notification.BigTextStyle().bigText(body))
                    .setSmallIcon(android.R.drawable.ic_dialog_info)
                    .setContentIntent(pi)
                    .setCategory(Notification.CATEGORY_MESSAGE)
                    .setVisibility(Notification.VISIBILITY_PUBLIC)
                    .setAutoCancel(true)

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    notifBuilder.setTimeoutAfter(12_000L)
                }

                val nid = if (noticeId.isNotEmpty()) {
                    ALERT_NOTIFICATION_BASE_ID + (noticeId.hashCode() and 0x0FFF)
                } else {
                    ALERT_NOTIFICATION_BASE_ID + ((alertSeq++) % 4)
                }
                nm.notify(nid, notifBuilder.build())
            } catch (se: SecurityException) {
                Log.w(TAG, "POST_NOTIFICATIONS denied; skipping duel alert", se)
            } catch (e: Exception) {
                Log.w(TAG, "Failed posting duel alert", e)
            }
        }

        fun start(
            context: Context,
            title: String,
            description: String,
            onReady: (Boolean, String?) -> Unit
        ) {
            pendingReadyCallback = onReady
            val intent = Intent(context, AstraScreenCaptureService::class.java).apply {
                putExtra(EXTRA_MODE, "keepalive")
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_DESC, description)
            }
            launchService(context, intent) { err ->
                val cb = pendingReadyCallback
                pendingReadyCallback = null
                cb?.invoke(false, err)
            }
        }

        fun startNative(
            context: Context,
            title: String,
            description: String,
            resultCode: Int,
            resultData: Intent,
            host: String,
            port: Int,
            token: String,
            width: Int,
            height: Int,
            fps: Int,
            bitrateKbps: Int,
            captureAudio: Boolean,
            onReady: (Boolean, Boolean, String?) -> Unit
        ) {
            pendingNativeCallback = onReady
            val intent = Intent(context, AstraScreenCaptureService::class.java).apply {
                putExtra(EXTRA_MODE, "native")
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_DESC, description)
                putExtra(EXTRA_RESULT_CODE, resultCode)
                putExtra(EXTRA_RESULT_DATA, resultData)
                putExtra(EXTRA_HOST, host)
                putExtra(EXTRA_PORT, port)
                putExtra(EXTRA_TOKEN, token)
                putExtra(EXTRA_WIDTH, width)
                putExtra(EXTRA_HEIGHT, height)
                putExtra(EXTRA_FPS, fps)
                putExtra(EXTRA_BITRATE_KBPS, bitrateKbps)
                putExtra(EXTRA_CAPTURE_AUDIO, captureAudio)
            }
            launchService(context, intent) { err ->
                val cb = pendingNativeCallback
                pendingNativeCallback = null
                cb?.invoke(false, false, err)
            }
        }

        private fun launchService(context: Context, intent: Intent, onError: (String) -> Unit) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start foreground service", e)
                onError(e.message ?: "无法启动录屏前台服务")
            }
        }

        fun stop(context: Context) {
            pendingReadyCallback = null
            pendingNativeCallback = null
            context.stopService(Intent(context, AstraScreenCaptureService::class.java))
        }
    }

    private val running = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val sendLock = Any()

    private var socket: Socket? = null
    private var outStream: OutputStream? = null
    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var videoEncoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var cachedSpsPps: ByteArray? = null

    private var audioRecord: AudioRecord? = null
    private var opusEncoder: MediaCodec? = null

    private var videoThread: Thread? = null
    private var audioThread: Thread? = null
    private var ctrlThread: Thread? = null
    private var displayListener: DisplayManager.DisplayListener? = null

    private var targetLongEdge = 1280
    private var targetFps = 60
    private var targetBitrateKbps = 4000
    private var curEncW = 0
    private var curEncH = 0
    private var curDpi = 320
    @Volatile
    private var reconfiguringVideo = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "AstraCast 星穹映界正在共享屏幕"
        val desc = intent?.getStringExtra(EXTRA_DESC) ?: "1080p60 硬件加速投映中"
        val mode = intent?.getStringExtra(EXTRA_MODE) ?: "keepalive"

        createChannelIfNeeded()
        ensureAlertChannel(this)
        val notification = buildNotification(title, desc)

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
        } catch (se: SecurityException) {
            Log.e(TAG, "SecurityException starting mediaProjection FGS", se)
            pendingReadyCallback?.invoke(false, "系统录屏权限未生效：${se.message}")
            pendingReadyCallback = null
            pendingNativeCallback?.invoke(false, false, "系统录屏权限未生效：${se.message}")
            pendingNativeCallback = null
            stopSelf()
            return START_NOT_STICKY
        } catch (e: Exception) {
            Log.e(TAG, "Unexpected error starting mediaProjection FGS", e)
            pendingReadyCallback?.invoke(false, e.message)
            pendingReadyCallback = null
            pendingNativeCallback?.invoke(false, false, e.message)
            pendingNativeCallback = null
            stopSelf()
            return START_NOT_STICKY
        }

        if (mode == "native" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && intent != null) {
            val resCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
            @Suppress("DEPRECATION")
            val resData = intent.getParcelableExtra<Intent>(EXTRA_RESULT_DATA)
            val host = intent.getStringExtra(EXTRA_HOST) ?: ""
            val port = intent.getIntExtra(EXTRA_PORT, 0)
            val token = intent.getStringExtra(EXTRA_TOKEN) ?: ""
            val width = intent.getIntExtra(EXTRA_WIDTH, 1280)
            val height = intent.getIntExtra(EXTRA_HEIGHT, 720)
            val fps = intent.getIntExtra(EXTRA_FPS, 60)
            val bitrateKbps = intent.getIntExtra(EXTRA_BITRATE_KBPS, 4000)
            val captureAudio = intent.getBooleanExtra(EXTRA_CAPTURE_AUDIO, true)

            if (resData == null || host.isEmpty() || port <= 0 || token.isEmpty()) {
                val cb = pendingNativeCallback
                pendingNativeCallback = null
                cb?.invoke(false, false, "invalid_native_params")
                stopSelf()
                return START_NOT_STICKY
            }

            Thread({
                startNativePipeline(
                    resCode, resData, host, port, token,
                    max(width, height).coerceIn(640, 1920),
                    fps.coerceIn(15, 60),
                    bitrateKbps.coerceIn(600, 16000),
                    captureAudio
                )
            }, "AstraNativeStart").start()
            return START_NOT_STICKY
        }

        val cb = pendingReadyCallback
        pendingReadyCallback = null
        cb?.invoke(true, null)
        return START_NOT_STICKY
    }

    @SuppressLint("MissingPermission")
    private fun startNativePipeline(
        resultCode: Int,
        resultData: Intent,
        host: String,
        port: Int,
        token: String,
        longEdge: Int,
        fps: Int,
        bitrateKbps: Int,
        captureAudio: Boolean
    ) {
        teardownNativePipeline()
        targetLongEdge = longEdge
        targetFps = fps
        targetBitrateKbps = bitrateKbps

        try {
            // 1. Connect & authenticate TCP "ASTR" ingest socket first
            val sock = Socket()
            sock.tcpNoDelay = true
            sock.sendBufferSize = 1024 * 1024
            sock.connect(InetSocketAddress(host, port), 5000)
            sock.soTimeout = 0
            val out = BufferedOutputStream(sock.getOutputStream(), 64 * 1024)
            val tokBytes = token.toByteArray(Charsets.UTF_8)
            val lenHdr = byteArrayOf((tokBytes.size and 0xFF).toByte(), ((tokBytes.size shr 8) and 0xFF).toByte())
            out.write(lenHdr)
            out.write(tokBytes)
            out.flush()
            synchronized(sendLock) {
                socket = sock
                outStream = out
            }

            // 2. Obtain MediaProjection and register callback BEFORE createVirtualDisplay (Android 14+ requirement!)
            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            val mp = mpm.getMediaProjection(resultCode, resultData)
                ?: throw IllegalStateException("getMediaProjection returned null")
            mediaProjection = mp
            mp.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() {
                    Log.i(TAG, "MediaProjection stopped by system")
                    stopNativeAndNotify("projection_stopped")
                }
            }, mainHandler)

            running.set(true)

            // 3. Start H.264 MediaCodec + VirtualDisplay with auto-orientation listener
            setupVideoEncoderAndDisplay(mp)
            registerDisplayListener()

            // 4. Start internal game audio capture (AudioPlaybackCapture -> Opus, PCM16 fallback)
            var audioOk = false
            if (captureAudio && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val hasPerm = ContextCompat.checkSelfPermission(
                    this,
                    Manifest.permission.RECORD_AUDIO
                ) == PackageManager.PERMISSION_GRANTED
                if (hasPerm) {
                    audioOk = startPlaybackAudioCapture(mp)
                } else {
                    Log.w(TAG, "RECORD_AUDIO not granted; continuing video-only")
                }
            }

            // 5. Start reverse TCP control reader ('K' keyframe, 'B' bitrate, 'N' OS banner notification!)
            ctrlThread = Thread({ controlReaderLoop(sock) }, "AstraCtrlReader").apply { start() }

            val cb = pendingNativeCallback
            pendingNativeCallback = null
            cb?.invoke(true, audioOk, null)
            Log.i(TAG, "Native pipeline active: ${curEncW}x${curEncH}@${targetFps}fps audio=$audioOk -> $host:$port")
        } catch (e: Exception) {
            Log.e(TAG, "Native pipeline startup failed", e)
            teardownNativePipeline()
            val cb = pendingNativeCallback
            pendingNativeCallback = null
            cb?.invoke(false, false, e.message ?: "native_startup_failed")
            stopSelf()
        }
    }

    private fun readDisplaySize(): Triple<Int, Int, Int> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val dm = DisplayMetrics()
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealMetrics(dm)
        val rawW = max(160, dm.widthPixels)
        val rawH = max(160, dm.heightPixels)
        val curLong = max(rawW, rawH)
        val scale = if (curLong > targetLongEdge) targetLongEdge.toDouble() / curLong.toDouble() else 1.0
        val w = max(160, ((rawW * scale).toInt() / 16) * 16)
        val h = max(160, ((rawH * scale).toInt() / 16) * 16)
        return Triple(w, h, dm.densityDpi.coerceAtLeast(160))
    }

    private fun setupVideoEncoderAndDisplay(mp: MediaProjection) {
        val (w, h, dpi) = readDisplaySize()
        curEncW = w
        curEncH = h
        curDpi = dpi

        val fmt = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, targetBitrateKbps * 1000)
            setInteger(MediaFormat.KEY_FRAME_RATE, targetFps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 2)
            setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            }
        }
        val enc = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        enc.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surf = enc.createInputSurface()
        enc.start()

        videoEncoder = enc
        inputSurface = surf

        if (virtualDisplay == null) {
            virtualDisplay = mp.createVirtualDisplay(
                "AstraCastNative",
                w, h, dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                surf, null, mainHandler
            )
        } else {
            virtualDisplay?.resize(w, h, dpi)
            virtualDisplay?.surface = surf
        }

        requestSyncFrame()
        videoThread = Thread({ videoDrainLoop(enc) }, "AstraVideoDrain").apply { start() }
    }

    private fun registerDisplayListener() {
        val dm = getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) {}
            override fun onDisplayRemoved(displayId: Int) {}
            override fun onDisplayChanged(displayId: Int) {
                if (displayId != Display.DEFAULT_DISPLAY || !running.get() || reconfiguringVideo) return
                val (w, h, _) = readDisplaySize()
                if (w != curEncW || h != curEncH) {
                    reconfiguringVideo = true
                    Thread({
                        try {
                            val mp = mediaProjection ?: return@Thread
                            Log.i(TAG, "Display rotated -> rebuilding encoder ${curEncW}x${curEncH} -> ${w}x${h}")
                            val oldEnc = videoEncoder
                            val oldSurf = inputSurface
                            videoEncoder = null
                            inputSurface = null
                            try { oldEnc?.stop(); oldEnc?.release() } catch (_: Exception) {}
                            try { oldSurf?.release() } catch (_: Exception) {}
                            try { videoThread?.join(500) } catch (_: Exception) {}
                            if (running.get()) {
                                setupVideoEncoderAndDisplay(mp)
                            }
                        } finally {
                            reconfiguringVideo = false
                        }
                    }, "AstraRotateVideo").start()
                }
            }
        }
        displayListener = listener
        dm.registerDisplayListener(listener, mainHandler)
    }

    private fun videoDrainLoop(enc: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        val defaultDurUs = (1_000_000 / max(15, targetFps))
        while (running.get() && videoEncoder === enc) {
            try {
                val idx = enc.dequeueOutputBuffer(info, 15_000L)
                if (idx >= 0) {
                    val buf = enc.getOutputBuffer(idx)
                    if (buf != null && info.size > 0) {
                        buf.position(info.offset)
                        buf.limit(info.offset + info.size)
                        val raw = ByteArray(info.size)
                        buf.get(raw)
                        val isCfg = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                        val isKey = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                        if (isCfg) {
                            cachedSpsPps = raw
                            sendAstrFrame(raw, FLAG_CONFIG, CODEC_H264, defaultDurUs)
                        } else {
                            val payload = if (isKey && cachedSpsPps != null && !containsH264Sps(raw)) {
                                val cfg = cachedSpsPps!!
                                ByteArray(cfg.size + raw.size).also {
                                    System.arraycopy(cfg, 0, it, 0, cfg.size)
                                    System.arraycopy(raw, 0, it, cfg.size, raw.size)
                                }
                            } else {
                                raw
                            }
                            val f: Byte = if (isKey) FLAG_KEYFRAME else 0
                            if (!sendAstrFrame(payload, f, CODEC_H264, defaultDurUs)) {
                                enc.releaseOutputBuffer(idx, false)
                                stopNativeAndNotify("socket_write_failed")
                                return
                            }
                        }
                    }
                    enc.releaseOutputBuffer(idx, false)
                }
            } catch (e: Exception) {
                if (running.get() && videoEncoder === enc) {
                    Log.w(TAG, "videoDrainLoop ended: ${e.message}")
                }
                return
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun startPlaybackAudioCapture(mp: MediaProjection): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        return try {
            val sampleRate = 48000
            val channelMask = AudioFormat.CHANNEL_IN_STEREO
            val minBuf = AudioRecord.getMinBufferSize(sampleRate, channelMask, AudioFormat.ENCODING_PCM_16BIT)
            val bufSize = max(minBuf * 2, 3840 * 4)

            val config = AudioPlaybackCaptureConfiguration.Builder(mp)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()

            val record = AudioRecord.Builder()
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(channelMask)
                        .build()
                )
                .setBufferSizeInBytes(bufSize)
                .setAudioPlaybackCaptureConfig(config)
                .build()

            if (record.state != AudioRecord.STATE_INITIALIZED) {
                record.release()
                Log.w(TAG, "AudioRecord not initialized")
                return false
            }

            // Prefer native Android MediaCodec Opus encoder; gracefully fall back to raw PCM16 for pure-Go server transcoding
            var oEnc: MediaCodec? = null
            try {
                val aFmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, sampleRate, 2).apply {
                    setInteger(MediaFormat.KEY_BIT_RATE, 96000)
                    setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
                }
                val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
                codec.configure(aFmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                codec.start()
                oEnc = codec
                Log.i(TAG, "Android MediaCodec Opus encoder active (48kHz stereo 96kbps)")
            } catch (oe: Exception) {
                Log.w(TAG, "MediaCodec audio/opus unavailable, falling back to PCM16 -> server Go Opus: ${oe.message}")
                try { oEnc?.release() } catch (_: Exception) {}
                oEnc = null
            }

            audioRecord = record
            opusEncoder = oEnc
            record.startRecording()

            audioThread = Thread({ audioCaptureLoop(record, oEnc) }, "AstraAudioCapture").apply { start() }
            true
        } catch (e: Exception) {
            Log.w(TAG, "AudioPlaybackCapture failed: ${e.message}")
            false
        }
    }

    private fun audioCaptureLoop(record: AudioRecord, oEnc: MediaCodec?) {
        val pcmBuf = ByteArray(3840) // 20ms @ 48kHz stereo 16-bit LE
        val info = MediaCodec.BufferInfo()
        var ptsUs = 0L

        while (running.get()) {
            val read = readExactPcm(record, pcmBuf)
            if (read <= 0) {
                if (!running.get()) break
                Thread.sleep(5)
                continue
            }
            if (oEnc == null) {
                sendAstrFrame(pcmBuf, FLAG_AUDIO, CODEC_PCM16, 20_000)
                continue
            }

            try {
                val inIdx = oEnc.dequeueInputBuffer(10_000L)
                if (inIdx >= 0) {
                    val inBuf = oEnc.getInputBuffer(inIdx)
                    if (inBuf != null) {
                        inBuf.clear()
                        inBuf.put(pcmBuf, 0, read)
                        oEnc.queueInputBuffer(inIdx, 0, read, ptsUs, 0)
                        ptsUs += 20_000L
                    }
                }
                while (running.get()) {
                    val outIdx = oEnc.dequeueOutputBuffer(info, 0L)
                    if (outIdx >= 0) {
                        val outBuf = oEnc.getOutputBuffer(outIdx)
                        val isCfg = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                        if (outBuf != null && info.size > 0 && !isCfg) {
                            outBuf.position(info.offset)
                            outBuf.limit(info.offset + info.size)
                            val pkt = ByteArray(info.size)
                            outBuf.get(pkt)
                            sendAstrFrame(pkt, FLAG_AUDIO, CODEC_OPUS, 20_000)
                        }
                        oEnc.releaseOutputBuffer(outIdx, false)
                    } else {
                        break
                    }
                }
            } catch (e: Exception) {
                if (running.get()) {
                    Log.w(TAG, "audioCaptureLoop encoder error: ${e.message}")
                }
                return
            }
        }
    }

    private fun readExactPcm(record: AudioRecord, dst: ByteArray): Int {
        var got = 0
        while (running.get() && got < dst.size) {
            val n = record.read(dst, got, dst.size - got)
            if (n > 0) {
                got += n
            } else if (n == 0) {
                Thread.sleep(2)
            } else {
                return n
            }
        }
        return got
    }

    private fun sendAstrFrame(payload: ByteArray, flags: Byte, codecId: Byte, durationUs: Int): Boolean {
        val hdr = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
            .putInt(FRAME_MAGIC)
            .put(flags)
            .put(codecId)
            .putShort(0)
            .putInt(payload.size)
            .putInt(durationUs)
            .array()
        synchronized(sendLock) {
            val os = outStream ?: return false
            return try {
                os.write(hdr)
                os.write(payload)
                os.flush()
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun controlReaderLoop(sock: Socket) {
        try {
            val dis = DataInputStream(BufferedInputStream(sock.getInputStream()))
            while (running.get()) {
                val cmd = dis.readUnsignedByte()
                when (cmd) {
                    0x4B -> requestSyncFrame() // 'K'
                    0x42 -> { // 'B' + uint32 LE kbps
                        val b = ByteArray(4)
                        dis.readFully(b)
                        val kbps = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN).int
                        applyDynamicBitrate(kbps.coerceIn(500, 16000))
                    }
                    0x4E -> { // 'N' + uint16 LE len + UTF-8 JSON {"id","title","body"}
                        val lenBuf = ByteArray(2)
                        dis.readFully(lenBuf)
                        val len = ByteBuffer.wrap(lenBuf).order(ByteOrder.LITTLE_ENDIAN).short.toInt() and 0xFFFF
                        if (len in 1..4096) {
                            val jsonBuf = ByteArray(len)
                            dis.readFully(jsonBuf)
                            val obj = JSONObject(String(jsonBuf, Charsets.UTF_8))
                            postDuelAlert(
                                this,
                                obj.optString("title", "AstroDX 赛场提示"),
                                obj.optString("body", ""),
                                obj.optString("id", "")
                            )
                        }
                    }
                }
            }
        } catch (_: Exception) {
            if (running.get()) {
                stopNativeAndNotify("server_disconnected")
            }
        }
    }

    private fun requestSyncFrame() {
        val enc = videoEncoder ?: return
        try {
            val b = Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) }
            enc.setParameters(b)
        } catch (_: Exception) {}
    }

    private fun applyDynamicBitrate(kbps: Int) {
        targetBitrateKbps = kbps
        val enc = videoEncoder ?: return
        try {
            val b = Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, kbps * 1000) }
            enc.setParameters(b)
        } catch (_: Exception) {}
    }

    private fun containsH264Sps(data: ByteArray): Boolean {
        var i = 0
        while (i + 4 < data.size) {
            if (data[i].toInt() == 0 && data[i + 1].toInt() == 0 && data[i + 2].toInt() == 1) {
                if ((data[i + 3].toInt() and 0x1F) == 7) return true
                i += 4
            } else {
                i++
            }
        }
        return false
    }

    private fun stopNativeAndNotify(reason: String) {
        if (!running.getAndSet(false)) return
        teardownNativePipeline()
        onNativeBroadcastStopped?.invoke(reason)
        stopSelf()
    }

    private fun teardownNativePipeline() {
        running.set(false)
        displayListener?.let {
            try {
                (getSystemService(Context.DISPLAY_SERVICE) as DisplayManager).unregisterDisplayListener(it)
            } catch (_: Exception) {}
        }
        displayListener = null

        synchronized(sendLock) {
            try { outStream?.close() } catch (_: Exception) {}
            try { socket?.close() } catch (_: Exception) {}
            outStream = null
            socket = null
        }

        try { audioRecord?.stop(); audioRecord?.release() } catch (_: Exception) {}
        audioRecord = null
        try { opusEncoder?.stop(); opusEncoder?.release() } catch (_: Exception) {}
        opusEncoder = null

        try { virtualDisplay?.release() } catch (_: Exception) {}
        virtualDisplay = null
        try { videoEncoder?.stop(); videoEncoder?.release() } catch (_: Exception) {}
        videoEncoder = null
        try { inputSurface?.release() } catch (_: Exception) {}
        inputSurface = null

        try { mediaProjection?.stop() } catch (_: Exception) {}
        mediaProjection = null
        cachedSpsPps = null
    }

    override fun onDestroy() {
        teardownNativePipeline()
        super.onDestroy()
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
