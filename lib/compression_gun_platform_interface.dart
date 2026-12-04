import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'compression_gun_pigeon.dart';
import 'src/messages.g.dart';

/// The interface that implementations of `compression_gun` must implement.
abstract class CompressionGunPlatform extends PlatformInterface {
  /// Constructs a [CompressionGunPlatform].
  CompressionGunPlatform() : super(token: _token);

  static final Object _token = Object();

  static CompressionGunPlatform _instance = PigeonCompressionGun();

  /// The default instance of [CompressionGunPlatform] to use.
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

  /// Compresses an image based on [config] and returns the output file path.
  Future<String?> compressImage(CompressionConfig config) {
    throw UnimplementedError('compressImage() has not been implemented.');
  }

  /// Compresses a video based on [config] and returns compression metadata.
  Future<VideoCompressionResult> compressVideo(
    VideoCompressionConfig config, {
    void Function(double progress)? onProgress,
  }) {
    throw UnimplementedError('compressVideo() has not been implemented.');
  }

  /// Cancels an active video compression task identified by [taskId].
  Future<void> cancelVideoCompression(String taskId) {
    throw UnimplementedError(
      'cancelVideoCompression() has not been implemented.',
    );
  }
}
