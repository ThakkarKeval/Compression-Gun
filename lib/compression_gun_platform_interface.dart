import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'compression_gun_pigeon.dart';
import 'src/messages.g.dart';

abstract class CompressionGunPlatform extends PlatformInterface {
  /// Constructs a CompressionGunPlatform.
  CompressionGunPlatform() : super(token: _token);

  static final Object _token = Object();

  static CompressionGunPlatform _instance = PigeonCompressionGun();

  /// The instance of [CompressionGunPlatform] to use.
  ///
  /// Defaults to [PigeonCompressionGun].
  static CompressionGunPlatform get instance => _instance;

  /// Platform-specific implementations should set this with their own
  /// platform-specific class that extends [CompressionGunPlatform] when
  /// they register themselves.
  static set instance(CompressionGunPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<String?> compressImage(CompressionConfig config) {
    throw UnimplementedError('compressImage() has not been implemented yet');
  }
}
