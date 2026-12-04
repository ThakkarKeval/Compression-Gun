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

void CompressionGunPlugin::CompressImage(
    const CompressionConfig& config,
    std::function<void(ErrorOr<std::optional<std::string>> reply)> result) {
  result(config.path());
}

void CompressionGunPlugin::CompressVideo(
    const VideoCompressionConfig& config,
    std::function<void(ErrorOr<VideoCompressionResult> reply)> result) {
  result(FlutterError("UNIMPLEMENTED", "Video compression is currently only supported on iOS."));
}

std::optional<FlutterError> CompressionGunPlugin::CancelVideoCompression(
    const std::string& task_id) {
  return FlutterError("UNIMPLEMENTED", "Video compression is currently only supported on iOS.");
}

}  // namespace compression_gun
