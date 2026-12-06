package com.example.upi_extractor

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.example.upi_extractor/floating_capture"
        private const val REQUEST_MEDIA_PROJECTION = 9101
        private const val REQUEST_OVERLAY_PERMISSION = 9102
        private const val REQUEST_NOTIFICATIONS = 9103
    }

    private var methodChannel: MethodChannel? = null
    private var pendingStartResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)

        FloatingCaptureService.onScreenshotCaptured = { filePath ->
            mainHandler.post {
                methodChannel?.invokeMethod("onScreenshotCaptured", filePath)
            }
        }

        FloatingCaptureService.onServiceStateChanged = { running ->
            mainHandler.post {
                methodChannel?.invokeMethod("onServiceStateChanged", running)
            }
        }

        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "isRunning" -> {
                    result.success(FloatingCaptureService.isRunning)
                }
                "hasOverlayPermission" -> {
                    val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        Settings.canDrawOverlays(this)
                    } else {
                        true
                    }
                    result.success(granted)
                }
                "requestOverlayPermission" -> {
                    openOverlaySettings()
                    result.success(true)
                }
                "startFloatingService" -> {
                    handleStartFloatingService(result)
                }
                "stopFloatingService" -> {
                    val stopIntent = Intent(this, FloatingCaptureService::class.java).apply {
                        action = FloatingCaptureService.ACTION_STOP
                    }
                    startService(stopIntent)
                    result.success(true)
                }
                "showResultNotification" -> {
                    val title = call.argument<String>("title") ?: "UPI Extracted"
                    val message = call.argument<String>("message") ?: ""
                    FloatingCaptureService.showResultNotification(this, title, message)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openOverlaySettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:$packageName")
            )
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_OVERLAY_PERMISSION)
        }
    }

    private fun handleStartFloatingService(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
            openOverlaySettings()
            result.success("needs_overlay")
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQUEST_NOTIFICATIONS
                )
            }
        }

        if (FloatingCaptureService.isRunning) {
            result.success("started")
            return
        }

        pendingStartResult?.error("CANCELLED", "Superseded by new request", null)
        pendingStartResult = result

        val projectionManager =
            getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        @Suppress("DEPRECATION")
        startActivityForResult(
            projectionManager.createScreenCaptureIntent(),
            REQUEST_MEDIA_PROJECTION
        )
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_MEDIA_PROJECTION) {
            val res = pendingStartResult
            pendingStartResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                val serviceIntent = Intent(this, FloatingCaptureService::class.java).apply {
                    action = FloatingCaptureService.ACTION_START
                    putExtra(FloatingCaptureService.EXTRA_RESULT_CODE, resultCode)
                    putExtra(FloatingCaptureService.EXTRA_RESULT_DATA, data)
                }
                ContextCompat.startForegroundService(this, serviceIntent)
                res?.success("started")
            } else {
                res?.success("denied")
            }
        }
    }

    override fun onDestroy() {
        FloatingCaptureService.onScreenshotCaptured = null
        FloatingCaptureService.onServiceStateChanged = null
        super.onDestroy()
    }
}
