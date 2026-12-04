package com.cavernlabs.compression.gun.compression_gun

import android.media.ExifInterface
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

internal class CompressionGunPluginTest {
    @Test
    fun pluginCanBeInstantiated() {
        val plugin = CompressionGunPlugin()
        assertNotNull(plugin)
    }

    @Test
    fun calculateTargetSize_preservesAspectRatioWithoutUpscaling() {
        assertEquals(Pair(800, 400), CompressionGunPlugin.calculateTargetSize(2000, 1000, 800, 600))
        assertEquals(Pair(400, 400), CompressionGunPlugin.calculateTargetSize(1000, 1000, 800, 400))
        assertEquals(Pair(500, 300), CompressionGunPlugin.calculateTargetSize(500, 300, 1000, 1000))
        assertEquals(Pair(500, 300), CompressionGunPlugin.calculateTargetSize(500, 300, null, null))
    }

    @Test
    fun calculateInSampleSize_returnsExpectedPowerOfTwo() {
        assertEquals(1, CompressionGunPlugin.calculateInSampleSize(800, 600, 800, 600))
        assertEquals(2, CompressionGunPlugin.calculateInSampleSize(2000, 1500, 800, 600))
        assertEquals(4, CompressionGunPlugin.calculateInSampleSize(3200, 2400, 800, 600))
    }

    @Test
    fun isAxisSwappingOrientation_identifiesRotatedOrientations() {
        assertTrue(CompressionGunPlugin.isAxisSwappingOrientation(ExifInterface.ORIENTATION_ROTATE_90))
        assertTrue(CompressionGunPlugin.isAxisSwappingOrientation(ExifInterface.ORIENTATION_ROTATE_270))
        assertFalse(CompressionGunPlugin.isAxisSwappingOrientation(ExifInterface.ORIENTATION_NORMAL))
        assertFalse(CompressionGunPlugin.isAxisSwappingOrientation(ExifInterface.ORIENTATION_ROTATE_180))
    }

    @Test
    fun compressImage_throwsForInvalidArgumentsAndMissingFiles() = runBlocking {
        val plugin = CompressionGunPlugin()

        val emptyPathError = assertFailsWith<FlutterError> {
            plugin.compressImage(CompressionConfig(path = "  ", quality = 80))
        }
        assertEquals("INVALID_ARGUMENT", emptyPathError.code)

        val qualityError = assertFailsWith<FlutterError> {
            plugin.compressImage(CompressionConfig(path = "/tmp/nonexistent.jpg", quality = 150))
        }
        assertEquals("INVALID_ARGUMENT", qualityError.code)

        val missingFileError = assertFailsWith<FlutterError> {
            plugin.compressImage(CompressionConfig(path = "/tmp/definitely_missing_12345.jpg", quality = 80))
        }
        assertEquals("FILE_NOT_FOUND", missingFileError.code)
        Unit
    }
}
