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
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.media.MediaScannerConnection
import android.media.PlaybackParams
import android.media.SoundPool
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.Collections
import java.util.Locale
import java.util.Random
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.tan
import kotlin.math.tanh

class MainActivity : FlutterActivity() {
    companion object {
        private const val HARDWARE_CHANNEL = "com.chemnote.app/hardware"
        private const val STYLUS_BUTTON_DEBOUNCE_MS = 450L
        private const val STYLUS_PALM_COOLDOWN_MS = 60L
        private const val STYLUS_HOVER_TIMEOUT_MS = 100L
        private const val STYLUS_DOWN_STALE_MS = 1500L
        private const val TOOL_TYPE_PALM_VALUE = 5
        private const val REQ_RECORD_AUDIO = 4012
        private const val REQ_READ_IMAGES = 4013
        private const val REQ_PICK_GALLERY = 4014
        private const val REQ_PICK_DOCUMENT = 4015
        private const val REQ_VAULT_STORAGE = 4016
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

    private var pageFlipSoundPool: SoundPool? = null
    private val forwardFlipSoundIds = IntArray(3) { 0 }
    private val forwardFlipPcmBuffers = arrayOfNulls<ShortArray>(3)
    private val loadedFlipSoundIds = Collections.synchronizedSet(HashSet<Int>())
    private var pageFlipPreloadStarted: Boolean = false
    private var pageFlipVariantCursor: Int = 0
    private val pageFlipRandom = Random()
    private val pageFlipLock = Any()
    @Volatile
    private var isActivityDestroyed: Boolean = false

    private var textToSpeech: TextToSpeech? = null
    private var ttsReady: Boolean = false
    private var ttsInitializing: Boolean = false
    private var pendingTtsText: String? = null
    private var pendingTtsLanguage: String = "en-US"
    private var pendingTtsRate: Float = 1.0f
    private val ttsLock = Any()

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
            enableHighestRefreshRate()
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
        isActivityDestroyed = true
        pendingRecordResult = null
        pendingImagesResult = null
        pendingGalleryResult = null
        pendingDocumentResult = null
        hardwareChannel?.setMethodCallHandler(null)
        hardwareChannel = null
        cachedFlutterView = null
        releaseRecorder()
        releasePlayer()
        releasePageFlipSoundPool()
        releaseTextToSpeech()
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
                            if (nativeSynthesizedStylusActive) {
                                dispatchSynthesizedStylusEnd(
                                    MotionEvent.ACTION_CANCEL,
                                    SystemClock.uptimeMillis(),
                                )
                            }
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
                    "preloadPageFlipSounds" -> {
                        ensurePageFlipSoundsPreloaded()
                        result.success(true)
                    }
                    "playPageFlipSound" -> {
                        val forward = call.argument<Boolean>("forward") ?: true
                        val volume = (call.argument<Double>("volume") ?: 0.85)
                            .toFloat()
                            .coerceIn(0f, 1f)
                        val intensity = (call.argument<Double>("intensity") ?: 1.0)
                            .toFloat()
                            .coerceIn(0.35f, 1.5f)
                        val styleIndex = call.argument<Int>("styleIndex") ?: 0
                        result.success(
                            handlePlayPageFlipSound(forward, volume, intensity, styleIndex)
                        )
                    }
                    "ttsSpeak" -> {
                        val text = call.argument<String>("text") ?: ""
                        val languageCode = call.argument<String>("languageCode") ?: "en-US"
                        val rate = (call.argument<Double>("rate") ?: 1.0)
                            .toFloat()
                            .coerceIn(0.5f, 2.0f)
                        result.success(handleTtsSpeak(text, languageCode, rate))
                    }
                    "ttsStop" -> {
                        handleTtsStop()
                        result.success(null)
                    }
                    "ttsIsSpeaking" -> {
                        result.success(handleTtsIsSpeaking())
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        result.success(handleInstallApk(path))
                    }
                    "hasPersistentVaultPermission" -> {
                        result.success(handleHasPersistentVaultPermission())
                    }
                    "requestPersistentVaultPermission" -> {
                        result.success(handleRequestPersistentVaultPermission())
                    }
                    "getPersistentVaultRootPath" -> {
                        result.success(handleGetPersistentVaultRootPath())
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
            "epub" -> "application/epub+zip"
            "mobi" -> "application/x-mobipocket-ebook"
            "prc" -> "application/x-mobipocket-ebook"
            "txt" -> "text/plain"
            "md" -> "text/markdown"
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
            val normalizedExts = extensions.map { it.lowercase().trimStart('.') }
            val hasWeaklyMappedExt = normalizedExts.any {
                it == "mobi" || it == "prc" || it == "md" || it == "epub"
            }
            val mimeTypes = if (hasWeaklyMappedExt) {
                listOf("*/*")
            } else {
                normalizedExts
                    .map { mimeTypeForExtension(it) }
                    .filter { it.isNotEmpty() }
                    .distinct()
            }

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
        @Suppress("DEPRECATION")
        val projectionList = mutableListOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DATE_ADDED,
            MediaStore.Images.Media.DATA
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            projectionList.add(MediaStore.Images.Media.RELATIVE_PATH)
        }
        val projection = projectionList.toTypedArray()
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
                @Suppress("DEPRECATION")
                val dataCol = cursor.getColumnIndex(MediaStore.Images.Media.DATA)
                val relPathCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.Images.Media.RELATIVE_PATH)
                } else {
                    -1
                }
                while (cursor.moveToNext() && output.size < limit) {
                    val dataPath = if (dataCol >= 0) (cursor.getString(dataCol) ?: "") else ""
                    val relPath = if (relPathCol >= 0) (cursor.getString(relPathCol) ?: "") else ""
                    val combinedLower = "$dataPath|$relPath".lowercase(Locale.US)
                    if (combinedLower.contains("chemnote/vault") ||
                        combinedLower.contains("chemnote/backup") ||
                        combinedLower.contains(".nomedia")
                    ) {
                        continue
                    }
                    val id = cursor.getLong(idCol)
                    val contentUri = ContentUris.withAppendedId(
                        MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                        id
                    )
                    val thumbFile = File(thumbDir, "thumb_v3_$id.jpg")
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

            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val bitmap = contentResolver.openInputStream(uri)?.use { stream ->
                BitmapFactory.decodeStream(stream, null, decodeOpts)
            } ?: return

            var flatBmp: Bitmap? = null
            try {
                if (bitmap.width <= 0 || bitmap.height <= 0) return
                // Ghép lên nền trắng trước khi nén JPEG để ảnh PNG trong suốt không bị biến thành ô đen.
                val outBmp = Bitmap.createBitmap(
                    bitmap.width,
                    bitmap.height,
                    Bitmap.Config.RGB_565
                )
                flatBmp = outBmp
                val canvas = Canvas(outBmp)
                canvas.drawColor(Color.WHITE)
                canvas.drawBitmap(bitmap, 0f, 0f, null)
                FileOutputStream(outFile).use { fos ->
                    outBmp.compress(Bitmap.CompressFormat.JPEG, 82, fos)
                }
            } finally {
                flatBmp?.recycle()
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
        applySurfaceFrameRate(targetHz)
    }

    private fun applySurfaceFrameRate(targetHz: Float) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val decor = window?.decorView ?: return
        val flutterView = findFlutterView(decor) ?: return
        val surfaceView = findSurfaceViewRecursive(flutterView) ?: return
        val surface = surfaceView.holder?.surface ?: return
        if (!surface.isValid) return
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                surface.setFrameRate(
                    targetHz,
                    Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                    Surface.CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS,
                )
            } else {
                surface.setFrameRate(
                    targetHz,
                    Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                )
            }
        }
    }

    private fun findSurfaceViewRecursive(view: View): SurfaceView? {
        if (view is SurfaceView) return view
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                val found = findSurfaceViewRecursive(view.getChildAt(i))
                if (found != null) return found
            }
        }
        return null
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
                    if (nativeSynthesizedStylusActive) {
                        dispatchSynthesizedStylusEnd(MotionEvent.ACTION_CANCEL, ev.eventTime)
                    }
                    isNativeStylusDown = false
                    isNativeStylusHovering = true
                    lastNativeStylusHoverMs = now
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

        // A fresh hardware ACTION_DOWN always starts a brand-new input stream;
        // never let a stale suppressed palm stream swallow a new finger scroll.
        if (action == MotionEvent.ACTION_DOWN && suppressCurrentTouchStream) {
            if (nativeSynthesizedStylusActive) {
                dispatchSynthesizedStylusEnd(MotionEvent.ACTION_CANCEL, ev.eventTime)
            }
            suppressCurrentTouchStream = false
        }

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
                dispatchSynthesizedStylusEnd(MotionEvent.ACTION_UP, ev.eventTime)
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
            // Never swallow a fresh finger swipe merely because M-Pencil 3 hovered above glass.
            val stylusEngaged = isNativeStylusDown || inCooldown
            val hasPalm = hasNativePalmPointer(ev)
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

    private fun dispatchSynthesizedStylusEnd(action: Int, eventTime: Long) {
        if (!nativeSynthesizedStylusActive) return
        val pid = if (nativeSynthesizedStylusPointerId >= 0) nativeSynthesizedStylusPointerId else 0
        val prop = MotionEvent.PointerProperties().apply {
            id = pid
            toolType = MotionEvent.TOOL_TYPE_STYLUS
        }
        val coords = MotionEvent.PointerCoords().apply {
            x = lastSynthesizedStylusX
            y = lastSynthesizedStylusY
            pressure = 0f
            size = 0f
        }
        val endEv = MotionEvent.obtain(
            nativeSynthesizedStylusDownTime,
            eventTime,
            action,
            1,
            arrayOf(prop),
            arrayOf(coords),
            0,
            0,
            1f,
            1f,
            0,
            0,
            InputDevice.SOURCE_STYLUS,
            0,
        )
        dispatchSynthesizedMotionEvent(endEv)
        nativeSynthesizedStylusActive = false
        nativeSynthesizedStylusPointerId = -1
        isNativeStylusDown = false
    }

    private fun dispatchUnrolledStylusMove(ev: MotionEvent) {
        val count = ev.pointerCount
        val props = Array(count) { i ->
            MotionEvent.PointerProperties().also { ev.getPointerProperties(i, it) }
        }
        val coords = Array(count) { MotionEvent.PointerCoords() }
        // Cap backlog burst amplification after a stalled frame: keep normal 240Hz unrolling
        // for 1–2 historical samples, or emit midpoint + current when a stall coalesced >2.
        val histIndices: IntArray = if (ev.historySize > 2) {
            intArrayOf(ev.historySize / 2)
        } else {
            IntArray(ev.historySize) { it }
        }
        for (h in histIndices) {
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

    private data class PaperFlipVariant(
        val rawResId: Int,
        val fileName: String,
        val seed: Long,
        val durationMs: Int,
        val reverse: Boolean,
        val fStart: Double,
        val fMid: Double,
        val fEnd: Double,
        val qSweep: Double,
        val flutterHz: Double,
        val thumpHz: Double,
    )

    private val pageFlipVariants = arrayOf(
        PaperFlipVariant(
            rawResId = R.raw.page_flip_style_1,
            fileName = "page_flip_style_1.wav",
            seed = 104729L,
            durationMs = 565,
            reverse = false,
            fStart = 1920.0,
            fMid = 680.0,
            fEnd = 1080.0,
            qSweep = 1.85,
            flutterHz = 29.0,
            thumpHz = 245.0,
        ),
        PaperFlipVariant(
            rawResId = R.raw.page_flip_style_2,
            fileName = "page_flip_style_2.wav",
            seed = 224737L,
            durationMs = 743,
            reverse = false,
            fStart = 1820.0,
            fMid = 640.0,
            fEnd = 1010.0,
            qSweep = 1.75,
            flutterHz = 26.5,
            thumpHz = 225.0,
        ),
        PaperFlipVariant(
            rawResId = R.raw.page_flip_style_3,
            fileName = "page_flip_style_3.wav",
            seed = 350377L,
            durationMs = 1094,
            reverse = false,
            fStart = 2040.0,
            fMid = 730.0,
            fEnd = 1140.0,
            qSweep = 1.95,
            flutterHz = 32.5,
            thumpHz = 265.0,
        ),
    )

    private fun loadRawWavPcm(resId: Int): ShortArray? {
        if (resId == 0) return null
        return try {
            val bytes = resources.openRawResource(resId).use { it.readBytes() }
            if (bytes.size <= 44) return null
            var dataStart = 44
            var dataEnd = bytes.size
            // Xác định chính xác vị trí chunk "data" trong tệp WAV chuẩn
            if (bytes.size >= 12 &&
                bytes[0] == 'R'.code.toByte() &&
                bytes[1] == 'I'.code.toByte() &&
                bytes[2] == 'F'.code.toByte() &&
                bytes[3] == 'F'.code.toByte()
            ) {
                var pos = 12
                while (pos + 8 <= bytes.size) {
                    val isData = bytes[pos] == 'd'.code.toByte() &&
                        bytes[pos + 1] == 'a'.code.toByte() &&
                        bytes[pos + 2] == 't'.code.toByte() &&
                        bytes[pos + 3] == 'a'.code.toByte()
                    val chunkSize = (bytes[pos + 4].toInt() and 0xFF) or
                        ((bytes[pos + 5].toInt() and 0xFF) shl 8) or
                        ((bytes[pos + 6].toInt() and 0xFF) shl 16) or
                        ((bytes[pos + 7].toInt() and 0xFF) shl 24)
                    val bodyStart = pos + 8
                    if (isData) {
                        dataStart = bodyStart
                        if (chunkSize > 0 && bodyStart + chunkSize <= bytes.size) {
                            dataEnd = bodyStart + chunkSize
                        }
                        break
                    }
                    if (chunkSize < 0) break
                    pos = bodyStart + chunkSize + (chunkSize and 1)
                }
            }
            val byteCount = (dataEnd - dataStart).coerceAtLeast(0)
            val sampleCount = byteCount / 2
            if (sampleCount <= 0) return null
            val pcm = ShortArray(sampleCount)
            var p = dataStart
            for (i in 0 until sampleCount) {
                val lo = bytes[p].toInt() and 0xFF
                val hi = bytes[p + 1].toInt() shl 8
                pcm[i] = (hi or lo).toShort()
                p += 2
            }
            pcm
        } catch (_: Exception) {
            null
        }
    }

    private fun ensurePageFlipSoundsPreloaded() {
        val pool: SoundPool
        synchronized(pageFlipLock) {
            if (isActivityDestroyed) return
            if (pageFlipPreloadStarted && pageFlipSoundPool != null) return
            pageFlipPreloadStarted = true
            val audioAttrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build()
            pool = SoundPool.Builder()
                .setMaxStreams(4)
                .setAudioAttributes(audioAttrs)
                .build()
            pool.setOnLoadCompleteListener { _, sampleId, status ->
                if (status == 0) {
                    synchronized(pageFlipLock) {
                        loadedFlipSoundIds.add(sampleId)
                    }
                }
            }
            pageFlipSoundPool = pool
        }

        Thread {
            try {
                // Dọn sạch các tệp WAV tổng hợp cũ còn sót trong cacheDir/chemnote_sfx/
                val staleDir = File(cacheDir, "chemnote_sfx")
                if (staleDir.exists() && staleDir.isDirectory) {
                    staleDir.listFiles()?.forEach { file ->
                        if (file.isFile && file.name.startsWith("page_flip_")) {
                            runCatching { file.delete() }
                        }
                    }
                }

                for (i in pageFlipVariants.indices) {
                    if (isActivityDestroyed) break
                    val variant = pageFlipVariants[i]
                    val resId = variant.rawResId
                    val pcm = loadRawWavPcm(resId) ?: synthesizePaperFlipPcm(variant)
                    var aborted = false
                    synchronized(pageFlipLock) {
                        if (isActivityDestroyed || pageFlipSoundPool !== pool) {
                            aborted = true
                        } else if (i < forwardFlipPcmBuffers.size) {
                            forwardFlipPcmBuffers[i] = pcm
                        }
                    }
                    if (aborted) break

                    synchronized(pageFlipLock) {
                        if (isActivityDestroyed || pageFlipSoundPool !== pool) {
                            aborted = true
                        } else {
                            val soundId = runCatching {
                                pool.load(applicationContext, resId, 1)
                            }.getOrDefault(0)
                            if (soundId > 0 && i < forwardFlipSoundIds.size) {
                                forwardFlipSoundIds[i] = soundId
                            }
                        }
                    }
                    if (aborted) break
                }
            } catch (_: Exception) {
                // Bỏ qua an toàn nếu thiết bị hạn chế bộ nhớ đệm âm thanh.
            }
        }.start()
    }

    private fun handlePlayPageFlipSound(
        forward: Boolean,
        volume: Float,
        intensity: Float,
        styleIndex: Int = 0,
    ): Boolean {
        if (volume <= 0.001f || isActivityDestroyed) return false
        ensurePageFlipSoundsPreloaded()

        val effectiveVol = (volume * (0.92f + 0.08f * intensity)).coerceIn(0.02f, 1.0f)
        val jitter = 0.98f + pageFlipRandom.nextFloat() * 0.04f
        val directionOffset = if (forward) 0f else 0.02f
        val rate = (jitter + directionOffset).coerceIn(0.96f, 1.05f)

        val pool: SoundPool?
        val soundId: Int
        var pcmBuffer: ShortArray?
        val chosenVariantIndex: Int
        synchronized(pageFlipLock) {
            pool = pageFlipSoundPool
            val count = pageFlipVariants.size
            val idx = if (styleIndex < 0) {
                // Chế độ Ngẫu nhiên: xoay đều qua cả 3 kiểu âm thanh thật
                val nextIdx = pageFlipVariantCursor % count
                pageFlipVariantCursor = (nextIdx + 1) % count
                nextIdx
            } else {
                styleIndex.coerceIn(0, count - 1)
            }
            chosenVariantIndex = idx
            val directId = forwardFlipSoundIds[idx]
            soundId = if (directId > 0 && loadedFlipSoundIds.contains(directId)) {
                directId
            } else {
                0
            }
            pcmBuffer = forwardFlipPcmBuffers[idx]
        }

        if (pool != null && soundId > 0) {
            val playedViaPool = try {
                pool.play(soundId, effectiveVol, effectiveVol, 1, 0, rate) != 0
            } catch (_: Exception) {
                false
            }
            if (playedViaPool) {
                return true
            }
        }

        val chosenVariant = pageFlipVariants[chosenVariantIndex.coerceIn(0, pageFlipVariants.lastIndex)]
        val resId = chosenVariant.rawResId
        val readyPcm = pcmBuffer ?: run {
            val fresh = loadRawWavPcm(resId) ?: synthesizePaperFlipPcm(chosenVariant)
            synchronized(pageFlipLock) {
                if (chosenVariantIndex < forwardFlipPcmBuffers.size) {
                    forwardFlipPcmBuffers[chosenVariantIndex] = fresh
                }
            }
            fresh
        }

        return playPcmViaAudioTrackWithMediaFallback(
            variant = chosenVariant,
            rawResId = resId,
            pcm = readyPcm,
            volume = effectiveVol,
            rate = rate,
        )
    }

    private fun playPcmViaAudioTrackWithMediaFallback(
        variant: PaperFlipVariant,
        rawResId: Int,
        pcm: ShortArray,
        volume: Float,
        rate: Float,
    ): Boolean {
        if (pcm.isEmpty() || isActivityDestroyed) return false
        Thread {
            var track: AudioTrack? = null
            var playedViaTrack = false
            try {
                val sampleRate = 44100
                val minBuf = AudioTrack.getMinBufferSize(
                    sampleRate,
                    AudioFormat.CHANNEL_OUT_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                ).coerceAtLeast(4096)
                val bufferSize = maxOf(minBuf * 2, 8192)
                val audioAttrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
                val audioFormat = AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()
                val built = AudioTrack.Builder()
                    .setAudioAttributes(audioAttrs)
                    .setAudioFormat(audioFormat)
                    .setBufferSizeInBytes(bufferSize)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()
                track = built
                if (built.state == AudioTrack.STATE_INITIALIZED) {
                    built.setVolume(volume.coerceIn(0.02f, 1.0f))
                    val targetRate = (sampleRate * rate).toInt().coerceIn(36000, 48000)
                    runCatching { built.playbackRate = targetRate }
                    built.play()
                    var offset = 0
                    while (offset < pcm.size && !isActivityDestroyed) {
                        val written = built.write(pcm, offset, pcm.size - offset)
                        if (written <= 0) break
                        offset += written
                    }
                    if (offset > 0) {
                        playedViaTrack = true
                        val playbackMs = ((pcm.size.toLong() * 1000L) / targetRate.toLong()) + 140L
                        Thread.sleep(playbackMs.coerceIn(320L, 1450L))
                    }
                }
            } catch (_: Exception) {
                // Chuyển xuống tầng dự phòng MediaPlayer nếu AudioTrack gặp lỗi trên thiết bị.
            } finally {
                runCatching {
                    track?.let { t ->
                        if (t.playState == AudioTrack.PLAYSTATE_PLAYING) {
                            t.stop()
                        }
                        t.release()
                    }
                }
            }
            if (!playedViaTrack && !isActivityDestroyed) {
                playWavViaOneShotMediaPlayer(variant, rawResId, pcm, volume)
            }
        }.start()
        return true
    }

    private fun playWavViaOneShotMediaPlayer(
        variant: PaperFlipVariant,
        rawResId: Int,
        pcm: ShortArray,
        volume: Float,
    ) {
        var player: MediaPlayer? = null
        try {
            val mp = MediaPlayer()
            player = mp
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build()
            mp.setAudioAttributes(attrs)

            val resId = if (rawResId != 0) rawResId else variant.rawResId
            var configured = false
            if (resId != 0) {
                val afd = runCatching { resources.openRawResourceFd(resId) }.getOrNull()
                if (afd != null) {
                    try {
                        mp.setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
                        configured = true
                    } finally {
                        runCatching { afd.close() }
                    }
                }
            }
            if (!configured) {
                val sfxDir = File(cacheDir, "chemnote_sfx")
                if (!sfxDir.exists()) {
                    sfxDir.mkdirs()
                }
                val wavFile = File(sfxDir, variant.fileName)
                if (!wavFile.exists() || wavFile.length() <= 44L) {
                    writePcmToWav(wavFile, pcm)
                }
                if (!wavFile.exists() || wavFile.length() <= 44L) {
                    runCatching { mp.release() }
                    return
                }
                mp.setDataSource(wavFile.absolutePath)
            }

            val clampedVol = volume.coerceIn(0.02f, 1.0f)
            mp.setVolume(clampedVol, clampedVol)
            mp.setOnCompletionListener { completed ->
                runCatching { completed.release() }
            }
            mp.setOnErrorListener { errored, _, _ ->
                runCatching { errored.release() }
                true
            }
            mp.prepare()
            mp.start()
        } catch (_: Exception) {
            runCatching { player?.release() }
        }
    }

    private fun releasePageFlipSoundPool() {
        synchronized(pageFlipLock) {
            runCatching { pageFlipSoundPool?.release() }
            pageFlipSoundPool = null
            for (i in forwardFlipSoundIds.indices) {
                forwardFlipSoundIds[i] = 0
            }
            for (i in forwardFlipPcmBuffers.indices) {
                forwardFlipPcmBuffers[i] = null
            }
            loadedFlipSoundIds.clear()
            pageFlipPreloadStarted = false
        }
    }

    /**
     * Tổng hợp bộ đệm PCM 16-bit mono 44.1kHz (v2) mô phỏng âm thanh lật trang giấy 3 giai đoạn:
     * 1) Nhấc nhẹ mép giấy & ma sát đầu ngón tay (2.2–5.0kHz)
     * 2) Luồng không khí & độ uốn cong tờ giấy quét tần số cộng hưởng (~1900Hz -> 680Hz -> 1100Hz)
     * 3) Nhịp chạm giấy ấm dịu xuống khối sách (200–360Hz) kèm âm sột soạt tàn dư (~1.6kHz)
     * Tăng cường độ RMS ấm và rõ ràng (pre-tanh drive 2.65, đỉnh chuẩn hóa 0.95) cho loa MatePad.
     */
    private fun synthesizePaperFlipPcm(variant: PaperFlipVariant): ShortArray {
        val sampleRate = 44100
        val sr = sampleRate.toDouble()
        val totalSamples = ((sampleRate.toLong() * variant.durationMs.toLong()) / 1000L)
            .toInt()
            .coerceAtLeast(1024)
        val raw = DoubleArray(totalSamples)
        val rng = Random(variant.seed)

        // Trạng thái bộ tạo nhiễu hồng (Paul Kellet) tạo độ nhám sợi giấy tự nhiên
        var b0 = 0.0
        var b1 = 0.0
        var b2 = 0.0
        var slowNoise = 0.0

        // Bộ lọc ZDF State-Variable Filter (ổn định tuyệt đối khi quét tần số theo từng mẫu)
        var s1BpIc1 = 0.0
        var s1BpIc2 = 0.0
        var s1HpIc1 = 0.0
        var s1HpIc2 = 0.0
        var s2SwIc1 = 0.0
        var s2SwIc2 = 0.0
        var s2BodyIc1 = 0.0
        var s2BodyIc2 = 0.0
        var s2CrkIc1 = 0.0
        var s2CrkIc2 = 0.0
        var s3ThumpIc1 = 0.0
        var s3ThumpIc2 = 0.0
        var s3RustleIc1 = 0.0
        var s3RustleIc2 = 0.0

        val s1EndMs = if (variant.reverse) 46.0 else 55.0
        val s2StartMs = if (variant.reverse) 36.0 else 45.0
        val s2EndMs = if (variant.reverse) 196.0 else 225.0
        val s2SpanMs = s2EndMs - s2StartMs
        val s3StartMs = if (variant.reverse) 182.0 else 210.0

        val crinkle1Ms = s2StartMs + s2SpanMs * (0.24 + rng.nextDouble() * 0.06)
        val crinkle2Ms = s2StartMs + s2SpanMs * (0.54 + rng.nextDouble() * 0.08)
        val crinkle3Ms = s2StartMs + s2SpanMs * (0.79 + rng.nextDouble() * 0.06)

        var thumpPhase = 0.0

        for (i in 0 until totalSamples) {
            val tSec = i.toDouble() / sr
            val tMs = tSec * 1000.0

            val white = rng.nextDouble() * 2.0 - 1.0
            b0 = 0.99765 * b0 + white * 0.0990460
            b1 = 0.96300 * b1 + white * 0.2965164
            b2 = 0.57000 * b2 + white * 1.0526913
            val pink = (b0 + b1 + b2 + white * 0.1848) * 0.18
            val paperNoise = 0.72 * pink + 0.28 * white
            slowNoise = slowNoise * 0.996 + white * 0.004

            var sample = 0.0

            // Giai đoạn 1 (0..55ms): Nhấc nhẹ mép giấy & ma sát sợi giấy vùng cao 2.2–5.0kHz
            if (tMs <= s1EndMs) {
                val attackMs = if (variant.reverse) 12.0 else 16.0
                val env1 = if (tMs < attackMs) {
                    0.5 * (1.0 - cos(PI * tMs / attackMs))
                } else {
                    val decayU = ((tMs - attackMs) / (s1EndMs - attackMs)).coerceIn(0.0, 1.0)
                    (0.5 * (1.0 + cos(PI * decayU))).coerceAtLeast(0.0).pow(1.15)
                }
                val u1 = (tMs / s1EndMs).coerceIn(0.0, 1.0)
                val fc1 = (3850.0 - 1250.0 * u1).coerceIn(2200.0, 5000.0)
                val g1 = tan(PI * fc1 / sr)
                val k1 = 1.0 / 1.1
                val a11 = 1.0 / (1.0 + g1 * (g1 + k1))
                val a21 = g1 * a11
                val a31 = g1 * a21
                val v31 = paperNoise - s1BpIc2
                val v11 = a11 * s1BpIc1 + a21 * v31
                val v21 = s1BpIc2 + a21 * s1BpIc1 + a31 * v31
                s1BpIc1 = 2.0 * v11 - s1BpIc1
                s1BpIc2 = 2.0 * v21 - s1BpIc2
                val bp1 = v11 * k1

                val gHp = tan(PI * 2450.0 / sr)
                val kHp = 1.0 / 0.85
                val a1Hp = 1.0 / (1.0 + gHp * (gHp + kHp))
                val a2Hp = gHp * a1Hp
                val a3Hp = gHp * a2Hp
                val v3Hp = white - s1HpIc2
                val v1Hp = a1Hp * s1HpIc1 + a2Hp * v3Hp
                val v2Hp = s1HpIc2 + a2Hp * s1HpIc1 + a3Hp * v3Hp
                s1HpIc1 = 2.0 * v1Hp - s1HpIc1
                s1HpIc2 = 2.0 * v2Hp - s1HpIc2
                val hp1 = white - kHp * v1Hp - v2Hp

                val frictionMod = 0.84 + 0.16 * sin(2.0 * PI * 56.0 * tSec)
                sample += (0.72 * bp1 + 0.28 * hp1) * env1 * frictionMod * 0.66
            }

            // Giai đoạn 2 (45..225ms): Luồng không khí & độ uốn tờ giấy quét 2 cực cộng hưởng
            if (tMs >= s2StartMs && tMs <= s2EndMs) {
                val u2 = ((tMs - s2StartMs) / s2SpanMs).coerceIn(0.0, 1.0)
                val rawSweep = if (u2 < 0.58) {
                    val p = 0.5 * (1.0 - cos(PI * (u2 / 0.58)))
                    variant.fStart + (variant.fMid - variant.fStart) * p
                } else {
                    val p = 0.5 * (1.0 - cos(PI * ((u2 - 0.58) / 0.42)))
                    variant.fMid + (variant.fEnd - variant.fMid) * p
                }
                val fcSweep = rawSweep.coerceIn(220.0, 4800.0)

                val g2 = tan(PI * fcSweep / sr)
                val k2 = 1.0 / variant.qSweep
                val a12 = 1.0 / (1.0 + g2 * (g2 + k2))
                val a22 = g2 * a12
                val a32 = g2 * a22
                val v32 = paperNoise - s2SwIc2
                val v12 = a12 * s2SwIc1 + a22 * v32
                val v22 = s2SwIc2 + a22 * s2SwIc1 + a32 * v32
                s2SwIc1 = 2.0 * v12 - s2SwIc1
                s2SwIc2 = 2.0 * v22 - s2SwIc2
                val bpSweep = v12 * k2

                // Lớp khí trầm ấm phụ trợ tạo chiều sâu không gian tờ giấy
                val fcBody = (480.0 - 110.0 * sin(PI * u2)).coerceIn(240.0, 720.0)
                val gB = tan(PI * fcBody / sr)
                val kB = 1.0 / 1.15
                val a1B = 1.0 / (1.0 + gB * (gB + kB))
                val a2B = gB * a1B
                val a3B = gB * a2B
                val v3B = pink - s2BodyIc2
                val v1B = a1B * s2BodyIc1 + a2B * v3B
                val v2B = s2BodyIc2 + a2B * s2BodyIc1 + a3B * v3B
                s2BodyIc1 = 2.0 * v1B - s2BodyIc1
                s2BodyIc2 = 2.0 * v2B - s2BodyIc2
                val bpBody = v1B * kB

                // Nếp gấp nhẹ tự nhiên của sợi giấy dọc theo cung lật
                val gC = tan(PI * 3150.0 / sr)
                val kC = 1.0 / 1.45
                val a1C = 1.0 / (1.0 + gC * (gC + kC))
                val a2C = gC * a1C
                val a3C = gC * a2C
                val v3C = paperNoise - s2CrkIc2
                val v1C = a1C * s2CrkIc1 + a2C * v3C
                val v2C = s2CrkIc2 + a2C * s2CrkIc1 + a3C * v3C
                s2CrkIc1 = 2.0 * v1C - s2CrkIc1
                s2CrkIc2 = 2.0 * v2C - s2CrkIc2
                val bpCrinkle = v1C * kC

                val c1 = exp(-((tMs - crinkle1Ms) / 5.2).pow(2.0))
                val c2 = exp(-((tMs - crinkle2Ms) / 4.6).pow(2.0))
                val c3 = exp(-((tMs - crinkle3Ms) / 5.8).pow(2.0))
                val crinkleEnv = 0.26 * (c1 + 0.85 * c2 + 0.72 * c3)

                val whooshEnv = sin(PI * u2).coerceAtLeast(0.0).pow(1.15) * (0.82 + 0.18 * u2)
                val flutter = 1.0 +
                    0.13 * sin(2.0 * PI * variant.flutterHz * tSec + 0.65) +
                    0.10 * slowNoise
                sample += (bpSweep * 0.96 + bpBody * 0.34) * whooshEnv * flutter +
                    bpCrinkle * crinkleEnv * whooshEnv
            }

            // Giai đoạn 3 (210..320ms): Nhịp đáp dịu xuống khối sách (200–360Hz) + tàn dư 1.6kHz
            if (tMs >= s3StartMs) {
                val s3Ms = tMs - s3StartMs
                val thumpEnv = if (s3Ms < 9.0) {
                    sin(0.5 * PI * s3Ms / 9.0)
                } else {
                    exp(-(s3Ms - 9.0) / 23.0)
                }
                val fcThump = (variant.thumpHz * (1.0 - 0.22 * (s3Ms / 90.0).coerceIn(0.0, 1.0)))
                    .coerceIn(170.0, 360.0)
                val gT = tan(PI * fcThump / sr)
                val kT = 1.0 / 1.55
                val a1T = 1.0 / (1.0 + gT * (gT + kT))
                val a2T = gT * a1T
                val a3T = gT * a2T
                val v3T = pink - s3ThumpIc2
                val v1T = a1T * s3ThumpIc1 + a2T * v3T
                val v2T = s3ThumpIc2 + a2T * s3ThumpIc1 + a3T * v3T
                s3ThumpIc1 = 2.0 * v1T - s3ThumpIc1
                s3ThumpIc2 = 2.0 * v2T - s3ThumpIc2
                val bpThump = v1T * kT

                thumpPhase += 2.0 * PI * fcThump / sr
                val bodyTap = sin(thumpPhase) * exp(-s3Ms / 17.0) * 0.14

                val rustleEnv = if (s3Ms < 11.0) {
                    sin(0.5 * PI * s3Ms / 11.0)
                } else {
                    exp(-(s3Ms - 11.0) / 36.0)
                }
                val gR = tan(PI * 1620.0 / sr)
                val kR = 1.0 / 1.2
                val a1R = 1.0 / (1.0 + gR * (gR + kR))
                val a2R = gR * a1R
                val a3R = gR * a2R
                val v3R = paperNoise - s3RustleIc2
                val v1R = a1R * s3RustleIc1 + a2R * v3R
                val v2R = s3RustleIc2 + a2R * s3RustleIc1 + a3R * v3R
                s3RustleIc1 = 2.0 * v1R - s3RustleIc1
                s3RustleIc2 = 2.0 * v2R - s3RustleIc2
                val bpRustle = v1R * kR

                sample += (bpThump * 0.68 + bodyTap) * thumpEnv + bpRustle * rustleEnv * 0.42
            }

            raw[i] = sample
        }

        // Khử DC, bo mượt 5ms đầu & 8ms cuối, nén mềm ấm (drive 3.0) và chuẩn hóa đỉnh về 0.98
        val fadeInSamples = ((sampleRate * 5) / 1000).coerceAtLeast(1)
        val fadeOutSamples = ((sampleRate * 8) / 1000).coerceAtLeast(1)
        var prevX = 0.0
        var prevY = 0.0
        var peak = 1e-6

        for (i in 0 until totalSamples) {
            val x = raw[i]
            val dcFree = x - prevX + 0.995 * prevY
            prevX = x
            prevY = dcFree

            var win = 1.0
            if (i < fadeInSamples) {
                win *= 0.5 * (1.0 - cos(PI * i.toDouble() / fadeInSamples.toDouble()))
            }
            val distFromEnd = totalSamples - 1 - i
            if (distFromEnd < fadeOutSamples) {
                win *= 0.5 * (1.0 - cos(PI * distFromEnd.toDouble() / fadeOutSamples.toDouble()))
            }

            val shaped = tanh(dcFree * win * 3.0)
            raw[i] = shaped
            val mag = kotlin.math.abs(shaped)
            if (mag > peak) peak = mag
        }

        val normGain = 0.98 / peak
        val pcm = ShortArray(totalSamples)
        for (i in 0 until totalSamples) {
            pcm[i] = (raw[i] * normGain * 32767.0).toInt().coerceIn(-32767, 32767).toShort()
        }
        return pcm
    }

    private fun writePcmToWav(
        targetFile: File,
        pcm: ShortArray,
        sampleRate: Int = 44100,
    ) {
        val dataSize = pcm.size * 2
        val tmpFile = File(targetFile.parentFile, "${targetFile.name}.tmp")
        BufferedOutputStream(FileOutputStream(tmpFile), 32768).use { bos ->
            bos.write("RIFF".toByteArray(Charsets.US_ASCII))
            writeIntLE(bos, 36 + dataSize)
            bos.write("WAVE".toByteArray(Charsets.US_ASCII))
            bos.write("fmt ".toByteArray(Charsets.US_ASCII))
            writeIntLE(bos, 16)
            writeShortLE(bos, 1)
            writeShortLE(bos, 1)
            writeIntLE(bos, sampleRate)
            writeIntLE(bos, sampleRate * 2)
            writeShortLE(bos, 2)
            writeShortLE(bos, 16)
            bos.write("data".toByteArray(Charsets.US_ASCII))
            writeIntLE(bos, dataSize)
            for (i in pcm.indices) {
                writeShortLE(bos, pcm[i].toInt())
            }
            bos.flush()
        }
        if (targetFile.exists()) {
            targetFile.delete()
        }
        if (!tmpFile.renameTo(targetFile)) {
            tmpFile.copyTo(targetFile, overwrite = true)
            tmpFile.delete()
        }
    }

    private fun writeIntLE(out: BufferedOutputStream, value: Int) {
        out.write(value and 0xFF)
        out.write((value ushr 8) and 0xFF)
        out.write((value ushr 16) and 0xFF)
        out.write((value ushr 24) and 0xFF)
    }

    private fun writeShortLE(out: BufferedOutputStream, value: Int) {
        out.write(value and 0xFF)
        out.write((value ushr 8) and 0xFF)
    }

    private fun handleTtsSpeak(
        rawText: String,
        languageCode: String,
        rate: Float,
    ): Boolean {
        val cleaned = rawText.trim()
        if (cleaned.isEmpty() || isActivityDestroyed) return false

        synchronized(ttsLock) {
            val existing = textToSpeech
            if (existing != null && ttsReady) {
                return speakChunksInternal(existing, cleaned, languageCode, rate)
            }
            pendingTtsText = cleaned
            pendingTtsLanguage = languageCode
            pendingTtsRate = rate

            if (ttsInitializing) {
                return true
            }
            ttsInitializing = true
            try {
                textToSpeech = TextToSpeech(applicationContext) { status ->
                    synchronized(ttsLock) {
                        ttsInitializing = false
                        if (isActivityDestroyed) {
                            runCatching { textToSpeech?.shutdown() }
                            textToSpeech = null
                            ttsReady = false
                            pendingTtsText = null
                        } else if (status == TextToSpeech.SUCCESS) {
                            ttsReady = true
                            val pending = pendingTtsText
                            val lang = pendingTtsLanguage
                            val pendingRate = pendingTtsRate
                            pendingTtsText = null
                            val engine = textToSpeech
                            if (engine != null && !pending.isNullOrBlank()) {
                                speakChunksInternal(engine, pending, lang, pendingRate)
                            }
                        } else {
                            ttsReady = false
                            pendingTtsText = null
                        }
                    }
                }
                return true
            } catch (_: Exception) {
                ttsInitializing = false
                ttsReady = false
                pendingTtsText = null
                return false
            }
        }
    }

    private fun speakChunksInternal(
        tts: TextToSpeech,
        text: String,
        languageCode: String,
        rate: Float,
    ): Boolean {
        return try {
            val requestedLocale = Locale.forLanguageTag(languageCode.trim().replace('_', '-'))
            var langResult = tts.setLanguage(requestedLocale)
            if (langResult == TextToSpeech.LANG_MISSING_DATA ||
                langResult == TextToSpeech.LANG_NOT_SUPPORTED
            ) {
                if (requestedLocale.language.isNotBlank()) {
                    langResult = tts.setLanguage(Locale(requestedLocale.language))
                }
                if (langResult == TextToSpeech.LANG_MISSING_DATA ||
                    langResult == TextToSpeech.LANG_NOT_SUPPORTED
                ) {
                    tts.setLanguage(Locale.getDefault())
                }
            }
            tts.setSpeechRate(rate.coerceIn(0.5f, 2.0f))

            val maxChunkLen = (TextToSpeech.getMaxSpeechInputLength() - 120).coerceIn(400, 3600)
            val chunks = splitTtsChunks(text, maxChunkLen)
            if (chunks.isEmpty()) return false

            val batchStamp = System.nanoTime()
            var anyQueued = false
            for (idx in chunks.indices) {
                val queueMode = if (idx == 0) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD
                val res = tts.speak(
                    chunks[idx],
                    queueMode,
                    null,
                    "chemnote_tts_${batchStamp}_$idx",
                )
                if (res == TextToSpeech.SUCCESS) {
                    anyQueued = true
                }
            }
            anyQueued
        } catch (_: Exception) {
            false
        }
    }

    private fun splitTtsChunks(text: String, maxLen: Int): List<String> {
        val cleaned = text.trim()
        if (cleaned.isEmpty()) return emptyList()
        if (cleaned.length <= maxLen) return listOf(cleaned)

        val chunks = ArrayList<String>()
        var start = 0
        val total = cleaned.length
        while (start < total) {
            var end = (start + maxLen).coerceAtMost(total)
            if (end < total) {
                var bestBreak = -1
                val minSearch = (start + (maxLen / 2)).coerceAtMost(end)
                for (i in end downTo minSearch) {
                    val ch = cleaned[i - 1]
                    if (ch == '\n' || ch == '.' || ch == '!' || ch == '?' || ch == '…' || ch == ';') {
                        bestBreak = i
                        break
                    }
                }
                if (bestBreak < 0) {
                    for (i in end downTo minSearch) {
                        if (cleaned[i - 1].isWhitespace()) {
                            bestBreak = i
                            break
                        }
                    }
                }
                if (bestBreak > start) {
                    end = bestBreak
                }
            }
            val piece = cleaned.substring(start, end).trim()
            if (piece.isNotEmpty()) {
                chunks.add(piece)
            }
            start = end
            while (start < total && cleaned[start].isWhitespace()) {
                start++
            }
        }
        return chunks
    }

    private fun handleTtsStop() {
        synchronized(ttsLock) {
            pendingTtsText = null
            runCatching { textToSpeech?.stop() }
        }
    }

    private fun handleTtsIsSpeaking(): Boolean {
        synchronized(ttsLock) {
            if (ttsInitializing && !pendingTtsText.isNullOrBlank()) {
                return true
            }
            return try {
                textToSpeech?.isSpeaking == true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun releaseTextToSpeech() {
        synchronized(ttsLock) {
            pendingTtsText = null
            ttsInitializing = false
            ttsReady = false
            runCatching { textToSpeech?.stop() }
            runCatching { textToSpeech?.shutdown() }
            textToSpeech = null
        }
    }

    private fun handleInstallApk(path: String?): String {
        if (path.isNullOrBlank()) return "missing_file"
        val apkFile = File(path)
        if (!apkFile.exists() || !apkFile.isFile) return "missing_file"
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !packageManager.canRequestPackageInstalls()
            ) {
                val settingsIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(settingsIntent)
                return "needs_permission"
            }
            val apkUri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                apkFile
            )
            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(apkUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(installIntent)
            "launched"
        } catch (e: Exception) {
            "error:${e.message ?: e.javaClass.simpleName}"
        }
    }

    private fun handleHasPersistentVaultPermission(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Environment.isExternalStorageManager()
            } else {
                ContextCompat.checkSelfPermission(
                    this,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE
                ) == PackageManager.PERMISSION_GRANTED
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun handleRequestPersistentVaultPermission(): Boolean {
        if (handleHasPersistentVaultPermission()) return true
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val launched = runCatching {
                    val appIntent = Intent(
                        Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                        Uri.parse("package:$packageName")
                    ).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(appIntent)
                }.isSuccess
                if (!launched) {
                    runCatching {
                        val fallbackIntent = Intent(
                            Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION
                        ).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(fallbackIntent)
                    }
                }
                false
            } else {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(
                        Manifest.permission.READ_EXTERNAL_STORAGE,
                        Manifest.permission.WRITE_EXTERNAL_STORAGE
                    ),
                    REQ_VAULT_STORAGE
                )
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun handleGetPersistentVaultRootPath(): String? {
        return try {
            val docsDir = Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOCUMENTS
            )
            File(docsDir, "ChemNote/Vault").absolutePath
        } catch (_: Exception) {
            null
        }
    }
}
