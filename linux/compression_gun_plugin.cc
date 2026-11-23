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

gchar* compression_gun_plugin_get_platform_version() {
  struct utsname uname_data = {};
  uname(&uname_data);
  return g_strdup_printf("Linux %s", uname_data.version);
}

static CompressionGunCompressionGunPluginApiGetPlatformVersionResponse *handle_get_platform_version(gpointer user_data) {
  // The plugin instance is unused in this simple example, but more complex
  // plugins may have plugin state to access here.
  // CompressionGunPlugin* self = COMPRESSION_GUN_PLUGIN(user_data);

  g_autofree gchar *version = compression_gun_plugin_get_platform_version();
  return compression_gun_compression_gun_plugin_api_get_platform_version_response_new(version);
}

static void compression_gun_plugin_dispose(GObject* object) {
  G_OBJECT_CLASS(compression_gun_plugin_parent_class)->dispose(object);
}

static void compression_gun_plugin_class_init(CompressionGunPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = compression_gun_plugin_dispose;
}

static void compression_gun_plugin_init(CompressionGunPlugin* self) {}

void compression_gun_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  CompressionGunPlugin* plugin = COMPRESSION_GUN_PLUGIN(
      g_object_new(compression_gun_plugin_get_type(), nullptr));

  static CompressionGunCompressionGunPluginApiVTable api_vtable = {
    .get_platform_version = handle_get_platform_version
  };
  compression_gun_compression_gun_plugin_api_set_method_handlers(
    fl_plugin_registrar_get_messenger(registrar), nullptr,
    &api_vtable, g_object_ref(plugin), g_object_unref);

  g_object_unref(plugin);
}
