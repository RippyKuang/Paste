package dev.paste.paste_app

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.RectF
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import android.view.InputDevice
import android.view.ViewGroup
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL_NAME = "dev.paste.paste_app/platform"
        private const val REQ_CAPTURE_PHOTO = 9401
    }

    private var platformChannel: MethodChannel? = null
    private var stylusOverlay: PasteStylusOverlayView? = null
    private var pendingCameraResult: MethodChannel.Result? = null
    private var pendingCameraFile: File? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        preferHighestRefreshRate()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        platformChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openUrl" -> handleOpenUrl(call, result)
                "showPdfFolder" -> {
                    val path = call.argument<String>("path").orEmpty()
                    val title = call.argument<String>("title").orEmpty()
                    result.success(PdfFolderProvider.show(this, File(path), title))
                }
                "captureCameraPhoto" -> handleCaptureCameraPhoto(result)
                "configureStylusOverlay" -> handleConfigureStylusOverlay(call, result)
                "getDeviceProfile" -> result.success(buildDeviceProfile())
                "getFingerAction" -> result.success(getPreferences(MODE_PRIVATE).getString("fingerAction", null))
                "setFingerAction" -> {
                    getPreferences(MODE_PRIVATE).edit().putString("fingerAction", call.arguments as String).apply()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onPostResume() {
        super.onPostResume()
        ensureStylusOverlayAttached()
    }

    private fun ensureStylusOverlayAttached() {
        if (stylusOverlay != null) return
        val contentRoot = findViewById<ViewGroup>(android.R.id.content) ?: return
        val overlay = PasteStylusOverlayView(this) { payload, onCommitted ->
            val ch = platformChannel
            if (ch == null) {
                onCommitted()
            } else {
                ch.invokeMethod(
                    "onNativeStrokeCompleted",
                    payload,
                    object : MethodChannel.Result {
                        override fun success(res: Any?) = onCommitted()
                        override fun error(code: String, msg: String?, details: Any?) = onCommitted()
                        override fun notImplemented() = onCommitted()
                    },
                )
            }
        }
        // Keep palms in the same MotionEvent stream as the pen. Flutter handles
        // mixed input when a finger was already down before the pen landed.
        contentRoot.isMotionEventSplittingEnabled = false
        contentRoot.addView(
            overlay,
            ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        stylusOverlay = overlay
    }

    private fun handleConfigureStylusOverlay(call: MethodCall, result: MethodChannel.Result) {
        ensureStylusOverlayAttached()
        val overlay = stylusOverlay
        if (overlay == null) {
            result.success(false)
            return
        }
        val enabled = call.argument<Boolean>("enabled") ?: false
        val tool = call.argument<String>("tool") ?: "pen"
        val colorLong = call.argument<Number>("colorArgb")?.toLong() ?: 0xFF1D4ED8L
        val strokeWidthPx = call.argument<Number>("strokeWidthPx")?.toFloat() ?: 4.0f
        val opacity = call.argument<Number>("opacity")?.toFloat() ?: 1.0f

        fun toRect(values: Map<String, Number>) = RectF(
            values.getValue("l").toFloat(), values.getValue("t").toFloat(),
            values.getValue("r").toFloat(), values.getValue("b").toFloat(),
        )
        val bounds = call.argument<Map<String, Number>>("canvasBoundsPx")?.let(::toRect)

        overlay.configure(
            enabled = enabled,
            itemId = call.argument<String>("itemId"),
            tool = tool,
            colorArgb = colorLong.toInt(),
            strokeWidthPx = strokeWidthPx,
            widthPt = call.argument<Number>("widthPt")?.toDouble() ?: 2.0,
            opacity = opacity,
            canvasBoundsPx = bounds,
        )
        result.success(true)
    }

    private fun handleOpenUrl(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url")?.trim()
        if (url.isNullOrEmpty()) {
            result.error("INVALID_URL", "Missing url", null)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            result.success(true)
        } catch (e: Throwable) {
            result.error("OPEN_URL_FAILED", e.message, null)
        }
    }

    private fun handleCaptureCameraPhoto(result: MethodChannel.Result) {
        if (pendingCameraResult != null) {
            result.error("CAMERA_BUSY", "Camera capture already in progress", null)
            return
        }
        try {
            val cameraDir = File(cacheDir, "paste_camera").apply { mkdirs() }
            val photoFile = File(cameraDir, "paste_photo_${System.currentTimeMillis()}.jpg")
            val photoUri = FileProvider.getUriForFile(
                this,
                "${applicationContext.packageName}.fileprovider",
                photoFile,
            )
            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, photoUri)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            if (intent.resolveActivity(packageManager) == null) {
                result.success(null)
                return
            }
            pendingCameraResult = result
            pendingCameraFile = photoFile
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_CAPTURE_PHOTO)
        } catch (e: Throwable) {
            pendingCameraResult = null
            pendingCameraFile = null
            result.error("CAMERA_ERROR", e.message, null)
        }
    }

    @Deprecated("Deprecated in Android Activity API; retained for FlutterActivity compatibility")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_CAPTURE_PHOTO) {
            val res = pendingCameraResult
            val file = pendingCameraFile
            pendingCameraResult = null
            pendingCameraFile = null
            if (res != null) {
                if (resultCode == Activity.RESULT_OK && file != null && file.exists() && file.length() > 0) {
                    res.success(file.absolutePath)
                } else {
                    file?.delete()
                    res.success(null)
                }
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun buildDeviceProfile(): Map<String, Any> {
        val hasStylus = InputDevice.getDeviceIds().any { id ->
            val dev = InputDevice.getDevice(id)
            dev != null &&
                ((dev.sources and InputDevice.SOURCE_STYLUS) == InputDevice.SOURCE_STYLUS ||
                    (dev.sources and InputDevice.SOURCE_BLUETOOTH_STYLUS) == InputDevice.SOURCE_BLUETOOTH_STYLUS)
        }
        val hasCamera = packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
        val refreshRate = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.refreshRate ?: 60f
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay?.refreshRate ?: 60f
        }
        return mapOf(
            "isAndroid" to true,
            "sdkInt" to Build.VERSION.SDK_INT,
            "hasStylusHardware" to hasStylus,
            "hasCamera" to hasCamera,
            "refreshRate" to refreshRate.toDouble(),
            "model" to (Build.MODEL ?: "Android"),
        )
    }

    private fun preferHighestRefreshRate() {
        try {
            val displayObj = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            } ?: return
            val bestMode = displayObj.supportedModes.maxByOrNull { it.refreshRate } ?: return
            val params = window.attributes
            if (params.preferredDisplayModeId != bestMode.modeId) {
                params.preferredDisplayModeId = bestMode.modeId
                window.attributes = params
            }
        } catch (_: Throwable) {
            // Non-fatal on emulators / restricted displays
        }
    }
}
