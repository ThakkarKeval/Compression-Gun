#include "include/compression_gun/compression_gun_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <sys/utsname.h>

#include <cstring>

#include "messages.g.h"
#include "compression_gun_plugin_private.h"

#define COMPRESSION_GUN_PLUGIN(obj) \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), compression_gun_plugin_get_type(), \
                              CompressionGunPlugin))

struct _CompressionGunPlugin {
  GObject parent_instance;
};

G_DEFINE_TYPE(CompressionGunPlugin, compression_gun_plugin, g_object_get_type())

static void handle_compress_image(
    CompressionGunCompressionConfig* config,
    CompressionGunCompressionGunPluginApiResponseHandle* response_handle,
    gpointer user_data) {
  const gchar* path = compression_gun_compression_config_get_path(config);
  compression_gun_compression_gun_plugin_api_respond_compress_image(response_handle, path);
}

static void handle_compress_video(
    CompressionGunVideoCompressionConfig* config,
    CompressionGunCompressionGunPluginApiResponseHandle* response_handle,
    gpointer user_data) {
  compression_gun_compression_gun_plugin_api_respond_error_compress_video(
      response_handle,
      "UNIMPLEMENTED",
      "Video compression is currently only supported on iOS.",
      nullptr);
}

static CompressionGunCompressionGunPluginApiCancelVideoCompressionResponse*
handle_cancel_video_compression(const gchar* task_id, gpointer user_data) {
  return compression_gun_compression_gun_plugin_api_cancel_video_compression_response_new_error(
      "UNIMPLEMENTED",
      "Video compression is currently only supported on iOS.",
      nullptr);
}

void compression_gun_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  CompressionGunPlugin* plugin = COMPRESSION_GUN_PLUGIN(
      g_object_new(compression_gun_plugin_get_type(), nullptr));

  static CompressionGunCompressionGunPluginApiVTable api_vtable = {
    .compress_image = handle_compress_image,
    .compress_video = handle_compress_video,
    .cancel_video_compression = handle_cancel_video_compression
  };
  compression_gun_compression_gun_plugin_api_set_method_handlers(
    fl_plugin_registrar_get_messenger(registrar), nullptr,
    &api_vtable, g_object_ref(plugin), g_object_unref);

  g_object_unref(plugin);
}
