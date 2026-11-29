package com.chemnote.app

import android.Manifest
import android.app.Activity
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.media.MediaScannerConnection
import android.media.PlaybackParams
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val HARDWARE_CHANNEL = "com.chemnote.app/hardware"
        private const val STYLUS_BUTTON_DEBOUNCE_MS = 450L
        private const val STYLUS_PALM_COOLDOWN_MS = 110L
        private const val STYLUS_HOVER_TIMEOUT_MS = 180L
        private const val STYLUS_DOWN_STALE_MS = 4000L
        private const val TOOL_TYPE_PALM_VALUE = 5
        private const val REQ_RECORD_AUDIO = 4012
        private const val REQ_READ_IMAGES = 4013
        private const val REQ_PICK_GALLERY = 4014
        private const val REQ_PICK_DOCUMENT = 4015
    }

    private var hardwareChannel: MethodChannel? = null
    private var lastStylusDoubleTapMs: Long = 0L
    private var lastStylusTriggerEventTime: Long = -1L
    private var stylusPrimaryButtonDown: Boolean = false
    private var keyEventHandlesStylusButton: Boolean = false

    private var editorPalmShieldEnabled: Boolean = false
    private var editorStylusPanMode: Boolean = false
    private var isNativeStylusDown: Boolean = false
    private var isNativeStylusHovering: Boolean = false
    private var lastNativeStylusHoverMs: Long = 0L
    private var lastNativeStylusActiveMs: Long = 0L
    private var suppressCurrentTouchStream: Boolean = false
    private var isDispatchingUnrolledStylus: Boolean = false
    private var nativeSynthesizedStylusActive: Boolean = false
    private var nativeSynthesizedStylusPointerId: Int = -1
    private var nativeSynthesizedStylusDownTime: Long = 0L
    private var lastSynthesizedStylusX: Float = 0f
    private var lastSynthesizedStylusY: Float = 0f
    private var cachedFlutterView: View? = null

    private var mediaRecorder: MediaRecorder? = null
    private var recordingStartMs: Long = 0L
    private var pendingRecordPath: String? = null
    private var pendingRecordResult: MethodChannel.Result? = null

    private var pendingImagesLimit: Int = 12
    private var pendingImagesResult: MethodChannel.Result? = null
    private var pendingGalleryResult: MethodChannel.Result? = null
    private var pendingDocumentResult: MethodChannel.Result? = null

    private var mediaPlayer: MediaPlayer? = null
    private var currentPlaybackSpeed: Float = 1.0f

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableHighestRefreshRate()
        enableUnbufferedStylusInput()
        hideSystemStatusBar()
        window.decorView.post {
            hideSystemStatusBar()
            enableUnbufferedStylusInput()
        }
    }

    override fun onResume() {
        super.onResume()
        enableHighestRefreshRate()
        enableUnbufferedStylusInput()
        hideSystemStatusBar()
    }

    override fun onPause() {
        resetNativePalmShieldTransientState()
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus) {
            resetNativePalmShieldTransientState()
        } else {
            hideSystemStatusBar()
            enableUnbufferedStylusInput()
        }
        super.onWindowFocusChanged(hasFocus)
    }

    private fun hideSystemStatusBar() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.let { controller ->
                controller.hide(WindowInsets.Type.statusBars())
                controller.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility =
                (View.SYSTEM_UI_FLAG_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                    or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN)
        }
    }

    private fun resetNativePalmShieldTransientState() {
        isNativeStylusDown = false
        isNativeStylusHovering = false
        lastNativeStylusHoverMs = 0L
        suppressCurrentTouchStream = false
        nativeSynthesizedStylusActive = false
        nativeSynthesizedStylusPointerId = -1
        nativeSynthesizedStylusDownTime = 0L
    }

    override fun onDestroy() {
        pendingRecordResult = null
        pendingImagesResult = null
        pendingGalleryResult = null
        pendingDocumentResult = null
        hardwareChannel?.setMethodCallHandler(null)
        hardwareChannel = null
        cachedFlutterView = null
        releaseRecorder()
        releasePlayer()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        hardwareChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            HARDWARE_CHANNEL
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "setKeepScreenOn" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    "getRefreshRate" -> {
                        result.success(getCurrentRefreshRate().toDouble())
                    }
                    "startAudioRecording" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.success(false)
                        } else {
                            handleStartAudioRecording(path, result)
                        }
                    }
                    "stopAudioRecording" -> {
                        result.success(handleStopAudioRecording())
                    }
                    "playAudio" -> {
                        val path = call.argument<String>("path")
                        result.success(!path.isNullOrBlank() && handlePlayAudio(path))
                    }
                    "pauseAudio" -> {
                        try {
                            mediaPlayer?.let { if (it.isPlaying) it.pause() }
                        } catch (_: Exception) {}
                        result.success(null)
                    }
                    "stopAudio" -> {
                        releasePlayer()
                        result.success(null)
                    }
                    "seekAudio" -> {
                        val ms = call.argument<Int>("ms") ?: 0
                        try {
                            mediaPlayer?.seekTo(ms.coerceAtLeast(0))
                        } catch (_: Exception) {}
                        result.success(null)
                    }
                    "setAudioSpeed" -> {
                        val speed = (call.argument<Double>("speed") ?: 1.0).toFloat().coerceIn(0.5f, 2.5f)
                        currentPlaybackSpeed = speed
                        applyPlaybackSpeed(speed)
                        result.success(null)
                    }
                    "getAudioPositionMs" -> {
                        val pos = try {
                            mediaPlayer?.currentPosition ?: 0
                        } catch (_: Exception) {
                            0
                        }
                        result.success(pos)
                    }
                    "getDeviceRecentImages" -> {
                        val limit = (call.argument<Int>("limit") ?: 12).coerceIn(1, 30)
                        handleGetDeviceRecentImages(limit, result)
                    }
                    "copyUriToFile" -> {
                        val uriStr = call.argument<String>("uri")
                        val destPath = call.argument<String>("destPath")
                        if (uriStr.isNullOrBlank() || destPath.isNullOrBlank()) {
                            result.success(null)
                        } else {
                            Thread {
                                val copied = copyContentUriToFile(uriStr, destPath)
                                runOnUiThread { result.success(copied) }
                            }.start()
                        }
                    }
                    "pickImageFromSystemGallery" -> {
                        handlePickImageFromSystemGallery(result)
                    }
                    "pickDocumentFile" -> {
                        val extensions = (call.argument<List<*>>("allowedExtensions"))
                            ?.mapNotNull { it?.toString()?.lowercase() }
                            ?: emptyList()
                        val initialDirectory = call.argument<String>("initialDirectory")
                        handlePickDocumentFile(extensions, initialDirectory, result)
                    }
                    "renderPdfToPngs" -> {
                        val pdfPath = call.argument<String>("pdfPath") ?: ""
                        val outputDir = call.argument<String>("outputDir") ?: ""
                        val batchId = call.argument<String>("batchId") ?: "pdf"
                        val maxLongEdge = call.argument<Int>("maxLongEdge") ?: 2200
                        handleRenderPdfToPngs(
                            pdfPath = pdfPath,
                            outputDir = outputDir,
                            batchId = batchId,
                            maxLongEdge = maxLongEdge,
                            result = result
                        )
                    }
                    "setEditorPalmShield" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        val stylusPanMode = call.argument<Boolean>("stylusPanMode") ?: false
                        editorPalmShieldEnabled = enabled
                        editorStylusPanMode = stylusPanMode
                        if (!enabled) {
                            suppressCurrentTouchStream = false
                            isNativeStylusDown = false
                            isNativeStylusHovering = false
                            lastNativeStylusHoverMs = 0L
                        }
                        result.success(null)
                    }
                    "scanMediaFile" -> {
                        val path = call.argument<String>("path")
                        val mimeType = call.argument<String>("mimeType") ?: "image/png"
                        if (!path.isNullOrBlank()) {
                            runCatching {
                                MediaScannerConnection.scanFile(
                                    applicationContext,
                                    arrayOf(path),
                                    arrayOf(mimeType),
                                    null
                                )
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun handlePickImageFromSystemGallery(result: MethodChannel.Result) {
        try {
            pendingGalleryResult?.success(null)
            pendingGalleryResult = result
            val intent = Intent(
                Intent.ACTION_PICK,
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            ).apply {
                type = "image/*"
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_PICK_GALLERY)
        } catch (_: Exception) {
            pendingGalleryResult = null
            result.success(null)
        }
    }

    private fun mimeTypeForExtension(ext: String): String {
        return when (ext.lowercase().trimStart('.')) {
            "pdf" -> "application/pdf"
            "doc" -> "application/msword"
            "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            "ppt" -> "application/vnd.ms-powerpoint"
            "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
            else -> "*/*"
        }
    }

    private fun buildInitialDocumentsUri(initialDirectory: String?): Uri {
        val raw = initialDirectory?.trim() ?: ""
        var relPath = "Download"
        if (raw.isNotEmpty()) {
            var normalized = raw.replace('\\', '/')
            if (normalized.contains("%3A", ignoreCase = true)) {
                normalized = Uri.decode(normalized)
            }
            val primaryIdx = normalized.lastIndexOf("primary:", ignoreCase = true)
            if (primaryIdx >= 0) {
                normalized = normalized.substring(primaryIdx + "primary:".length)
            } else {
                normalized = normalized
                    .removePrefix("/storage/emulated/0/")
                    .removePrefix("/storage/emulated/0")
                    .removePrefix("/sdcard/")
                    .removePrefix("/sdcard")
            }
            normalized = normalized.trim('/')
            if (normalized.isNotEmpty()) {
                relPath = normalized
            }
        }
        val docId = "primary:$relPath"
        return Uri.parse(
            "content://com.android.externalstorage.documents/document/${Uri.encode(docId)}"
        )
    }

    private fun buildFilePickerIntent(
        action: String,
        packageName: String?,
        mimeTypes: List<String>,
        initialUri: Uri
    ): Intent {
        return Intent(action).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            if (mimeTypes.size == 1) {
                type = mimeTypes[0]
            } else {
                type = "*/*"
                if (mimeTypes.size > 1 && !mimeTypes.contains("*/*")) {
                    putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes.toTypedArray())
                }
            }
            if (packageName != null) {
                setPackage(packageName)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                putExtra(DocumentsContract.EXTRA_INITIAL_URI, initialUri)
            }
            putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            putExtra("android.content.extra.SHOW_ADVANCED", true)
        }
    }

    private fun handlePickDocumentFile(
        extensions: List<String>,
        initialDirectory: String?,
        result: MethodChannel.Result
    ) {
        try {
            pendingDocumentResult?.success(null)
            pendingDocumentResult = result
            val initialUri = buildInitialDocumentsUri(initialDirectory)
            val mimeTypes = extensions
                .map { mimeTypeForExtension(it) }
                .filter { it.isNotEmpty() }
                .distinct()

            // Luôn ưu tiên trình quản lý Tệp tin Huawei (com.huawei.filemanager / hidisk) trước Google DocumentsUI.
            val huaweiOpenDocIntent = buildFilePickerIntent(
                Intent.ACTION_OPEN_DOCUMENT,
                "com.huawei.filemanager",
                mimeTypes,
                initialUri
            )
            val huaweiGetContentIntent = buildFilePickerIntent(
                Intent.ACTION_GET_CONTENT,
                "com.huawei.filemanager",
                mimeTypes,
                initialUri
            )
            val hidiskGetContentIntent = buildFilePickerIntent(
                Intent.ACTION_GET_CONTENT,
                "com.huawei.hidisk",
                mimeTypes,
                initialUri
            )
            val honorOpenDocIntent = buildFilePickerIntent(
                Intent.ACTION_OPEN_DOCUMENT,
                "com.hihonor.filemanager",
                mimeTypes,
                initialUri
            )
            val honorGetContentIntent = buildFilePickerIntent(
                Intent.ACTION_GET_CONTENT,
                "com.hihonor.filemanager",
                mimeTypes,
                initialUri
            )
            val fallbackOpenDocIntent = buildFilePickerIntent(
                Intent.ACTION_OPEN_DOCUMENT,
                null,
                mimeTypes,
                initialUri
            )
            val fallbackGetContentIntent = buildFilePickerIntent(
                Intent.ACTION_GET_CONTENT,
                null,
                mimeTypes,
                initialUri
            )

            val chosenIntent = when {
                huaweiOpenDocIntent.resolveActivity(packageManager) != null -> huaweiOpenDocIntent
                huaweiGetContentIntent.resolveActivity(packageManager) != null -> huaweiGetContentIntent
                hidiskGetContentIntent.resolveActivity(packageManager) != null -> hidiskGetContentIntent
                honorOpenDocIntent.resolveActivity(packageManager) != null -> honorOpenDocIntent
                honorGetContentIntent.resolveActivity(packageManager) != null -> honorGetContentIntent
                fallbackOpenDocIntent.resolveActivity(packageManager) != null -> fallbackOpenDocIntent
                else -> fallbackGetContentIntent
            }
            @Suppress("DEPRECATION")
            startActivityForResult(chosenIntent, REQ_PICK_DOCUMENT)
        } catch (_: Exception) {
            pendingDocumentResult = null
            result.error("PICK_DOC_FAILED", "Cannot open file picker", null)
        }
    }

    private fun queryDocumentMeta(uri: Uri): Pair<String, Long> {
        var name = uri.lastPathSegment?.substringAfterLast('/')?.trim()
        var size = 0L
        try {
            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0) {
                        val n = cursor.getString(nameIdx)
                        if (!n.isNullOrBlank()) name = n.trim()
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        size = cursor.getLong(sizeIdx)
                    }
                }
            }
        } catch (_: Exception) {}
        if (size <= 0L && uri.scheme == "file" && !uri.path.isNullOrBlank()) {
            try {
                size = File(uri.path!!).length()
            } catch (_: Exception) {}
        }
        val finalName = if (name.isNullOrBlank()) "document" else name!!
        return Pair(finalName, size.coerceAtLeast(0L))
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQ_PICK_GALLERY) {
            val cb = pendingGalleryResult
            pendingGalleryResult = null
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri != null && cb != null) {
                val destPath = File(
                    cacheDir,
                    "picked_gallery_${System.currentTimeMillis()}.jpg"
                ).absolutePath
                Thread {
                    val copied = copyContentUriToFile(uri.toString(), destPath)
                    runOnUiThread { cb.success(copied) }
                }.start()
            } else {
                cb?.success(null)
            }
            return
        }
        if (requestCode == REQ_PICK_DOCUMENT) {
            val cb = pendingDocumentResult
            pendingDocumentResult = null
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri != null && cb != null) {
                Thread {
                    val (displayName, reportedSize) = queryDocumentMeta(uri)
                    val safeName = displayName.replace(Regex("[^a-zA-Z0-9._-]"), "_")
                    val destPath = File(
                        cacheDir,
                        "picked_doc_${System.currentTimeMillis()}_$safeName"
                    ).absolutePath
                    val copied = copyContentUriToFile(uri.toString(), destPath)
                    if (copied != null) {
                        val finalSize = if (reportedSize > 0L) reportedSize else File(copied).length()
                        runOnUiThread {
                            cb.success(
                                mapOf(
                                    "path" to copied,
                                    "name" to displayName,
                                    "size" to finalSize
                                )
                            )
                        }
                    } else {
                        runOnUiThread { cb.success(null) }
                    }
                }.start()
            } else {
                cb?.success(null)
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun requiredImagesPermission(): String {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
    }

    private fun handleGetDeviceRecentImages(limit: Int, result: MethodChannel.Result) {
        val perm = requiredImagesPermission()
        val granted = ContextCompat.checkSelfPermission(this, perm) ==
            PackageManager.PERMISSION_GRANTED
        if (!granted) {
            pendingImagesLimit = limit
            pendingImagesResult = result
            ActivityCompat.requestPermissions(this, arrayOf(perm), REQ_READ_IMAGES)
            return
        }
        Thread {
            val items = queryRecentImages(limit)
            runOnUiThread { result.success(items) }
        }.start()
    }

    private fun queryRecentImages(limit: Int): List<Map<String, String>> {
        val output = mutableListOf<Map<String, String>>()
        val thumbDir = File(cacheDir, "recent_thumbs").apply { mkdirs() }
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DATE_ADDED
        )
        val sortOrder = "${MediaStore.Images.Media.DATE_ADDED} DESC"

        try {
            contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                null,
                null,
                sortOrder
            )?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                while (cursor.moveToNext() && output.size < limit) {
                    val id = cursor.getLong(idCol)
                    val contentUri = ContentUris.withAppendedId(
                        MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                        id
                    )
                    val thumbFile = File(thumbDir, "thumb_v2_$id.jpg")
                    if (!thumbFile.exists() || thumbFile.length() == 0L) {
                        generateThumbnail(contentUri, thumbFile, 380)
                    }
                    if (thumbFile.exists() && thumbFile.length() > 0L) {
                        output.add(
                            mapOf(
                                "uri" to contentUri.toString(),
                                "thumbPath" to thumbFile.absolutePath,
                                "filePath" to ""
                            )
                        )
                    }
                }
            }
        } catch (_: Exception) {
            // Trả về danh sách hiện có nếu thiết bị giới hạn quyền truy cập.
        }
        return output
    }

    private fun generateThumbnail(uri: Uri, outFile: File, targetSize: Int) {
        try {
            val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            contentResolver.openInputStream(uri)?.use { stream ->
                BitmapFactory.decodeStream(stream, null, boundsOpts)
            }
            val srcW = boundsOpts.outWidth
            val srcH = boundsOpts.outHeight
            if (srcW <= 0 || srcH <= 0) return

            var sampleSize = 1
            while ((srcW / sampleSize) > targetSize * 2 && (srcH / sampleSize) > targetSize * 2) {
                sampleSize *= 2
            }

            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
            val bitmap = contentResolver.openInputStream(uri)?.use { stream ->
                BitmapFactory.decodeStream(stream, null, decodeOpts)
            } ?: return

            try {
                FileOutputStream(outFile).use { fos ->
                    bitmap.compress(Bitmap.CompressFormat.JPEG, 82, fos)
                }
            } finally {
                bitmap.recycle()
            }
        } catch (_: Exception) {}
    }

    private fun copyContentUriToFile(uriStr: String, destPath: String): String? {
        return try {
            val uri = Uri.parse(uriStr)
            val destFile = File(destPath)
            destFile.parentFile?.mkdirs()
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(destFile).use { output ->
                    input.copyTo(output)
                }
            } ?: return null
            destFile.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    private fun handleStartAudioRecording(path: String, result: MethodChannel.Result) {
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED

        if (!granted) {
            pendingRecordPath = path
            pendingRecordResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQ_RECORD_AUDIO
            )
            return
        }
        result.success(startMediaRecorderInternal(path))
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_RECORD_AUDIO) {
            val path = pendingRecordPath
            val cb = pendingRecordResult
            pendingRecordPath = null
            pendingRecordResult = null
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (granted && !path.isNullOrBlank()) {
                cb?.success(startMediaRecorderInternal(path))
            } else {
                cb?.success(false)
            }
        } else if (requestCode == REQ_READ_IMAGES) {
            val limit = pendingImagesLimit
            val cb = pendingImagesResult
            pendingImagesResult = null
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (granted && cb != null) {
                Thread {
                    val items = queryRecentImages(limit)
                    runOnUiThread { cb.success(items) }
                }.start()
            } else {
                cb?.success(emptyList<Map<String, String>>())
            }
        }
    }

    private fun startMediaRecorderInternal(path: String): Boolean {
        return try {
            releaseRecorder()
            val outFile = File(path)
            outFile.parentFile?.mkdirs()
            val recorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(this)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioEncodingBitRate(96000)
            recorder.setAudioSamplingRate(44100)
            recorder.setOutputFile(outFile.absolutePath)
            recorder.prepare()
            recorder.start()
            mediaRecorder = recorder
            recordingStartMs = System.currentTimeMillis()
            true
        } catch (_: Exception) {
            releaseRecorder()
            false
        }
    }

    private fun handleStopAudioRecording(): Int {
        val recorder = mediaRecorder ?: return 0
        val duration = (System.currentTimeMillis() - recordingStartMs).toInt().coerceAtLeast(0)
        try {
            recorder.stop()
        } catch (_: Exception) {}
        releaseRecorder()
        return duration
    }

    private fun releaseRecorder() {
        try {
            mediaRecorder?.reset()
            mediaRecorder?.release()
        } catch (_: Exception) {}
        mediaRecorder = null
    }

    private fun handlePlayAudio(path: String): Boolean {
        return try {
            val file = File(path)
            if (!file.exists()) return false
            releasePlayer()
            val player = MediaPlayer()
            player.setDataSource(file.absolutePath)
            player.prepare()
            mediaPlayer = player
            applyPlaybackSpeed(currentPlaybackSpeed)
            player.start()
            true
        } catch (_: Exception) {
            releasePlayer()
            false
        }
    }

    private fun applyPlaybackSpeed(speed: Float) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                mediaPlayer?.let { player ->
                    val params: PlaybackParams = player.playbackParams
                    params.speed = speed
                    player.playbackParams = params
                }
            } catch (_: Exception) {}
        }
    }

    private fun releasePlayer() {
        try {
            mediaPlayer?.stop()
        } catch (_: Exception) {}
        try {
            mediaPlayer?.release()
        } catch (_: Exception) {}
        mediaPlayer = null
    }

    /**
     * Quét display.supportedModes để gợi ý tần số quét đỉnh mượt nhất (ví dụ 144Hz trên MatePad 11.5"S)
     * thông qua preferredRefreshRate mà KHÔNG khóa cứng preferredDisplayModeId, giúp HarmonyOS ở chế độ
     * Tần số quét thích ứng chuyển tầng mượt mà không khựng.
     */
    private fun enableHighestRefreshRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val currentDisplay = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay
        } ?: return

        val modes = currentDisplay.supportedModes
        if (modes.isEmpty()) return

        val currentMode = currentDisplay.mode
        val bestMode = modes
            .filter {
                it.physicalWidth == currentMode.physicalWidth &&
                    it.physicalHeight == currentMode.physicalHeight
            }
            .maxByOrNull { it.refreshRate }
            ?: modes.maxByOrNull { it.refreshRate }
            ?: return

        val targetHz = bestMode.refreshRate
        val params = window.attributes
        var changed = false
        if (params.preferredDisplayModeId != 0) {
            params.preferredDisplayModeId = 0
            changed = true
        }
        @Suppress("DEPRECATION")
        if (kotlin.math.abs(params.preferredRefreshRate - targetHz) > 0.5f) {
            @Suppress("DEPRECATION")
            params.preferredRefreshRate = targetHz
            changed = true
        }
        if (changed) {
            window.attributes = params
        }
    }

    /**
     * Yêu cầu hệ thống giao trực tiếp sự kiện bút cảm ứng không qua bộ đệm VSYNC
     * để tối ưu độ trễ siêu thấp cho Huawei M-Pencil 3 (NearLink).
     */
    private fun enableUnbufferedStylusInput() {
        val decor = window?.decorView ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            decor.requestUnbufferedDispatch(InputDevice.SOURCE_STYLUS)
            findFlutterView(decor)?.requestUnbufferedDispatch(InputDevice.SOURCE_STYLUS)
        }
    }

    private fun findFlutterView(root: View): View? {
        val existing = cachedFlutterView
        if (existing != null && existing.isAttachedToWindow) {
            return existing
        }
        val found = findFlutterViewRecursive(root)
        if (found != null) {
            cachedFlutterView = found
        }
        return found
    }

    private fun findFlutterViewRecursive(view: View): View? {
        if (view is io.flutter.embedding.android.FlutterView) {
            return view
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                val child = findFlutterViewRecursive(view.getChildAt(i))
                if (child != null) return child
            }
        }
        return null
    }

    private fun requestUnbufferedForEvent(ev: MotionEvent) {
        val decor = window?.decorView ?: return
        decor.requestUnbufferedDispatch(ev)
        findFlutterView(decor)?.requestUnbufferedDispatch(ev)
    }

    private fun getCurrentRefreshRate(): Float {
        val currentDisplay = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay
        }
        return currentDisplay?.refreshRate ?: 60f
    }

    private fun notifyStylusDoubleTap(eventTimeMs: Long = -1L) {
        if (eventTimeMs >= 0L && eventTimeMs == lastStylusTriggerEventTime) return
        val now = SystemClock.uptimeMillis()
        if (now - lastStylusDoubleTapMs < STYLUS_BUTTON_DEBOUNCE_MS) return
        lastStylusDoubleTapMs = now
        if (eventTimeMs >= 0L) {
            lastStylusTriggerEventTime = eventTimeMs
        }
        runOnUiThread {
            hardwareChannel?.invokeMethod("stylus_double_tap", null)
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val isStylusButton =
            event.keyCode == KeyEvent.KEYCODE_STYLUS_BUTTON_PRIMARY ||
                event.keyCode == KeyEvent.KEYCODE_STYLUS_BUTTON_SECONDARY
        if (isStylusButton) {
            keyEventHandlesStylusButton = true
            if (event.action == KeyEvent.ACTION_UP && event.repeatCount == 0) {
                notifyStylusDoubleTap(event.eventTime)
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(ev: MotionEvent): Boolean {
        checkStylusMotionButton(ev)
        if (isStylusMotionEvent(ev)) {
            val now = SystemClock.uptimeMillis()
            val action = ev.actionMasked
            when (action) {
                MotionEvent.ACTION_HOVER_ENTER,
                MotionEvent.ACTION_HOVER_MOVE -> {
                    // Hovering stylus physically cannot be resting on screen; heal any missed ACTION_UP.
                    isNativeStylusDown = false
                    isNativeStylusHovering = true
                    lastNativeStylusHoverMs = now
                    lastNativeStylusActiveMs = now
                }
                MotionEvent.ACTION_HOVER_EXIT -> {
                    // Exiting hover must not arm a fresh touch blackout cooldown.
                    isNativeStylusHovering = false
                    lastNativeStylusHoverMs = 0L
                }
            }
        }
        return super.dispatchGenericMotionEvent(ev)
    }

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        if (isDispatchingUnrolledStylus) {
            return super.dispatchTouchEvent(ev)
        }
        checkStylusMotionButton(ev)
        val now = SystemClock.uptimeMillis()
        val action = ev.actionMasked

        // If an earlier resting-palm ACTION_DOWN was swallowed cleanly, do NOT let DecorView
        // ignore a subsequent M-Pencil 3 stylus stream (mFirstTouchTarget == null): synthesize a
        // standalone single-pointer stylus stream and unroll all 240Hz historical samples.
        if (suppressCurrentTouchStream) {
            val stylusIdx = findStylusPointerIndex(ev, nativeSynthesizedStylusPointerId)
            if (stylusIdx >= 0) {
                lastNativeStylusActiveMs = now
                isNativeStylusHovering = false
                lastNativeStylusHoverMs = 0L
                val isStylusEnding = action == MotionEvent.ACTION_CANCEL ||
                    action == MotionEvent.ACTION_UP ||
                    (action == MotionEvent.ACTION_POINTER_UP && ev.actionIndex == stylusIdx)
                if (!nativeSynthesizedStylusActive) {
                    if (!isStylusEnding) {
                        nativeSynthesizedStylusActive = true
                        nativeSynthesizedStylusPointerId = ev.getPointerId(stylusIdx)
                        nativeSynthesizedStylusDownTime = ev.eventTime
                        isNativeStylusDown = true
                        requestUnbufferedForEvent(ev)
                        dispatchSingleStylusSample(
                            ev,
                            MotionEvent.ACTION_DOWN,
                            stylusIdx,
                            nativeSynthesizedStylusDownTime,
                        )
                    }
                    if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                        suppressCurrentTouchStream = false
                    }
                    return true
                }
                if (action == MotionEvent.ACTION_CANCEL) {
                    dispatchSingleStylusSample(
                        ev,
                        MotionEvent.ACTION_CANCEL,
                        stylusIdx,
                        nativeSynthesizedStylusDownTime,
                    )
                    nativeSynthesizedStylusActive = false
                    nativeSynthesizedStylusPointerId = -1
                    isNativeStylusDown = false
                    suppressCurrentTouchStream = false
                    return true
                }
                if (isStylusEnding) {
                    for (h in 0 until ev.historySize) {
                        dispatchSingleStylusSample(
                            ev,
                            MotionEvent.ACTION_MOVE,
                            stylusIdx,
                            nativeSynthesizedStylusDownTime,
                            historyPos = h,
                        )
                    }
                    dispatchSingleStylusSample(
                        ev,
                        MotionEvent.ACTION_UP,
                        stylusIdx,
                        nativeSynthesizedStylusDownTime,
                    )
                    nativeSynthesizedStylusActive = false
                    nativeSynthesizedStylusPointerId = -1
                    isNativeStylusDown = false
                    if (action == MotionEvent.ACTION_UP) {
                        suppressCurrentTouchStream = false
                    }
                    return true
                }
                for (h in 0 until ev.historySize) {
                    dispatchSingleStylusSample(
                        ev,
                        MotionEvent.ACTION_MOVE,
                        stylusIdx,
                        nativeSynthesizedStylusDownTime,
                        historyPos = h,
                    )
                }
                dispatchSingleStylusSample(
                    ev,
                    MotionEvent.ACTION_MOVE,
                    stylusIdx,
                    nativeSynthesizedStylusDownTime,
                )
                return true
            }

            if (nativeSynthesizedStylusActive) {
                val upEv = MotionEvent.obtain(
                    nativeSynthesizedStylusDownTime,
                    ev.eventTime,
                    MotionEvent.ACTION_UP,
                    lastSynthesizedStylusX,
                    lastSynthesizedStylusY,
                    0,
                )
                dispatchSynthesizedMotionEvent(upEv)
                nativeSynthesizedStylusActive = false
                nativeSynthesizedStylusPointerId = -1
                isNativeStylusDown = false
            }
            if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                suppressCurrentTouchStream = false
            }
            return true
        }

        if (isStylusMotionEvent(ev)) {
            isNativeStylusDown = when (action) {
                MotionEvent.ACTION_DOWN,
                MotionEvent.ACTION_POINTER_DOWN,
                MotionEvent.ACTION_MOVE -> hasActiveStylusPointer(ev)
                MotionEvent.ACTION_POINTER_UP -> hasActiveStylusPointer(ev, excludeIndex = ev.actionIndex)
                MotionEvent.ACTION_UP,
                MotionEvent.ACTION_CANCEL -> false
                else -> isNativeStylusDown
            }
            if (!isNativeStylusDown) {
                isNativeStylusHovering = false
                lastNativeStylusHoverMs = 0L
            }
            lastNativeStylusActiveMs = now
            if (action == MotionEvent.ACTION_DOWN || action == MotionEvent.ACTION_POINTER_DOWN) {
                requestUnbufferedForEvent(ev)
            }
            if (action == MotionEvent.ACTION_MOVE && ev.historySize > 0) {
                dispatchUnrolledStylusMove(ev)
                return true
            }
            return super.dispatchTouchEvent(ev)
        }

        if (!editorPalmShieldEnabled || editorStylusPanMode || isMouseMotionEvent(ev)) {
            if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                suppressCurrentTouchStream = false
            }
            return super.dispatchTouchEvent(ev)
        }

        if (action == MotionEvent.ACTION_DOWN) {
            suppressCurrentTouchStream = false
            if (isNativeStylusDown &&
                lastNativeStylusActiveMs > 0L &&
                (now - lastNativeStylusActiveMs) > STYLUS_DOWN_STALE_MS
            ) {
                isNativeStylusDown = false
            }
            val hoverFresh = isNativeStylusHovering &&
                lastNativeStylusHoverMs > 0L &&
                (now - lastNativeStylusHoverMs) < STYLUS_HOVER_TIMEOUT_MS
            if (isNativeStylusHovering && !hoverFresh) {
                isNativeStylusHovering = false
            }
            val inCooldown = lastNativeStylusActiveMs > 0L &&
                (now - lastNativeStylusActiveMs) < STYLUS_PALM_COOLDOWN_MS
            val stylusEngaged = isNativeStylusDown || hoverFresh || inCooldown
            val hasPalm = hasNativePalmPointer(ev)
            if (ev.pointerCount >= 2 && !isNativeStylusDown && !hasPalm) {
                return super.dispatchTouchEvent(ev)
            }
            if (isInsideCanvasShieldRect(ev.x, ev.y) && (stylusEngaged || hasPalm)) {
                suppressCurrentTouchStream = true
                return true
            }
            return super.dispatchTouchEvent(ev)
        }

        return super.dispatchTouchEvent(ev)
    }

    private fun findStylusPointerIndex(ev: MotionEvent, preferredPointerId: Int = -1): Int {
        if (preferredPointerId >= 0) {
            val idx = ev.findPointerIndex(preferredPointerId)
            if (idx >= 0) {
                val t = ev.getToolType(idx)
                if (t == MotionEvent.TOOL_TYPE_STYLUS || t == MotionEvent.TOOL_TYPE_ERASER) {
                    return idx
                }
            }
        }
        for (i in 0 until ev.pointerCount) {
            val t = ev.getToolType(i)
            if (t == MotionEvent.TOOL_TYPE_STYLUS || t == MotionEvent.TOOL_TYPE_ERASER) {
                return i
            }
        }
        return -1
    }

    private fun dispatchSynthesizedMotionEvent(synthetic: MotionEvent?) {
        if (synthetic == null) return
        isDispatchingUnrolledStylus = true
        try {
            super.dispatchTouchEvent(synthetic)
        } finally {
            isDispatchingUnrolledStylus = false
            synthetic.recycle()
        }
    }

    private fun dispatchSingleStylusSample(
        ev: MotionEvent,
        targetAction: Int,
        stylusIndex: Int,
        downTime: Long,
        historyPos: Int = -1,
    ) {
        val prop = MotionEvent.PointerProperties()
        ev.getPointerProperties(stylusIndex, prop)
        val coords = MotionEvent.PointerCoords()
        if (historyPos >= 0) {
            ev.getHistoricalPointerCoords(stylusIndex, historyPos, coords)
        } else {
            ev.getPointerCoords(stylusIndex, coords)
        }
        lastSynthesizedStylusX = coords.x
        lastSynthesizedStylusY = coords.y
        val eventTime = if (historyPos >= 0) ev.getHistoricalEventTime(historyPos) else ev.eventTime
        val synthetic = MotionEvent.obtain(
            downTime,
            eventTime,
            targetAction,
            1,
            arrayOf(prop),
            arrayOf(coords),
            ev.metaState,
            ev.buttonState,
            ev.xPrecision,
            ev.yPrecision,
            ev.deviceId,
            ev.edgeFlags,
            ev.source,
            ev.flags,
        )
        dispatchSynthesizedMotionEvent(synthetic)
    }

    private fun dispatchUnrolledStylusMove(ev: MotionEvent) {
        val count = ev.pointerCount
        val props = Array(count) { i ->
            MotionEvent.PointerProperties().also { ev.getPointerProperties(i, it) }
        }
        val coords = Array(count) { MotionEvent.PointerCoords() }
        for (h in 0 until ev.historySize) {
            for (i in 0 until count) {
                ev.getHistoricalPointerCoords(i, h, coords[i])
            }
            val histEv = MotionEvent.obtain(
                ev.downTime,
                ev.getHistoricalEventTime(h),
                MotionEvent.ACTION_MOVE,
                count,
                props,
                coords,
                ev.metaState,
                ev.buttonState,
                ev.xPrecision,
                ev.yPrecision,
                ev.deviceId,
                ev.edgeFlags,
                ev.source,
                ev.flags,
            )
            dispatchSynthesizedMotionEvent(histEv)
        }
        for (i in 0 until count) {
            ev.getPointerCoords(i, coords[i])
        }
        val curEv = MotionEvent.obtain(
            ev.downTime,
            ev.eventTime,
            MotionEvent.ACTION_MOVE,
            count,
            props,
            coords,
            ev.metaState,
            ev.buttonState,
            ev.xPrecision,
            ev.yPrecision,
            ev.deviceId,
            ev.edgeFlags,
            ev.source,
            ev.flags,
        )
        dispatchSynthesizedMotionEvent(curEv)
    }

    private fun isStylusMotionEvent(ev: MotionEvent): Boolean {
        return hasActiveStylusPointer(ev)
    }

    private fun hasActiveStylusPointer(ev: MotionEvent, excludeIndex: Int = -1): Boolean {
        for (i in 0 until ev.pointerCount) {
            if (i == excludeIndex) continue
            val toolType = ev.getToolType(i)
            if (toolType == MotionEvent.TOOL_TYPE_STYLUS ||
                toolType == MotionEvent.TOOL_TYPE_ERASER
            ) {
                return true
            }
        }
        return false
    }

    private fun isMouseMotionEvent(ev: MotionEvent): Boolean {
        if (ev.isFromSource(InputDevice.SOURCE_MOUSE)) return true
        for (i in 0 until ev.pointerCount) {
            if (ev.getToolType(i) == MotionEvent.TOOL_TYPE_MOUSE) {
                return true
            }
        }
        return false
    }

    private fun isInsideCanvasShieldRect(x: Float, y: Float): Boolean {
        val density = resources.displayMetrics.density
        val widthPx = window?.decorView?.width?.takeIf { it > 0 }?.toFloat()
            ?: resources.displayMetrics.widthPixels.toFloat()
        val heightPx = window?.decorView?.height?.takeIf { it > 0 }?.toFloat()
            ?: resources.displayMetrics.heightPixels.toFloat()
        val topMargin = 100f * density
        val leftMargin = 54f * density
        val rightMargin = 82f * density
        return x >= leftMargin &&
            x <= (widthPx - rightMargin) &&
            y >= topMargin &&
            y <= heightPx
    }

    private fun hasNativePalmPointer(ev: MotionEvent): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            (ev.flags and MotionEvent.FLAG_CANCELED) != 0
        ) {
            return true
        }
        for (i in 0 until ev.pointerCount) {
            if (ev.getToolType(i) == TOOL_TYPE_PALM_VALUE) {
                return true
            }
        }
        return false
    }

    private fun checkStylusMotionButton(ev: MotionEvent) {
        val isStylus = ev.isFromSource(InputDevice.SOURCE_STYLUS) ||
            (ev.pointerCount > 0 && ev.getToolType(0) == MotionEvent.TOOL_TYPE_STYLUS)
        if (!isStylus) return

        val stylusMask = MotionEvent.BUTTON_STYLUS_PRIMARY or MotionEvent.BUTTON_STYLUS_SECONDARY
        val pressed = (ev.buttonState and stylusMask) != 0
        if (pressed && !stylusPrimaryButtonDown) {
            stylusPrimaryButtonDown = true
            if (!keyEventHandlesStylusButton) {
                notifyStylusDoubleTap(ev.eventTime)
            }
        } else if (!pressed && stylusPrimaryButtonDown) {
            stylusPrimaryButtonDown = false
        }
    }

    private fun handleRenderPdfToPngs(
        pdfPath: String,
        outputDir: String,
        batchId: String,
        maxLongEdge: Int,
        result: MethodChannel.Result
    ) {
        if (pdfPath.isBlank() || outputDir.isBlank()) {
            result.error("INVALID_ARGS", "Thiếu đường dẫn tệp PDF hoặc thư mục xuất.", null)
            return
        }
        val srcFile = File(pdfPath)
        if (!srcFile.exists() || !srcFile.isFile || srcFile.length() <= 0L) {
            result.error("PDF_NOT_FOUND", "Không tìm thấy tệp PDF hợp lệ: $pdfPath", null)
            return
        }

        val targetDir = File(outputDir)
        if (!targetDir.exists() && !targetDir.mkdirs()) {
            result.error("IO_ERROR", "Không thể tạo thư mục lưu trang PDF.", null)
            return
        }

        val targetLongEdge = maxLongEdge.coerceIn(800, 2600)
        val safeBatch = batchId.replace(Regex("[^A-Za-z0-9_-]"), "_").ifEmpty { "pdf" }

        Thread {
            var pfd: ParcelFileDescriptor? = null
            var renderer: PdfRenderer? = null
            var reusableBitmap: Bitmap? = null
            val renderedPages = ArrayList<HashMap<String, Any>>()
            try {
                pfd = ParcelFileDescriptor.open(srcFile, ParcelFileDescriptor.MODE_READ_ONLY)
                renderer = PdfRenderer(pfd)
                val pageCount = renderer.pageCount

                runOnUiThread {
                    hardwareChannel?.invokeMethod(
                        "pdf_import_progress",
                        hashMapOf(
                            "currentPage" to 0,
                            "totalPages" to pageCount,
                            "stage" to if (pageCount > 0) {
                                "Chuẩn bị nhập $pageCount trang PDF..."
                            } else {
                                "Đang kiểm tra tệp PDF..."
                            }
                        )
                    )
                }

                var lastProgressEmitMs = 0L
                for (index in 0 until pageCount) {
                    val pageNumber = index + 1
                    val page = renderer.openPage(index)
                    try {
                        val pageW = page.width.coerceAtLeast(1)
                        val pageH = page.height.coerceAtLeast(1)
                        val longEdge = maxOf(pageW, pageH)
                        val scale = targetLongEdge.toFloat() / longEdge.toFloat()
                        val targetW = (pageW * scale).toInt().coerceIn(1, targetLongEdge)
                        val targetH = (pageH * scale).toInt().coerceIn(1, targetLongEdge)

                        val currentReusable = reusableBitmap
                        val bitmap = if (
                            currentReusable != null &&
                            !currentReusable.isRecycled &&
                            currentReusable.width == targetW &&
                            currentReusable.height == targetH
                        ) {
                            currentReusable
                        } else {
                            if (currentReusable != null && !currentReusable.isRecycled) {
                                currentReusable.recycle()
                            }
                            Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888).also {
                                reusableBitmap = it
                            }
                        }

                        val canvas = Canvas(bitmap)
                        canvas.drawColor(Color.WHITE)
                        page.render(
                            bitmap,
                            null,
                            null,
                            PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY
                        )

                        val outFile = File(targetDir, "${safeBatch}_page_$pageNumber.jpg")
                        BufferedOutputStream(FileOutputStream(outFile), 65536).use { bos ->
                            bitmap.compress(Bitmap.CompressFormat.JPEG, 92, bos)
                            bos.flush()
                        }

                        renderedPages.add(
                            hashMapOf(
                                "pageNumber" to pageNumber,
                                "path" to outFile.absolutePath,
                                "width" to targetW,
                                "height" to targetH,
                                "isLandscape" to (targetW > targetH)
                            )
                        )
                    } finally {
                        page.close()
                    }

                    val nowMs = SystemClock.uptimeMillis()
                    if (pageCount <= 20 ||
                        pageNumber == 1 ||
                        pageNumber == pageCount ||
                        nowMs - lastProgressEmitMs >= 80L
                    ) {
                        lastProgressEmitMs = nowMs
                        runOnUiThread {
                            hardwareChannel?.invokeMethod(
                                "pdf_import_progress",
                                hashMapOf(
                                    "currentPage" to pageNumber,
                                    "totalPages" to pageCount,
                                    "stage" to "Đang nhập trang PDF $pageNumber/$pageCount..."
                                )
                            )
                        }
                    }
                }

                runOnUiThread {
                    result.success(renderedPages)
                }
            } catch (e: SecurityException) {
                for (entry in renderedPages) {
                    val path = entry["path"] as? String ?: continue
                    runCatching { File(path).delete() }
                }
                runOnUiThread {
                    result.error(
                        "PDF_PROTECTED",
                        e.message ?: "Tệp PDF được bảo vệ bằng mật khẩu.",
                        null
                    )
                }
            } catch (t: Throwable) {
                for (entry in renderedPages) {
                    val path = entry["path"] as? String ?: continue
                    runCatching { File(path).delete() }
                }
                runOnUiThread {
                    result.error(
                        "PDF_RENDER_FAILED",
                        t.message ?: "Không thể kết xuất PDF trên thiết bị.",
                        null
                    )
                }
            } finally {
                val bmp = reusableBitmap
                if (bmp != null && !bmp.isRecycled) {
                    bmp.recycle()
                }
                reusableBitmap = null
                runCatching { renderer?.close() }
                runCatching { pfd?.close() }
            }
        }.start()
    }
}
