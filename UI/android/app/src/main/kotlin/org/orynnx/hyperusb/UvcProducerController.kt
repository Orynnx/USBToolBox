package org.orynnx.hyperusb

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RectF
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.Image
import android.media.ImageReader
import android.media.MediaMetadataRetriever
import android.media.projection.MediaProjection
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Size
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.Closeable
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantLock

/**
 * The app-side UVC Producer.  Core owns ConfigFS/V4L2; this class only turns
 * Android sources into frames for Core's documented uvc.sock protocol.
 */
class UvcProducerController(
    private val activity: Activity,
    private val onState: (Map<String, Any>) -> Unit = {},
) : Closeable {
    companion object {
        private const val DEFAULT_SOCKET_PATH = "/data/adb/usb_sub/uvc.sock"
        private const val WIDTH = 1280
        private const val HEIGHT = 720
        private const val FPS = 30
        // 640 KiB * 30 FPS = 19.7 MiB/s，给 USB 2.0 HS UVC 传输保留足够余量。
        private const val MAX_MJPEG_FRAME_BYTES = 640 * 1024
        private const val MSG_HELLO = 1
        private const val MSG_FORMAT = 2
        private const val MSG_STREAM_ON = 3
        private const val MSG_STREAM_OFF = 4
        private const val MSG_FRAME = 5
        private const val FOURCC_MJPG = 0x47504a4d // "MJPG" in little endian
    }

    private enum class Source { BACK, FRONT, SCREEN, FILE }

    private var source: Source? = null
    private var socket: UvcSocketClient? = null
    private var framePipeline: UvcFramePipeline<ByteArray>? = null
    private var cameraJpegPipeline: UvcFramePipeline<ByteArray>? = null
    private var cameraThread: HandlerThread? = null
    private var camera: CameraDevice? = null
    private var cameraSession: CameraCaptureSession? = null
    private var reader: ImageReader? = null
    private var display: VirtualDisplay? = null
    private var registeredProjection: MediaProjection? = null
    private val fileExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private var fileTask: Future<*>? = null
    private val running = AtomicBoolean(false)
    @Volatile private var producerState = UvcProducerState.STOPPED
    @Volatile private var sessionToken = ""
    @Volatile private var formatNegotiated = false
    @Volatile private var hostStreaming = false
    private var captureWidth = WIDTH
    private var captureHeight = HEIGHT
    @Volatile private var rotationDegrees = 0

    fun start(
        sourceName: String,
        videoUri: String?,
        socketPath: String? = null,
        requestedSessionToken: String? = null,
    ): Map<String, Any> {
        stopInternal(stopScreenService = false)
        rotationDegrees = 0
        val requestedSource = when (sourceName) {
            "back" -> Source.BACK
            "front" -> Source.FRONT
            "screen" -> Source.SCREEN
            "file" -> Source.FILE
            else -> error("Unsupported UVC source")
        }
        if ((requestedSource == Source.BACK || requestedSource == Source.FRONT) &&
            activity.checkSelfPermission(android.Manifest.permission.CAMERA) != android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            error("Camera permission has not been granted")
        }
        if (requestedSource == Source.SCREEN && UvcScreenCaptureService.projection == null) {
            error("Screen capture permission has not been granted")
        }
        if (requestedSource == Source.FILE && videoUri.isNullOrBlank()) {
            error("Select an MP4 file first")
        }

        sessionToken = requestedSessionToken.orEmpty()
        formatNegotiated = false
        hostStreaming = false
        transition(UvcProducerState.CONNECTING_CORE)
        lateinit var opened: UvcSocketClient
        opened = UvcSocketClient(
            WIDTH,
            HEIGHT,
            FPS,
            socketPath ?: DEFAULT_SOCKET_PATH,
            onControlState = { format, streaming -> onSocketControlState(opened, format, streaming) },
            onFailure = { error -> onSocketFailure(opened, error) },
        )
        opened.open()
        socket = opened
        framePipeline = UvcFramePipeline(
            hostStreaming = ::socketIsStreaming,
            encodeAndSend = { frame -> if (running.get()) opened.sendFrame(frame) },
        )
        cameraJpegPipeline = UvcFramePipeline(
            hostStreaming = ::socketIsStreaming,
            encodeAndSend = { jpeg -> transformJpeg(jpeg)?.let(opened::sendFrame) },
        )
        transition(UvcProducerState.PRODUCER_CONNECTED)
        this.source = requestedSource
        running.set(true)
        try {
            transition(UvcProducerState.STARTING_SOURCE)
            when (requestedSource) {
                Source.BACK -> startCamera(false)
                Source.FRONT -> startCamera(true)
                Source.SCREEN -> startScreen()
                Source.FILE -> startFile(videoUri!!)
            }
            transition(UvcProducerState.SOURCE_READY)
            publishNegotiatedState()
        } catch (error: Exception) {
            transition(UvcProducerState.FAILED, error.message)
            stopInternal(stopScreenService = true)
            throw error
        }
        return mapOf(
            "running" to true,
            "source" to sourceName,
            "width" to WIDTH,
            "height" to HEIGHT,
            "fps" to FPS,
            "format" to "mjpeg",
            "rotation" to rotationDegrees,
        )
    }

    fun status(): Map<String, Any> = mapOf(
        "running" to running.get(),
        "source" to (source?.name?.lowercase() ?: ""),
        "width" to WIDTH,
        "height" to HEIGHT,
        "fps" to FPS,
        "format" to "mjpeg",
        "rotation" to rotationDegrees,
        "state" to producerState.wireName(),
        "sessionToken" to sessionToken,
    )

    /** 固定 UVC 描述符无需重建，旋转只改变后续 Producer 帧的像素方向。 */
    fun setRotation(rotation: Int): Map<String, Any> {
        require(rotation in setOf(0, 90, 180, 270)) { "Invalid UVC rotation" }
        require(running.get()) { "UVC producer is not running" }
        rotationDegrees = rotation
        return status()
    }

    fun stop(): Map<String, Any> = stopInternal(stopScreenService = true)

    private fun stopInternal(stopScreenService: Boolean): Map<String, Any> {
        running.set(false)
        val activeDisplay = display
        display = null
        val activeProjection = registeredProjection
        registeredProjection = null
        val activeReader = reader
        reader = null
        val activeSession = cameraSession
        cameraSession = null
        val activeCamera = camera
        camera = null
        val activeThread = cameraThread
        cameraThread = null
        val activeSocket = socket
        socket = null
        val activePipeline = framePipeline
        framePipeline = null
        val activeCameraJpegPipeline = cameraJpegPipeline
        cameraJpegPipeline = null
        source = null
        rotationDegrees = 0
        sessionToken = ""
        formatNegotiated = false
        hostStreaming = false

        // A file decoder can be waiting inside MediaMetadataRetriever. Cancel
        // it before releasing other frame consumers so it cannot emit again.
        fileTask?.cancel(true)
        fileTask = null
        activePipeline?.close()
        activeCameraJpegPipeline?.close()
        try { activeSession?.stopRepeating() } catch (_: Exception) {}
        try { activeSession?.abortCaptures() } catch (_: Exception) {}
        try { activeSession?.close() } catch (_: Exception) {}
        try { activeCamera?.close() } catch (_: Exception) {}
        try { activeReader?.setOnImageAvailableListener(null, null) } catch (_: Exception) {}
        try { activeReader?.close() } catch (_: Exception) {}
        try { activeDisplay?.release() } catch (_: Exception) {}
        try { activeProjection?.unregisterCallback(projectionCallback) } catch (_: Exception) {}
        try { activeThread?.quitSafely() } catch (_: Exception) {}
        if (activeThread != null) {
            try { activeThread.join(750) } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
            if (activeThread.isAlive) activeThread.interrupt()
        }
        try { activeSocket?.close() } catch (_: Exception) {}
        if (stopScreenService) {
            try {
                activity.stopService(Intent(activity, UvcScreenCaptureService::class.java).apply {
                    action = UvcScreenCaptureService.ACTION_STOP
                })
            } catch (_: Exception) {}
        }
        transition(UvcProducerState.STOPPED)
        return status()
    }

    override fun close() {
        stop()
        fileExecutor.shutdownNow()
    }

    private data class CameraCapability(
        val id: String,
        val size: Size,
        val fpsRange: android.util.Range<Int>,
    )

    private fun findCameraId(manager: CameraManager, front: Boolean): String =
        manager.cameraIdList.firstOrNull { id ->
            manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) ==
                if (front) CameraCharacteristics.LENS_FACING_FRONT else CameraCharacteristics.LENS_FACING_BACK
        } ?: error("Requested camera is unavailable")

    private fun selectCameraCapability(front: Boolean): CameraCapability {
        val manager = activity.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val cameraId = findCameraId(manager, front)
        val characteristics = manager.getCameraCharacteristics(cameraId)
        val map = requireNotNull(
            characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP),
        ) { "This camera does not expose a stream configuration map" }
        val sizes: List<Size> = map.getOutputSizes(ImageFormat.JPEG)
            ?.filter { it.width > 0 && it.height > 0 }
            ?: emptyList()
        require(sizes.isNotEmpty()) { "This camera does not provide JPEG output" }
        // 采集尺寸可以因硬件不同而不同；最终统一信箱填充为 1280x720。
        val size = sizes.minWithOrNull(
            compareBy<Size>(
                { kotlin.math.abs(it.width.toDouble() / it.height - WIDTH.toDouble() / HEIGHT) },
                { kotlin.math.abs(it.width.toLong() * it.height - WIDTH.toLong() * HEIGHT) },
            ),
        )!!
        val ranges = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
            ?.filter { it.upper > 0 }
            ?: emptyList()
        require(ranges.isNotEmpty()) { "This camera does not expose an AE frame-rate range" }
        val fpsRange = ranges.minWithOrNull(
            compareBy<android.util.Range<Int>>(
                { if (it.lower == it.upper) 0 else 1 },
                { if (it.contains(FPS)) 0 else 1 },
                { kotlin.math.abs(it.upper - FPS) },
            ),
        )!!
        require(fpsRange.contains(FPS)) {
            "This camera cannot provide the fixed UVC 30 FPS mode"
        }
        return CameraCapability(cameraId, size, fpsRange)
    }

    private fun startCamera(front: Boolean) {
        val manager = activity.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val capability = selectCameraCapability(front)
        captureWidth = capability.size.width
        captureHeight = capability.size.height
        val thread = HandlerThread("hyperusb-uvc-camera").also { it.start() }
        cameraThread = thread
        val handler = Handler(thread.looper)
        reader = ImageReader.newInstance(captureWidth, captureHeight, ImageFormat.JPEG, 3).also { imageReader ->
            imageReader.setOnImageAvailableListener({ sourceReader ->
                sourceReader.acquireLatestImage()?.use { image ->
                    cameraJpegPipeline?.offer(readJpeg(image))
                }
            }, handler)
        }
        manager.openCamera(capability.id, object : CameraDevice.StateCallback() {
            override fun onOpened(device: CameraDevice) {
                if (!running.get()) {
                    device.close()
                    return
                }
                camera = device
                val output = reader?.surface ?: return
                device.createCaptureSession(listOf(output), object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        if (!running.get()) {
                            session.close()
                            return
                        }
                        cameraSession = session
                        val request = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                            addTarget(output)
                            set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, capability.fpsRange)
                        }.build()
                        session.setRepeatingRequest(request, null, handler)
                    }
                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        session.close()
                    }
                }, handler)
            }
            override fun onDisconnected(device: CameraDevice) = device.close()
            override fun onError(device: CameraDevice, error: Int) = device.close()
        }, handler)
    }

    private fun startScreen() {
        val capture = UvcScreenCaptureService.projection
            ?: error("Screen capture permission has not been granted")
        // Image conversion, JPEG encoding, and socket writes are all invoked
        // from this dedicated looper. The main looper only owns the permission
        // UI; it must never process a screen frame.
        val thread = HandlerThread("hyperusb-uvc-screen").also { it.start() }
        cameraThread = thread
        val handler = Handler(thread.looper)
        capture.registerCallback(projectionCallback, handler)
        registeredProjection = capture
        val metrics = activity.resources.displayMetrics
        val size = fitWithin(metrics.widthPixels, metrics.heightPixels)
        captureWidth = size.width
        captureHeight = size.height
        reader = ImageReader.newInstance(captureWidth, captureHeight, PixelFormat.RGBA_8888, 3).also { imageReader ->
            imageReader.setOnImageAvailableListener({ sourceReader ->
                sourceReader.acquireLatestImage()?.use { image ->
                    sendMjpeg(rgbaToMjpeg(image))
                }
            }, handler)
        }
        display = capture.createVirtualDisplay(
            "HyperUSB UVC screen",
            captureWidth,
            captureHeight,
            activity.resources.displayMetrics.densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            reader!!.surface,
            null,
            null,
        )
    }

    private fun startFile(uri: String) {
        fileTask = fileExecutor.submit {
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(activity, android.net.Uri.parse(uri))
                val durationUs = (retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L) * 1000L
                require(durationUs > 0) { "The selected MP4 has no video duration" }
                var timestampUs = 0L
                val frameIntervalUs = 1_000_000L / FPS
                val startedAtNs = SystemClock.elapsedRealtimeNanos()
                var frameIndex = 0L
                while (running.get() && source == Source.FILE && !Thread.currentThread().isInterrupted) {
                    if (!socketIsStreaming()) {
                        Thread.sleep(30)
                        continue
                    }
                    val targetNs = startedAtNs + frameIndex * frameIntervalUs * 1_000L
                    val remainingNs = targetNs - SystemClock.elapsedRealtimeNanos()
                    if (remainingNs > 0) {
                        Thread.sleep(remainingNs / 1_000_000L, (remainingNs % 1_000_000L).toInt())
                    } else if (-remainingNs > frameIntervalUs * 2_000L) {
                        // A slow decoder must skip stale presentation slots;
                        // catching up by emitting an unbounded burst harms UVC.
                        frameIndex = (SystemClock.elapsedRealtimeNanos() - startedAtNs) / (frameIntervalUs * 1_000L)
                        timestampUs = (frameIndex * frameIntervalUs) % durationUs
                    }
                    val bitmap = retriever.getFrameAtTime(timestampUs, MediaMetadataRetriever.OPTION_CLOSEST)
                    if (bitmap != null) {
                        val bytes = transformBitmap(bitmap)
                        bitmap.recycle()
                        sendMjpeg(bytes)
                    }
                    timestampUs += frameIntervalUs
                    if (timestampUs >= durationUs) timestampUs = 0L
                    frameIndex++
                }
            } finally {
                retriever.release()
            }
        }
    }

    private fun socketIsStreaming(): Boolean = socket?.canSendFrames == true

    private fun transition(next: UvcProducerState, error: String? = null) {
        producerState = next
        val event = HashMap(status())
        if (error != null) event["error"] = error
        onState(event)
    }

    private fun onSocketControlState(
        activeSocket: UvcSocketClient,
        format: Boolean,
        streaming: Boolean,
    ) {
        if (socket !== activeSocket || !running.get()) return
        formatNegotiated = format
        hostStreaming = streaming
        publishNegotiatedState()
    }

    private fun publishNegotiatedState() {
        if (!running.get()) return
        when {
            formatNegotiated && hostStreaming -> transition(UvcProducerState.HOST_STREAMING)
            formatNegotiated -> transition(UvcProducerState.FORMAT_NEGOTIATED)
        }
    }

    private fun onSocketFailure(activeSocket: UvcSocketClient, error: String) {
        if (socket !== activeSocket || !running.get()) return
        transition(UvcProducerState.FAILED, error)
        Thread({
            if (socket === activeSocket) stopInternal(stopScreenService = true)
        }, "hyperusb-uvc-failure-cleanup").start()
    }

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            if (running.get() && source == Source.SCREEN) stop()
        }
    }

    private fun sendMjpeg(bytes: ByteArray?) {
        if (bytes != null && running.get()) framePipeline?.offer(bytes)
    }

    private fun readJpeg(image: Image): ByteArray {
        val buffer = image.planes[0].buffer
        return ByteArray(buffer.remaining()).also(buffer::get)
    }

    private fun rgbaToMjpeg(image: Image): ByteArray? {
        val plane = image.planes[0]
        val buffer = plane.buffer
        val rowStride = plane.rowStride
        val pixelStride = plane.pixelStride
        val pixels = IntArray(captureWidth * captureHeight)
        var outputIndex = 0
        for (y in 0 until captureHeight) {
            for (x in 0 until captureWidth) {
                val position = y * rowStride + x * pixelStride
                val r = buffer.get(position).toInt() and 0xff
                val g = buffer.get(position + 1).toInt() and 0xff
                val b = buffer.get(position + 2).toInt() and 0xff
                pixels[outputIndex++] = android.graphics.Color.rgb(r, g, b)
            }
        }
        val bitmap = Bitmap.createBitmap(pixels, captureWidth, captureHeight, Bitmap.Config.ARGB_8888)
        return try {
            transformBitmap(bitmap)
        } finally {
            bitmap.recycle()
        }
    }

    /** 所有来源等比信箱填充为固定 720p，避免改变原始画面比例。 */
    private fun transformJpeg(bytes: ByteArray): ByteArray? {
        val bitmap = android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            ?: error("Unable to decode camera JPEG")
        return try {
            transformBitmap(bitmap)
        } finally {
            bitmap.recycle()
        }
    }

    private fun transformBitmap(bitmap: Bitmap): ByteArray? {
        val canvasBitmap = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
        val rotation = rotationDegrees
        val rotated = if (rotation == 0) {
            bitmap
        } else {
            Bitmap.createBitmap(
                bitmap,
                0,
                0,
                bitmap.width,
                bitmap.height,
                Matrix().apply { postRotate(rotation.toFloat()) },
                true,
            )
        }
        return try {
            val scale = minOf(WIDTH.toFloat() / rotated.width, HEIGHT.toFloat() / rotated.height)
            val drawWidth = rotated.width * scale
            val drawHeight = rotated.height * scale
            Canvas(canvasBitmap).apply {
                drawColor(Color.BLACK)
                drawBitmap(
                    rotated,
                    null,
                    RectF((WIDTH - drawWidth) / 2, (HEIGHT - drawHeight) / 2, (WIDTH + drawWidth) / 2, (HEIGHT + drawHeight) / 2),
                    Paint(Paint.FILTER_BITMAP_FLAG),
                )
            }
            encodeWithinUsb2Budget(canvasBitmap)
        } finally {
            if (rotated !== bitmap) rotated.recycle()
            canvasBitmap.recycle()
        }
    }

    /** 将复杂画面逐级降低 JPEG 质量；仍超限时丢帧而不是挤占 USB 2.0 带宽。 */
    private fun encodeWithinUsb2Budget(bitmap: Bitmap): ByteArray? {
        for (quality in intArrayOf(75, 65, 55, 45, 35)) {
            val bytes = java.io.ByteArrayOutputStream().use { output ->
                check(bitmap.compress(Bitmap.CompressFormat.JPEG, quality, output)) {
                    "Unable to encode the UVC MJPEG frame"
                }
                output.toByteArray()
            }
            if (bytes.size <= MAX_MJPEG_FRAME_BYTES) return bytes
        }
        return null
    }

    private fun fitWithin(width: Int, height: Int): Size {
        val scale = minOf(WIDTH.toDouble() / width, HEIGHT.toDouble() / height, 1.0)
        return Size(
            ((width * scale).toInt().coerceAtLeast(2)) and -2,
            ((height * scale).toInt().coerceAtLeast(2)) and -2,
        )
    }

    /* Obsolete inlined socket implementation retained only as source history;
       UvcSocketClient above is the sole compiled transport. */
    /*
    private class RootUvcSocket(
        private val expectedWidth: Int,
        private val expectedHeight: Int,
        private val expectedFps: Int,
        private val socketPath: String,
        private val onControlState: (formatCompatible: Boolean, streaming: Boolean) -> Unit,
        private val onFailure: (String) -> Unit,
    ) : Closeable {
        private var process: Process? = null
        private var input: InputStream? = null
        private var output: OutputStream? = null
        private var controlThread: Thread? = null
        @Volatile private var closing = false
        private val writeLock = ReentrantLock()
        @Volatile var streaming = false
            private set
        @Volatile private var formatCompatible = false

        val canSendFrames: Boolean
            get() = streaming && formatCompatible
        private var sequence = 0L

        fun open() {
            closing = false
            process = ProcessBuilder("su", "-c", "exec toybox nc -U $socketPath").start()
            input = BufferedInputStream(process!!.inputStream)
            output = BufferedOutputStream(process!!.outputStream)
            writeMessage(MSG_HELLO, ByteArray(0))
            controlThread = Thread({ readControlLoop() }, "hyperusb-uvc-control").apply {
                isDaemon = true
                start()
            }
        }

        fun sendFrame(data: ByteArray) {
            val payload = ByteBuffer.allocate(24 + data.size).order(ByteOrder.LITTLE_ENDIAN)
                .putLong(sequence++)
                .putLong(SystemClock.elapsedRealtimeNanos())
                .putInt(data.size)
                .putInt(0)
                .put(data)
                .array()
            writeMessage(MSG_FRAME, payload)
        }

        private fun readControlLoop() {
            try {
                val source = input ?: return
                while (true) {
                    val header = readExact(source, 12)
                    require(header.copyOfRange(0, 4).contentEquals(byteArrayOf('H'.code.toByte(), 'U'.code.toByte(), 'V'.code.toByte(), 'C'.code.toByte()))) { "Invalid UVC socket magic" }
                    val values = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN)
                    values.position(6)
                    val type = values.short.toInt() and 0xffff
                    val size = values.int
                    require(size in 0..(128 * 1024 * 1024)) { "Invalid UVC control payload size" }
                    val payload = readExact(source, size)
                    when (type) {
                        MSG_FORMAT -> {
                            val format = ByteBuffer.wrap(payload).order(ByteOrder.LITTLE_ENDIAN)
                            if (payload.size == 16) {
                                val fourcc = format.int
                                val width = format.int
                                val height = format.int
                                val fps = format.int
                                formatCompatible = fourcc == FOURCC_MJPG &&
                                    width == expectedWidth &&
                                    height == expectedHeight &&
                                    fps == expectedFps
                                onControlState(formatCompatible, streaming)
                            }
                        }
                        MSG_STREAM_ON -> {
                            streaming = true
                            onControlState(formatCompatible, streaming)
                        }
                        MSG_STREAM_OFF -> {
                            streaming = false
                            onControlState(formatCompatible, streaming)
                        }
                    }
                }
            } catch (error: Exception) {
                streaming = false
                formatCompatible = false
                if (!closing) onFailure(error.message ?: error.javaClass.simpleName)
            }
        }

        private fun writeMessage(type: Int, payload: ByteArray) {
            writeLock.lock()
            try {
                val sink = output ?: error("UVC socket is closed")
                val header = ByteBuffer.allocate(12).order(ByteOrder.LITTLE_ENDIAN)
                    .put(byteArrayOf('H'.code.toByte(), 'U'.code.toByte(), 'V'.code.toByte(), 'C'.code.toByte()))
                    .putShort(1)
                    .putShort(type.toShort())
                    .putInt(payload.size)
                    .array()
                sink.write(header)
                sink.write(payload)
                sink.flush()
            } finally {
                writeLock.unlock()
            }
        }

        private fun readExact(stream: InputStream, size: Int): ByteArray {
            val result = ByteArray(size)
            var offset = 0
            while (offset < size) {
                val count = stream.read(result, offset, size - offset)
                if (count < 0) error("UVC socket closed")
                offset += count
            }
            return result
        }

        override fun close() {
            closing = true
            streaming = false
            val currentProcess = process
            val currentControlThread = controlThread
            process = null
            controlThread = null
            // A peer can stop reading while a frame write is blocked. Never
            // wait forever for that writer before closing its file descriptors.
            if (writeLock.tryLock(100, TimeUnit.MILLISECONDS)) {
                try {
                    try { output?.close() } catch (_: Exception) {}
                    try { input?.close() } catch (_: Exception) {}
                    output = null
                    input = null
                } finally {
                    writeLock.unlock()
                }
            } else {
                try { output?.close() } catch (_: Exception) {}
                try { input?.close() } catch (_: Exception) {}
                output = null
                input = null
            }
            currentControlThread?.interrupt()
            if (currentProcess != null) {
                currentProcess.destroy()
                try {
                    if (!currentProcess.waitFor(500, TimeUnit.MILLISECONDS)) {
                        currentProcess.destroyForcibly()
                        currentProcess.waitFor(500, TimeUnit.MILLISECONDS)
                    }
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    currentProcess.destroyForcibly()
                }
            }
            try { currentControlThread?.join(500) } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }
    */
}
