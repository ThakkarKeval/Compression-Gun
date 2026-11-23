import 'package:compression_gun/compression_gun_platform_interface.dart';
import 'package:compression_gun/src/messages.g.dart';

export 'src/messages.g.dart' show CompressionConfig;

class CompressionGun {
  Future<String?> compressImage(CompressionConfig config) {
    return CompressionGunPlatform.instance.compressImage(config);
  }
}
