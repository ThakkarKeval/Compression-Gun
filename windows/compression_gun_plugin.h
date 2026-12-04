#ifndef FLUTTER_PLUGIN_COMPRESSION_GUN_PLUGIN_H_
#define FLUTTER_PLUGIN_COMPRESSION_GUN_PLUGIN_H_

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <memory>

#include "messages.g.h"

namespace compression_gun {

class CompressionGunPlugin : public flutter::Plugin, public CompressionGunPluginApi {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows *registrar);

  CompressionGunPlugin();

  virtual ~CompressionGunPlugin();

  // Disallow copy and assign.
  CompressionGunPlugin(const CompressionGunPlugin&) = delete;
  CompressionGunPlugin& operator=(const CompressionGunPlugin&) = delete;

  void CompressImage(
      const CompressionConfig& config,
      std::function<void(ErrorOr<std::optional<std::string>> reply)> result)
      override;

  void CompressVideo(
      const VideoCompressionConfig& config,
      std::function<void(ErrorOr<VideoCompressionResult> reply)> result)
      override;

  std::optional<FlutterError> CancelVideoCompression(
      const std::string& task_id) override;
};

}  // namespace compression_gun

#endif  // FLUTTER_PLUGIN_COMPRESSION_GUN_PLUGIN_H_
