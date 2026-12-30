package com.example.rovo_mobile

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rovo/background")
        channel.setMethodCallHandler { call, result ->
            if (call.method != "update") return@setMethodCallHandler result.notImplemented()
            val link = call.argument<Boolean>("link") == true
            val trip = call.argument<Boolean>("trip") == true
            if (link || trip) {
                if (!DriveService.allowed(this, link, trip)) {
                    return@setMethodCallHandler result.error("not_allowed", "permission not granted yet", null)
                }
                askToShowNotification()
            }
            try {
                DriveService.update(this, link, trip)
                result.success(null)
            } catch (error: IllegalStateException) {
                result.error("not_allowed", error.message, null)  // Android 12: not from the background
            }
        }
    }

    /** The service works without it, but then its notification is hidden. Android asks at most twice. */
    private fun askToShowNotification() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 71)
        }
    }
}
