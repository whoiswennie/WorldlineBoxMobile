package io.worldlinebox.worldlinebox_mobile

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Matrix
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.Surface
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.math.max

/** Local, full-rate preview. Image analysis only converts a frame when the sender asks. */
class CallCamera(private val activity: MainActivity, engine: FlutterEngine) {
    companion object { const val permissionCode = 4714 }
    private val main = ContextCompat.getMainExecutor(activity)
    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "worldlinebox/call-camera")
    private var provider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var preview: Preview? = null
    @Volatile private var analysis: ImageAnalysis? = null
    private var view: PreviewView? = null
    private var starting: MethodChannel.Result? = null
    private var front = false
    private var generation = 0
    private data class Shot(val limit: Int, val quality: Int, val force: Boolean, val result: MethodChannel.Result)
    private val wanted = AtomicReference<Shot?>()
    private var pending: Shot? = null

    init {
        engine.platformViewsController.registry.registerViewFactory("worldlinebox/camera-preview",
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, id: Int, args: Any?): PlatformView {
                    val surface = PreviewView(context).apply {
                        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
                        scaleType = PreviewView.ScaleType.FIT_CENTER
                        addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ ->
                            if (view === v) {
                                val rotation = v.display?.rotation ?: Surface.ROTATION_0
                                preview?.targetRotation = rotation
                                analysis?.targetRotation = rotation
                            }
                        }
                    }
                    view = surface
                    preview?.setSurfaceProvider(surface.surfaceProvider)
                    return object : PlatformView {
                        override fun getView() = surface
                        override fun dispose() {
                            if (this@CallCamera.view === surface) {
                                preview?.setSurfaceProvider(null)
                                this@CallCamera.view = null
                            }
                        }
                    }
                }
            })
        channel.setMethodCallHandler { call, result ->
            fun number(key: String) = call.argument<Number>(key)!!.toFloat()
            try {
                when (call.method) {
                    "start" -> {
                        stop()
                        starting = result
                        front = call.argument<Boolean>("front") == true
                        if (activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                            bind()
                        } else activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), permissionCode)
                    }
                    "stop" -> { stop(); result.success(null) }
                    "frame" -> {
                        if (camera == null || pending != null) { result.success(null); return@setMethodCallHandler }
                        val shot = Shot(number("limit").toInt().coerceIn(320, 1280),
                            number("quality").toInt().coerceIn(35, 88), call.argument<Boolean>("force") == true, result)
                        pending = shot
                        wanted.set(shot)
                        handler.postDelayed({
                            if (pending === shot) {
                                pending = null
                                wanted.compareAndSet(shot, null)
                                shot.result.error("timeout", "相机暂时没有画面，请重新开启。", null)
                            }
                        }, 2200)
                    }
                    "zoom" -> {
                        val state = camera?.cameraInfo?.zoomState?.value
                        if (state != null) camera?.cameraControl?.setZoomRatio(number("ratio").coerceIn(state.minZoomRatio, state.maxZoomRatio))
                        result.success(null)
                    }
                    "torch" -> {
                        val future = camera?.cameraControl?.enableTorch(call.argument<Boolean>("on") == true)
                        if (future == null) result.error("closed", "摄像头已关闭。", null)
                        else future.addListener({
                            try { future.get(); result.success(null) }
                            catch (_: Exception) { result.error("torch", "无法使用补光灯。", null) }
                        }, main)
                    }
                    "focus" -> {
                        view?.let { v ->
                            val point = v.meteringPointFactory.createPoint(number("x") * v.width, number("y") * v.height)
                            val action = FocusMeteringAction.Builder(point).setAutoCancelDuration(3, TimeUnit.SECONDS).build()
                            if (camera?.cameraInfo?.isFocusMeteringSupported(action) == true)
                                camera?.cameraControl?.startFocusAndMetering(action)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                if (starting === result) starting = null
                result.error("camera", "相机操作失败，请检查权限或关闭其他相机应用。", null)
            }
        }
    }

    fun permissionResult(granted: Boolean) {
        if (starting == null) return
        if (granted) bind() else {
            starting?.error("permission", "未授权摄像头，可以在系统设置中开启相机权限。", null)
            starting = null
        }
    }

    private fun bind() {
        val token = generation
        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener({
            if (generation != token) return@addListener
            val result = starting ?: return@addListener
            starting = null
            try {
                val source = future.get()
                provider = source
                val back = source.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)
                val selfie = source.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA)
                front = !back || front && selfie
                val selector = if (front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA
                val rotation = activity.window.decorView.display?.rotation ?: Surface.ROTATION_0
                val output = Preview.Builder().setTargetRotation(rotation).build()
                preview = output
                view?.let { output.setSurfaceProvider(it.surfaceProvider) }
                val resolution = ResolutionSelector.Builder().setResolutionStrategy(
                    ResolutionStrategy(Size(1280, 960), ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER)).build()
                val feed = ImageAnalysis.Builder().setTargetRotation(rotation).setResolutionSelector(resolution)
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build()
                analysis = feed
                var previous: IntArray? = null
                feed.setAnalyzer(worker) { image ->
                    try {
                        val shot = if (analysis === feed) wanted.getAndSet(null) else null
                        if (shot != null) {
                            try {
                                val signature = signature(image)
                                val old = previous
                                val changed = old == null || signature.indices.sumOf { abs(signature[it] - old[it]) } > 7 * signature.size ||
                                    signature.indices.count { abs(signature[it] - old[it]) > 32 } >= 8
                                val bytes = if (shot.force || changed) encode(image, shot) else null
                                if (bytes != null) previous = signature
                                complete(shot, bytes)
                            } catch (_: Exception) { complete(shot, null, true) }
                        }
                    } finally { image.close() }
                }
                val active = source.bindToLifecycle(activity, selector, output, feed)
                camera = active
                val zoom = active.cameraInfo.zoomState.value
                result.success(mapOf("front" to front, "flip" to (back && selfie), "torch" to active.cameraInfo.hasFlashUnit(),
                    "minZoom" to (zoom?.minZoomRatio ?: 1f), "maxZoom" to (zoom?.maxZoomRatio ?: 1f)))
            } catch (_: Exception) {
                stop()
                result.error("camera", "无法打开摄像头，请检查权限或相机占用情况。", null)
            }
        }, main)
    }

    private fun complete(shot: Shot, bytes: ByteArray?, failed: Boolean = false) = main.execute {
        if (pending === shot) {
            pending = null
            if (failed) shot.result.error("encode", "无法读取当前画面。", null) else shot.result.success(bytes)
        }
    }

    // Sample luma without allocating a full bitmap for stationary scenes.
    private fun signature(image: ImageProxy): IntArray {
        val plane = image.planes[0]
        val buffer = plane.buffer
        return IntArray(16 * 12) { i ->
            val x = ((i % 16) * 2 + 1) * image.width / 32
            val y = ((i / 16) * 2 + 1) * image.height / 24
            buffer.get(y * plane.rowStride + x * plane.pixelStride).toInt() and 255
        }
    }

    private fun encode(image: ImageProxy, shot: Shot): ByteArray {
        val original = image.toBitmap()
        val scale = minOf(1f, shot.limit.toFloat() / max(original.width, original.height))
        val matrix = Matrix().apply {
            setScale(scale, scale)
            postRotate(image.imageInfo.rotationDegrees.toFloat())
        }
        val frame = Bitmap.createBitmap(original, 0, 0, original.width, original.height, matrix, true)
        if (frame !== original) original.recycle()
        try {
            val bytes = ByteArrayOutputStream()
            check(frame.compress(Bitmap.CompressFormat.JPEG, shot.quality, bytes))
            // Preserve fine strokes on dense text. Avoid jumping straight
            // from a high-quality capture to very coarse JPEG quantization.
            for (quality in listOf(78, 68, 55, 42)) {
                if (bytes.size() <= 300 * 1024) break
                if (quality >= shot.quality) continue
                bytes.reset()
                check(frame.compress(Bitmap.CompressFormat.JPEG, quality, bytes))
            }
            check(bytes.size() in 1..300 * 1024)
            return bytes.toByteArray()
        } finally { frame.recycle() }
    }

    fun stop() {
        generation++
        starting?.error("closed", "摄像头已关闭。", null)
        starting = null
        wanted.set(null)
        pending?.result?.success(null)
        pending = null
        analysis?.clearAnalyzer()
        val bound = listOfNotNull(preview, analysis)
        if (bound.isNotEmpty()) provider?.unbind(*bound.toTypedArray())
        preview = null
        analysis = null
        camera = null
    }

    fun close() {
        stop()
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }
}
