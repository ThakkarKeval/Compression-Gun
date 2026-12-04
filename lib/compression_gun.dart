import 'package:compression_gun/compression_gun_platform_interface.dart';
import 'package:compression_gun/src/messages.g.dart';

export 'src/messages.g.dart'
    show
        CompressionConfig,
        IosVideoCompressorEngine,
        VideoCompressionConfig,
        VideoCompressionResult;

/// Entry point for compressing images and videos natively via platform channels.
class CompressionGun {
  /// Compresses the image described by [config] and returns the output file path.
  ///
  /// Throws an [ArgumentError] or [RangeError] if [config.path] is empty,
  /// [config.quality] is outside `0..100`, or [config.maxWidth] /
  /// [config.maxHeight] are non-positive.
  Future<String?> compressImage(CompressionConfig config) {
    if (config.path.trim().isEmpty) {
      throw ArgumentError.value(
        config.path,
        'config.path',
        'Input image path must not be empty.',
      );
    }
    if (config.quality < 0 || config.quality > 100) {
      throw RangeError.range(config.quality, 0, 100, 'config.quality');
    }
    if (config.maxWidth != null && config.maxWidth! <= 0) {
      throw ArgumentError.value(
        config.maxWidth,
        'config.maxWidth',
        'maxWidth must be positive.',
      );
    }
    if (config.maxHeight != null && config.maxHeight! <= 0) {
      throw ArgumentError.value(
        config.maxHeight,
        'config.maxHeight',
        'maxHeight must be positive.',
      );
    }
    return CompressionGunPlatform.instance.compressImage(config);
  }

  /// Compresses the video described by [config] and returns compression details.
  ///
  /// On iOS, [config.engine] selects between [IosVideoCompressorEngine.avFoundationFast],
  /// [IosVideoCompressorEngine.ffmpegVideoToolbox], and
  /// [IosVideoCompressorEngine.ffmpegX264].
  ///
  /// Throws an [ArgumentError] if [config.path] is empty or [config.outputPath]
  /// is provided as an empty string.
  Future<VideoCompressionResult> compressVideo(
    VideoCompressionConfig config, {
    void Function(double progress)? onProgress,
  }) {
    if (config.path.trim().isEmpty) {
      throw ArgumentError.value(
        config.path,
        'config.path',
        'Input video path must not be empty.',
      );
    }
    if (config.outputPath != null && config.outputPath!.trim().isEmpty) {
      throw ArgumentError.value(
        config.outputPath,
        'config.outputPath',
        'outputPath must not be empty when provided.',
      );
    }
    return CompressionGunPlatform.instance.compressVideo(
      config,
      onProgress: onProgress,
    );
  }

  /// Requests cancellation of an in-flight video compression task.
  Future<void> cancelVideoCompression(String taskId) {
    if (taskId.trim().isEmpty) {
      throw ArgumentError.value(
        taskId,
        'taskId',
        'taskId must not be empty.',
      );
    }
    return CompressionGunPlatform.instance.cancelVideoCompression(taskId);
  }
}
