package com.cavernlabs.compression.gun.compression_gun

import kotlin.test.Test
import kotlin.test.assertNotNull

internal class CompressionGunPluginTest {
    @Test
    fun pluginCanBeInstantiated() {
        val plugin = CompressionGunPlugin()
        assertNotNull(plugin)
    }
}
