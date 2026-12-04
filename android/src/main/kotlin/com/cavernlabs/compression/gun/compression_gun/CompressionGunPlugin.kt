package com.cavernlabs.compression.gun.compression_gun

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import io.flutter.embedding.engine.plugins.FlutterPlugin
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import kotlin.math.min
import kotlin.math.roundToInt

/** CompressionGunPlugin */
class CompressionGunPlugin :
    FlutterPlugin,
    CompressionGunPluginApi {
    private var applicationContext: Context? = null

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = flutterPluginBinding.applicationContext
        CompressionGunPluginApi.setUp(flutterPluginBinding.binaryMessenger, this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = null
        CompressionGunPluginApi.setUp(binding.binaryMessenger, null)
    }

    override suspend fun compressVideo(config: VideoCompressionConfig): VideoCompressionResult {
        throw FlutterError(
            "UNIMPLEMENTED",
            "Video compression is currently only supported on iOS.",
            null,
        )
    }

    override fun cancelVideoCompression(taskId: String) {
        throw FlutterError(
            "UNIMPLEMENTED",
            "Video compression is currently only supported on iOS.",
            null,
        )
    }

    override suspend fun compressImage(config: CompressionConfig): String? =
        withContext(Dispatchers.IO) {
            val rawPath = config.path.trim()
            if (rawPath.isEmpty()) {
                throw FlutterError("INVALID_ARGUMENT", "Input image path must not be empty.", null)
            }

            val quality = config.quality.toInt()
            if (quality !in 0..100) {
                throw FlutterError(
                    "INVALID_ARGUMENT",
                    "Compression quality must be between 0 and 100, got $quality.",
                    null,
                )
            }

            val maxWidth = config.maxWidth?.toInt()
            val maxHeight = config.maxHeight?.toInt()
            if (maxWidth != null && maxWidth <= 0) {
                throw FlutterError("INVALID_ARGUMENT", "maxWidth must be positive, got $maxWidth.", null)
            }
            if (maxHeight != null && maxHeight <= 0) {
                throw FlutterError("INVALID_ARGUMENT", "maxHeight must be positive, got $maxHeight.", null)
            }

            val resolvedPath = resolveFilePath(rawPath)
            val inputFile = File(resolvedPath)
            if (!inputFile.exists() || !inputFile.isFile) {
                throw FlutterError("FILE_NOT_FOUND", "Input file does not exist: $resolvedPath", null)
            }

            val boundsOptions = BitmapFactory.Options().apply {
                inJustDecodeBounds = true
            }
            BitmapFactory.decodeFile(inputFile.absolutePath, boundsOptions)
            val rawWidth = boundsOptions.outWidth
            val rawHeight = boundsOptions.outHeight
            if (rawWidth <= 0 || rawHeight <= 0) {
                throw FlutterError(
                    "DECODE_ERROR",
                    "Failed to decode image dimensions for: $resolvedPath",
                    null,
                )
            }

            val orientation = readExifOrientation(inputFile.absolutePath)
            val swapsAxes = isAxisSwappingOrientation(orientation)
            val orientedWidth = if (swapsAxes) rawHeight else rawWidth
            val orientedHeight = if (swapsAxes) rawWidth else rawHeight

            val (targetWidth, targetHeight) = calculateTargetSize(
                srcWidth = orientedWidth,
                srcHeight = orientedHeight,
                maxWidth = maxWidth,
                maxHeight = maxHeight,
            )

            val sampleWidth = if (swapsAxes) targetHeight else targetWidth
            val sampleHeight = if (swapsAxes) targetWidth else targetHeight
            val decodeOptions = BitmapFactory.Options().apply {
                inSampleSize = calculateInSampleSize(rawWidth, rawHeight, sampleWidth, sampleHeight)
            }

            var currentBitmap = BitmapFactory.decodeFile(inputFile.absolutePath, decodeOptions)
                ?: throw FlutterError("DECODE_ERROR", "Failed to decode image: $resolvedPath", null)

            try {
                val orientedBitmap = applyExifOrientation(currentBitmap, orientation)
                if (orientedBitmap !== currentBitmap) {
                    currentBitmap.recycle()
                    currentBitmap = orientedBitmap
                }

                if (currentBitmap.width != targetWidth || currentBitmap.height != targetHeight) {
                    val scaledBitmap =
                        Bitmap.createScaledBitmap(currentBitmap, targetWidth, targetHeight, true)
                    if (scaledBitmap !== currentBitmap) {
                        currentBitmap.recycle()
                        currentBitmap = scaledBitmap
                    }
                }

                if (currentBitmap.hasAlpha()) {
                    val opaqueBitmap = Bitmap.createBitmap(
                        currentBitmap.width,
                        currentBitmap.height,
                        Bitmap.Config.ARGB_8888,
                    )
                    val canvas = Canvas(opaqueBitmap)
                    canvas.drawColor(Color.WHITE)
                    canvas.drawBitmap(currentBitmap, 0f, 0f, null)
                    currentBitmap.recycle()
                    currentBitmap = opaqueBitmap
                }

                val cacheRoot = applicationContext?.cacheDir ?: File(System.getProperty("java.io.tmpdir") ?: "/tmp")
                val outputDir = File(cacheRoot, "compression_gun").apply { mkdirs() }
                val outputFile = File(outputDir, "compressed_${UUID.randomUUID()}.jpg")

                FileOutputStream(outputFile).use { stream ->
                    val success = currentBitmap.compress(Bitmap.CompressFormat.JPEG, quality, stream)
                    if (!success) {
                        throw FlutterError(
                            "COMPRESSION_ERROR",
                            "Failed to encode JPEG for: $resolvedPath",
                            null,
                        )
                    }
                    stream.flush()
                }

                outputFile.absolutePath
            } finally {
                if (!currentBitmap.isRecycled) {
                    currentBitmap.recycle()
                }
            }
        }

    private fun resolveFilePath(path: String): String {
        if (path.startsWith("file://")) {
            return Uri.parse(path).path ?: path
        }
        return path
    }

    private fun readExifOrientation(path: String): Int =
        try {
            ExifInterface(path).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }

    private fun applyExifOrientation(bitmap: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.setRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> {
                matrix.setRotate(180f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.setRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.setRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.setRotate(-90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.setRotate(-90f)
            else -> return bitmap
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }

    internal companion object {
        fun isAxisSwappingOrientation(orientation: Int): Boolean =
            orientation == ExifInterface.ORIENTATION_ROTATE_90 ||
                orientation == ExifInterface.ORIENTATION_ROTATE_270 ||
                orientation == ExifInterface.ORIENTATION_TRANSPOSE ||
                orientation == ExifInterface.ORIENTATION_TRANSVERSE

        fun calculateTargetSize(
            srcWidth: Int,
            srcHeight: Int,
            maxWidth: Int?,
            maxHeight: Int?,
        ): Pair<Int, Int> {
            if (srcWidth <= 0 || srcHeight <= 0) {
                return Pair(srcWidth, srcHeight)
            }
            var scale = 1.0
            if (maxWidth != null && srcWidth > maxWidth) {
                scale = min(scale, maxWidth.toDouble() / srcWidth.toDouble())
            }
            if (maxHeight != null && srcHeight > maxHeight) {
                scale = min(scale, maxHeight.toDouble() / srcHeight.toDouble())
            }
            if (scale >= 1.0) {
                return Pair(srcWidth, srcHeight)
            }
            val targetWidth = (srcWidth * scale).roundToInt().coerceAtLeast(1)
            val targetHeight = (srcHeight * scale).roundToInt().coerceAtLeast(1)
            return Pair(targetWidth, targetHeight)
        }

        fun calculateInSampleSize(
            srcWidth: Int,
            srcHeight: Int,
            reqWidth: Int,
            reqHeight: Int,
        ): Int {
            var inSampleSize = 1
            if (srcHeight > reqHeight || srcWidth > reqWidth) {
                val halfHeight = srcHeight / 2
                val halfWidth = srcWidth / 2
                while (
                    halfHeight / inSampleSize >= reqHeight &&
                    halfWidth / inSampleSize >= reqWidth
                ) {
                    inSampleSize *= 2
                }
            }
            return inSampleSize
        }
    }
}

