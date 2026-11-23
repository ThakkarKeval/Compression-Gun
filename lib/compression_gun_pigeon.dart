import 'package:flutter/foundation.dart';

import 'compression_gun_platform_interface.dart';
import 'src/messages.g.dart';

/// An implementation of [CompressionGunPlatform] that uses Pigeon, for
/// non-web platforms.
class PigeonCompressionGun extends CompressionGunPlatform {
  /// Creates a new plugin implementation instance.
  PigeonCompressionGun({@visibleForTesting CompressionGunPluginApi? api})
    : _hostApi = api ?? CompressionGunPluginApi();


  final CompressionGunPluginApi _hostApi;
  
  @override
    Future<String?> compressImage(CompressionConfig config) {
    return _hostApi.compressImage(config);
    }
}
