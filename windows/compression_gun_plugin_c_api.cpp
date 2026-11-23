#include "include/compression_gun/compression_gun_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "compression_gun_plugin.h"

void CompressionGunPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  compression_gun::CompressionGunPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
