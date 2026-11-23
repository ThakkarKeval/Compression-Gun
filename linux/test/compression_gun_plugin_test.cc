#include <flutter_linux/flutter_linux.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>

#include "include/compression_gun/compression_gun_plugin.h"
#include "compression_gun_plugin_private.h"

// This demonstrates a simple unit test of the C portion of this plugin's
// implementation.
//
// Once you have built the plugin's example app, you can run these tests
// from the command line. For instance, for an x64 debug build, run
// $ build/linux/x64/debug/plugins/compression_gun/compression_gun_test

namespace compression_gun {
namespace test {

TEST(CompressionGunPlugin, PluginCanBeRegistered) {
  // Test placeholder
  EXPECT_TRUE(true);
}

}  // namespace test
}  // namespace compression_gun
