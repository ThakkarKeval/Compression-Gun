package com.cavernlabs.compression.gun.compression_gun

import io.flutter.embedding.engine.plugins.FlutterPlugin

/** CompressionGunPlugin */
class CompressionGunPlugin :
    FlutterPlugin,
    CompressionGunPluginApi {
    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        CompressionGunPluginApi.setUp(flutterPluginBinding.binaryMessenger, this)
    }

    override fun getPlatformVersion(): String = "Android ${android.os.Build.VERSION.RELEASE}"

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        CompressionGunPluginApi.setUp(binding.binaryMessenger, null)
    }
}
