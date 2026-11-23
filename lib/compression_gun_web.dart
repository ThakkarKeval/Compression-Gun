import 'package:flutter_web_plugins/flutter_web_plugins.dart';

import 'compression_gun_platform_interface.dart';

/// A web implementation of the CompressionGunPlatform of the CompressionGun plugin.
class CompressionGunWeb extends CompressionGunPlatform {
  /// Constructs a CompressionGunWeb
  CompressionGunWeb();

  static void registerWith(Registrar registrar) {
    CompressionGunPlatform.instance = CompressionGunWeb();
  }
}
