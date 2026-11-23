package com.cavernlabs.compression.gun.compression_gun

import io.flutter.embedding.engine.plugins.FlutterPlugin
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** CompressionGunPlugin */
class CompressionGunPlugin :
    FlutterPlugin,
    CompressionGunPluginApi {
    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        CompressionGunPluginApi.setUp(flutterPluginBinding.binaryMessenger, this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        CompressionGunPluginApi.setUp(binding.binaryMessenger, null)
    }

    override suspend fun compressImage(config: CompressionConfig): String? =
        withContext(Dispatchers.IO) {
            val inputPath = config.path
            val quality = config.quality

            // TODO: Perform actual Android bitmap compression / file processing here
            val outputPath = inputPath // replace with compressed output file path
            outputPath
        }
}

