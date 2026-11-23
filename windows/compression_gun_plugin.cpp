#include "compression_gun_plugin.h"

// This must be included before many other Windows headers.
#include <windows.h>

#include <flutter/plugin_registrar_windows.h>

#include <memory>

#include "messages.g.h"

namespace compression_gun {

// static
void CompressionGunPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows *registrar) {
  auto plugin = std::make_unique<CompressionGunPlugin>();
  CompressionGunPluginApi::SetUp(registrar->messenger(), plugin.get());
  registrar->AddPlugin(std::move(plugin));
}

CompressionGunPlugin::CompressionGunPlugin() {}

CompressionGunPlugin::~CompressionGunPlugin() {}

}  // namespace compression_gun
