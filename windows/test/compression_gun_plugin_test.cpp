#include <gtest/gtest.h>
#include <windows.h>

#include <memory>
#include <string>
#include <variant>

#include "messages.g.h"
#include "compression_gun_plugin.h"

// This demonstrates a simple unit test of the C++ portion of this plugin's
// implementation.
//
// Once you have built the plugin's example app, you can run these tests
// from the command line. For instance, for an x64 debug build, run:
// $ build\windows\x64\plugins\compression_gun/Debug\compression_gun_test.exe

namespace compression_gun {
namespace test {

TEST(CompressionGunPlugin, PluginCanBeInstantiated) {
  CompressionGunPlugin plugin;
  EXPECT_TRUE(true);
}

}  // namespace test
}  // namespace compression_gun
