package com.example.ketion

import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.WindowManager
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.ArrayList
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.example.ketion/assistive_ball"
    private val SHARE_CHANNEL = "com.example.ketion/share_target"
    private var shareMethodChannel: MethodChannel? = null
    private var isShareChannelReady = false
    private val pendingShares = mutableListOf<Map<String, Any?>>()
    private val shareExecutor = Executors.newSingleThreadExecutor()
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var lastBallX: Int = -1
    private var lastBallY: Int = -1
    private var lastBallSize: Int = -1

    override fun getBackgroundMode(): BackgroundMode {
        return BackgroundMode.transparent
    }

    companion object {
        private var methodChannel: MethodChannel? = null

        fun notifyPositionChanged(x: Double, y: Double) {
            methodChannel?.invokeMethod("onPositionChanged", mapOf("x" to x, "y" to y))
        }

        fun notifyBallClicked(): Boolean {
            return if (methodChannel != null) {
                methodChannel?.invokeMethod("onBallClicked", null)
                true
            } else {
                false
            }
        }

        fun notifyHideBall() {
            methodChannel?.invokeMethod("hideOverlay", null)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }

        handleIncomingShareIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "checkOverlayPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        result.success(Settings.canDrawOverlays(this))
                    } else {
                        result.success(true)
                    }
                }
                "requestOverlayPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
                        pendingPermissionResult = result
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                    } else {
                        result.success(true)
                    }
                }
                "showOverlay" -> {
                    val x = (call.argument<Double>("x") ?: 1.0).toFloat()
                    val y = (call.argument<Double>("y") ?: 1.0).toFloat()
                    AssistiveBallService.startService(this, x, y)
                    result.success(null)
                }
                "hideOverlay" -> {
                    AssistiveBallService.stopService(this)
                    result.success(null)
                }
                "updatePosition" -> {
                    val x = (call.argument<Double>("x") ?: 1.0).toFloat()
                    val y = (call.argument<Double>("y") ?: 1.0).toFloat()
                    AssistiveBallService.updatePosition(this, x, y)
                    result.success(null)
                }
                "setOverlayWindowMode" -> {
                    val enable = call.argument<Boolean>("enable") ?: false
                    configureFloatingDialogMode(enable)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        val shareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL)
        shareMethodChannel = shareChannel
        shareChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingShares" -> {
                    isShareChannelReady = true
                    val list = synchronized(pendingShares) {
                        val copy = ArrayList(pendingShares)
                        pendingShares.clear()
                        copy
                    }
                    result.success(list)
                }
                "clearPendingShares" -> {
                    synchronized(pendingShares) {
                        pendingShares.clear()
                    }
                    result.success(null)
                }
                "setActiveNoteId" -> {
                    val noteId = call.argument<String>("noteId")
                    val prefs = getSharedPreferences("ketion_share_prefs", android.content.Context.MODE_PRIVATE)
                    prefs.edit().putString("last_opened_note_id", noteId).apply()
                    result.success(null)
                }
                "getLastOpenedNoteId" -> {
                    val prefs = getSharedPreferences("ketion_share_prefs", android.content.Context.MODE_PRIVATE)
                    result.success(prefs.getString("last_opened_note_id", null))
                }
                else -> result.notImplemented()
            }
        }

        processIntentAction(intent)
    }

    private fun configureFloatingDialogMode(enable: Boolean) {
        if (enable) {
            val dm = resources.displayMetrics
            val density = dm.density
            val widthPx = (280 * density).toInt().coerceAtMost((dm.widthPixels * 0.75f).toInt())
            val heightPx = (320 * density).toInt().coerceAtMost((dm.heightPixels * 0.50f).toInt())

            window.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)

            val bX = if (lastBallX >= 0) lastBallX else dm.widthPixels - (60 * density).toInt()
            val bY = if (lastBallY >= 0) lastBallY else (100 * density).toInt()
            val bSize = if (lastBallSize > 0) lastBallSize else (52 * density).toInt()

            val isLeft = bX < (dm.widthPixels / 2)
            val posX = if (isLeft) {
                bX + bSize + (8 * density).toInt()
            } else {
                bX - widthPx - (8 * density).toInt()
            }.coerceIn(12, (dm.widthPixels - widthPx - 12).coerceAtLeast(12))

            val posY = (bY - (20 * density).toInt()).coerceIn(
                (24 * density).toInt(),
                (dm.heightPixels - heightPx - (24 * density).toInt()).coerceAtLeast(24)
            )

            window.setGravity(Gravity.TOP or Gravity.START)
            val params = window.attributes
            params.x = posX
            params.y = posY
            params.dimAmount = 0.0f
            params.flags = params.flags and WindowManager.LayoutParams.FLAG_DIM_BEHIND.inv()
            window.attributes = params

            window.setLayout(widthPx, heightPx)
            window.addFlags(
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
            )
        } else {
            window.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
            val params = window.attributes
            params.x = 0
            params.y = 0
            params.dimAmount = 0.0f
            window.attributes = params
            window.clearFlags(
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                WindowManager.LayoutParams.FLAG_DIM_BEHIND
            )
            moveTaskToBack(true)
        }
    }

    override fun onTouchEvent(event: MotionEvent?): Boolean {
        if (event?.action == MotionEvent.ACTION_OUTSIDE) {
            methodChannel?.invokeMethod("closeFloatingNote", null)
            configureFloatingDialogMode(false)
            return true
        }
        return super.onTouchEvent(event)
    }

    private fun processIntentAction(intent: Intent?) {
        if (intent == null) return
        val ballX = intent.getIntExtra("ball_x", -1)
        val ballY = intent.getIntExtra("ball_y", -1)
        val ballSize = intent.getIntExtra("ball_size", -1)
        if (ballX >= 0) lastBallX = ballX
        if (ballY >= 0) lastBallY = ballY
        if (ballSize > 0) lastBallSize = ballSize

        val action = intent.getStringExtra("action")
        when (action) {
            "quick_note" -> {
                configureFloatingDialogMode(true)
                methodChannel?.invokeMethod("openQuickNote", mapOf("isStandalone" to true))
                intent.removeExtra("action")
            }
            "note_selector" -> {
                configureFloatingDialogMode(true)
                methodChannel?.invokeMethod("openNoteSelector", mapOf("isStandalone" to true))
                intent.removeExtra("action")
            }
            else -> {
                if (intent.getBooleanExtra("from_assistive_ball", false)) {
                    intent.removeExtra("from_assistive_ball")
                    methodChannel?.invokeMethod("onBallClicked", null)
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        pendingPermissionResult?.let { res ->
            val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                Settings.canDrawOverlays(this)
            } else {
                true
            }
            res.success(granted)
            pendingPermissionResult = null
        }

        processIntentAction(intent)
    }

    override fun onDestroy() {
        pendingPermissionResult = null
        isShareChannelReady = false
        shareExecutor.shutdownNow()
        if (methodChannel != null) {
            methodChannel = null
        }
        shareMethodChannel = null
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        processIntentAction(intent)
        handleIncomingShareIntent(intent)
    }

    private fun handleIncomingShareIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE && action != Intent.ACTION_VIEW) return

        val receivedItems = mutableListOf<Map<String, Any?>>()

        try {
            val mimeType = intent.type ?: "application/octet-stream"
            val urisToProcess = mutableListOf<Uri>()

            if (action == Intent.ACTION_VIEW) {
                intent.data?.let { dataUri ->
                    val scheme = dataUri.scheme?.lowercase()
                    if (scheme == "http" || scheme == "https") {
                        receivedItems.add(
                            mapOf(
                                "type" to "link",
                                "name" to dataUri.toString(),
                                "url" to dataUri.toString()
                            )
                        )
                    } else if (scheme == "content" || scheme == "file") {
                        urisToProcess.add(dataUri)
                    } else if (scheme == "ketion") {
                        // Internal custom scheme trigger handled without creating an attachment item.
                    }
                }
            } else if (action == Intent.ACTION_SEND) {
                val extraStream = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                }
                extraStream?.let { urisToProcess.add(it) }

                val extraText = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (!extraText.isNullOrBlank()) {
                    receivedItems.add(buildTextOrLinkItem(extraText))
                }
            } else if (action == Intent.ACTION_SEND_MULTIPLE) {
                val extraStreams = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                }
                extraStreams?.forEach { urisToProcess.add(it) }

                val extraText = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (!extraText.isNullOrBlank()) {
                    receivedItems.add(buildTextOrLinkItem(extraText))
                }
            }

            // Also inspect ClipData for additional/fallback URIs and texts
            intent.clipData?.let { clipData ->
                for (i in 0 until clipData.itemCount) {
                    val clipItem = clipData.getItemAt(i)
                    val clipUri = clipItem.uri
                    if (clipUri != null) {
                        if (!urisToProcess.contains(clipUri)) {
                            urisToProcess.add(clipUri)
                        }
                    } else if (urisToProcess.isEmpty()) {
                        val clipText = (clipItem.text ?: clipItem.coerceToText(this))?.toString()
                        if (!clipText.isNullOrBlank() &&
                            receivedItems.none { it["type"] == "text" || it["type"] == "link" }
                        ) {
                            receivedItems.add(buildTextOrLinkItem(clipText))
                        }
                    }
                }
            }

            val urisSnapshot = urisToProcess.toList()
            if (urisSnapshot.isEmpty()) {
                deliverIncomingShareItems(receivedItems)
                return
            }

            // Copy potentially large shared files (e.g. > 40 MB videos/PDFs) off the UI thread.
            val immediateItems = receivedItems.toList()
            shareExecutor.execute {
                pruneStaleIncomingShareCache()
                val extractedItems = mutableListOf<Map<String, Any?>>()
                extractedItems.addAll(immediateItems)
                for (uri in urisSnapshot) {
                    processUri(uri, mimeType)?.let { extractedItems.add(it) }
                }
                if (extractedItems.isNotEmpty()) {
                    runOnUiThread {
                        if (!isDestroyed && !isFinishing) {
                            deliverIncomingShareItems(extractedItems)
                        }
                    }
                }
            }
        } catch (e: Exception) {
            android.util.Log.e("MainActivity", "Failed to extract shared items", e)
        }
    }

    private fun deliverIncomingShareItems(receivedItems: List<Map<String, Any?>>) {
        if (receivedItems.isEmpty()) return
        if (shareMethodChannel != null && isShareChannelReady) {
            shareMethodChannel?.invokeMethod("onShareReceived", receivedItems)
        } else {
            synchronized(pendingShares) {
                pendingShares.addAll(receivedItems)
            }
        }
    }

    private fun pruneStaleIncomingShareCache() {
        val shareDir = File(cacheDir, "shared_incoming")
        if (!shareDir.exists()) return
        val cutoffMs = System.currentTimeMillis() - 24L * 60L * 60L * 1000L
        shareDir.listFiles()?.forEach { staleFile ->
            if (staleFile.isFile && staleFile.lastModified() < cutoffMs) {
                staleFile.delete()
            }
        }
    }

    private fun buildTextOrLinkItem(rawText: String): Map<String, Any?> {
        val trimmed = rawText.trim()
        val isUrl = (trimmed.startsWith("http://") || trimmed.startsWith("https://")) &&
            !trimmed.any { it.isWhitespace() }
        return mapOf(
            "type" to if (isUrl) "link" else "text",
            "name" to if (isUrl) trimmed else "Shared Text",
            "url" to if (isUrl) trimmed else null,
            "text" to if (!isUrl) rawText else null
        )
    }

    private data class OpenedUriStream(
        val inputStream: java.io.InputStream,
        val resolvedStreamMimeType: String?
    )

    private fun openSharedInputStream(uri: Uri): OpenedUriStream? {
        if (uri.scheme == "file" && uri.path != null) {
            return OpenedUriStream(File(uri.path!!).inputStream(), null)
        }

        try {
            contentResolver.openInputStream(uri)?.let {
                return OpenedUriStream(it, null)
            }
        } catch (e: Exception) {
            android.util.Log.w("MainActivity", "openInputStream failed for $uri: ${e.message}")
        }

        try {
            contentResolver.openAssetFileDescriptor(uri, "r")?.createInputStream()?.let {
                return OpenedUriStream(it, null)
            }
        } catch (e: Exception) {
            android.util.Log.w("MainActivity", "openAssetFileDescriptor failed for $uri: ${e.message}")
        }

        val streamTypes = try {
            contentResolver.getStreamTypes(uri, "*/*")
        } catch (_: Exception) {
            null
        }
        if (streamTypes != null) {
            for (streamMime in streamTypes) {
                try {
                    val afd = contentResolver.openTypedAssetFileDescriptor(uri, streamMime, null)
                    if (afd != null) {
                        return OpenedUriStream(afd.createInputStream(), streamMime)
                    }
                } catch (e: Exception) {
                    android.util.Log.w("MainActivity", "openTypedAssetFileDescriptor($streamMime) failed for $uri: ${e.message}")
                }
            }
        }
        return null
    }

    private fun processUri(uri: Uri, fallbackMimeType: String): Map<String, Any?>? {
        var destFile: File? = null
        return try {
            var name: String? = null
            var size: Long? = null
            if (uri.scheme == "content") {
                try {
                    val projection = arrayOf(
                        android.provider.OpenableColumns.DISPLAY_NAME,
                        android.provider.OpenableColumns.SIZE
                    )
                    contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                        if (cursor.moveToFirst()) {
                            val nameIndex = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                            val sizeIndex = cursor.getColumnIndex(android.provider.OpenableColumns.SIZE)
                            if (nameIndex != -1 && !cursor.isNull(nameIndex)) {
                                name = cursor.getString(nameIndex)
                            }
                            if (sizeIndex != -1 && !cursor.isNull(sizeIndex)) {
                                size = cursor.getLong(sizeIndex)
                            }
                        }
                    }
                } catch (queryEx: Exception) {
                    android.util.Log.w("MainActivity", "Failed to query OpenableColumns for $uri: ${queryEx.message}")
                }
            }
            if (name.isNullOrBlank()) {
                name = uri.lastPathSegment ?: "shared_file_${System.currentTimeMillis()}"
            }
            name = name!!.substringAfterLast('/').substringAfterLast(':')
            if (name.isNullOrBlank()) {
                name = "shared_file_${System.currentTimeMillis()}"
            }

            val opened = openSharedInputStream(uri) ?: return null
            val resolvedFromResolver = if (uri.scheme == "content") contentResolver.getType(uri) else null
            val rawExt = MimeTypeMap.getFileExtensionFromUrl(name)?.lowercase()
                ?.takeIf { it.isNotEmpty() }
                ?: name?.substringAfterLast('.', "")?.lowercase()?.takeIf { it.isNotEmpty() && it != name?.lowercase() }
            val resolvedFromExt = if (!rawExt.isNullOrEmpty()) {
                MimeTypeMap.getSingleton().getMimeTypeFromExtension(rawExt)
                    ?: inferFallbackMimeType(rawExt)
            } else {
                null
            }
            val normalizedFallback = if (fallbackMimeType.isBlank() || fallbackMimeType == "*/*") {
                "application/octet-stream"
            } else {
                fallbackMimeType
            }
            val mimeType = opened.resolvedStreamMimeType?.takeIf { it.isNotBlank() && it != "application/octet-stream" }
                ?: resolvedFromResolver?.takeIf { it != "application/octet-stream" }
                ?: resolvedFromExt
                ?: resolvedFromResolver
                ?: normalizedFallback

            var finalName = name!!
            val currentExt = finalName.substringAfterLast('.', "").lowercase()
            val hasGenericExt = !finalName.contains('.') || currentExt == "bin" || currentExt == "tmp"
            if (hasGenericExt && mimeType != "application/octet-stream") {
                val inferredExt = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)
                    ?: inferExtensionFromMimeType(mimeType)
                if (!inferredExt.isNullOrBlank()) {
                    val baseName = if (finalName.contains('.')) finalName.substringBeforeLast('.') else finalName
                    finalName = "${if (baseName.isBlank()) "shared_file" else baseName}.$inferredExt"
                }
            }

            val safeName = finalName.replace(Regex("[^a-zA-Z0-9._-]"), "_")
            val shareDir = File(cacheDir, "shared_incoming")
            if (!shareDir.exists()) shareDir.mkdirs()

            val uniqueId = UUID.randomUUID().toString().take(8)
            val targetFile = File(shareDir, "${System.currentTimeMillis()}_${uniqueId}_$safeName")
            destFile = targetFile

            opened.inputStream.use { input ->
                targetFile.outputStream().use { output ->
                    input.copyTo(output, bufferSize = 65536)
                }
            }

            val diskLength = targetFile.length()
            val resolvedSize = if (diskLength > 0L) diskLength else (size ?: 0L)

            mapOf(
                "type" to "file",
                "name" to finalName,
                "localPath" to targetFile.absolutePath,
                "mimeType" to mimeType,
                "size" to resolvedSize
            )
        } catch (e: Exception) {
            destFile?.delete()
            android.util.Log.e("MainActivity", "Failed to process shared URI: $uri", e)
            null
        }
    }

    private fun inferExtensionFromMimeType(mimeType: String): String? {
        return when (mimeType.lowercase().substringBefore(';').trim()) {
            "application/pdf" -> "pdf"
            "image/jpeg" -> "jpg"
            "image/png" -> "png"
            "image/gif" -> "gif"
            "image/webp" -> "webp"
            "image/heic" -> "heic"
            "image/heif" -> "heif"
            "image/avif" -> "avif"
            "image/x-adobe-dng" -> "dng"
            "video/mp4" -> "mp4"
            "video/quicktime" -> "mov"
            "video/x-m4v" -> "m4v"
            "video/x-matroska" -> "mkv"
            "video/webm" -> "webm"
            "audio/mpeg" -> "mp3"
            "audio/mp4" -> "m4a"
            "audio/wav" -> "wav"
            "audio/aac" -> "aac"
            "audio/ogg" -> "ogg"
            "text/plain" -> "txt"
            "text/markdown" -> "md"
            "text/html" -> "html"
            "text/csv" -> "csv"
            "application/json" -> "json"
            "application/xml", "text/xml" -> "xml"
            "application/rtf", "text/rtf" -> "rtf"
            "application/zip" -> "zip"
            "application/msword" -> "doc"
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> "docx"
            "application/vnd.ms-excel" -> "xls"
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" -> "xlsx"
            "application/vnd.ms-powerpoint" -> "ppt"
            "application/vnd.openxmlformats-officedocument.presentationml.presentation" -> "pptx"
            else -> null
        }
    }

    private fun inferFallbackMimeType(ext: String): String? {
        return when (ext) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "gif" -> "image/gif"
            "webp" -> "image/webp"
            "bmp" -> "image/bmp"
            "svg" -> "image/svg+xml"
            "heic" -> "image/heic"
            "heif" -> "image/heif"
            "avif" -> "image/avif"
            "dng" -> "image/x-adobe-dng"
            "mp4" -> "video/mp4"
            "mov" -> "video/quicktime"
            "m4v" -> "video/x-m4v"
            "avi" -> "video/x-msvideo"
            "mkv" -> "video/x-matroska"
            "webm" -> "video/webm"
            "3gp" -> "video/3gpp"
            "wmv" -> "video/x-ms-wmv"
            "flv" -> "video/x-flv"
            "mp3" -> "audio/mpeg"
            "wav" -> "audio/wav"
            "m4a" -> "audio/mp4"
            "aac" -> "audio/aac"
            "ogg" -> "audio/ogg"
            "opus" -> "audio/opus"
            "flac" -> "audio/flac"
            "pdf" -> "application/pdf"
            "md", "markdown" -> "text/markdown"
            "txt", "log" -> "text/plain"
            "csv" -> "text/csv"
            "html", "htm" -> "text/html"
            "rtf" -> "application/rtf"
            "json" -> "application/json"
            "xml" -> "application/xml"
            "zip" -> "application/zip"
            "doc" -> "application/msword"
            "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            "xls" -> "application/vnd.ms-excel"
            "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
            "ppt" -> "application/vnd.ms-powerpoint"
            "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
            else -> null
        }
    }
}
