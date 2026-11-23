
import 'compression_gun_platform_interface.dart';

class CompressionGun {
  Future<String?> getPlatformVersion() {
    return CompressionGunPlatform.instance.getPlatformVersion();
  }
}
