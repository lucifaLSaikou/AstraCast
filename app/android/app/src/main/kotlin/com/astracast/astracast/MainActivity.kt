package com.astracast.astracast

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val captureChannel = "com.astracast/capture"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, captureChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "prepareScreenCapture" -> {
                        val title = call.argument<String>("title") ?: "AstraCast 星穹映界正在共享屏幕"
                        val desc = call.argument<String>("description") ?: "1080p60 硬件加速投映中"
                        AstraScreenCaptureService.start(this, title, desc)
                        result.success(true)
                    }
                    "stopScreenCapture" -> {
                        AstraScreenCaptureService.stop(this)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        AstraScreenCaptureService.stop(this)
        super.onDestroy()
    }
}
