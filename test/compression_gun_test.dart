import 'package:compression_gun/compression_gun.dart';
import 'package:compression_gun/compression_gun_pigeon.dart';
import 'package:compression_gun/compression_gun_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockCompressionGunPlatform
    with MockPlatformInterfaceMixin
    implements CompressionGunPlatform {
  CompressionConfig? lastConfig;
  VideoCompressionConfig? lastVideoConfig;
  void Function(double progress)? lastOnProgress;
  String? lastCancelledTaskId;

  @override
  Future<String?> compressImage(CompressionConfig config) {
    lastConfig = config;
    return Future.value('/tmp/compressed_${config.path}');
  }

  @override
  Future<VideoCompressionResult> compressVideo(
    VideoCompressionConfig config, {
    void Function(double progress)? onProgress,
  }) async {
    lastVideoConfig = config;
    lastOnProgress = onProgress;
    onProgress?.call(50);
    onProgress?.call(100);
    return VideoCompressionResult(
      outputPath: config.outputPath ?? '/tmp/compressed_${config.path}',
      encoder: config.engine.name,
      bitrate: 1800000,
      durationSeconds: 1.2,
      usedOriginal: false,
    );
  }

  @override
  Future<void> cancelVideoCompression(String taskId) async {
    lastCancelledTaskId = taskId;
  }
}

void main() {
  final initialPlatform = CompressionGunPlatform.instance;

  tearDown(() {
    CompressionGunPlatform.instance = initialPlatform;
  });

  test('PigeonCompressionGun is the default instance', () {
    expect(initialPlatform, isInstanceOf<PigeonCompressionGun>());
  });

  test('compressImage delegates to platform and returns compressed path', () async {
    final compressionGun = CompressionGun();
    final fakePlatform = MockCompressionGunPlatform();
    CompressionGunPlatform.instance = fakePlatform;

    final config = CompressionConfig(
      path: 'test.jpg',
      quality: 80,
      maxWidth: 1080,
      maxHeight: 1080,
    );
    final result = await compressionGun.compressImage(config);

    expect(result, '/tmp/compressed_test.jpg');
    expect(fakePlatform.lastConfig?.quality, 80);
    expect(fakePlatform.lastConfig?.maxWidth, 1080);
    expect(fakePlatform.lastConfig?.maxHeight, 1080);
  });

  test('compressImage validates arguments', () {
    final compressionGun = CompressionGun();

    expect(
      () => compressionGun.compressImage(CompressionConfig(path: ' ', quality: 80)),
      throwsArgumentError,
    );
    expect(
      () => compressionGun.compressImage(CompressionConfig(path: 'test.jpg', quality: -1)),
      throwsRangeError,
    );
    expect(
      () => compressionGun.compressImage(CompressionConfig(path: 'test.jpg', quality: 101)),
      throwsRangeError,
    );
    expect(
      () => compressionGun.compressImage(
        CompressionConfig(path: 'test.jpg', quality: 80, maxWidth: 0),
      ),
      throwsArgumentError,
    );
    expect(
      () => compressionGun.compressImage(
        CompressionConfig(path: 'test.jpg', quality: 80, maxHeight: -10),
      ),
      throwsArgumentError,
    );
  });

  test('compressVideo delegates to platform with engine and progress', () async {
    final compressionGun = CompressionGun();
    final fakePlatform = MockCompressionGunPlatform();
    CompressionGunPlatform.instance = fakePlatform;
    final progressEvents = <double>[];

    final result = await compressionGun.compressVideo(
      VideoCompressionConfig(
        path: 'sample.mp4',
        outputPath: '/tmp/out.mp4',
        engine: IosVideoCompressorEngine.ffmpegVideoToolbox,
      ),
      onProgress: progressEvents.add,
    );

    expect(result.outputPath, '/tmp/out.mp4');
    expect(result.encoder, 'ffmpegVideoToolbox');
    expect(fakePlatform.lastVideoConfig?.engine, IosVideoCompressorEngine.ffmpegVideoToolbox);
    expect(progressEvents, [50.0, 100.0]);
  });

  test('compressVideo and cancelVideoCompression validate arguments', () {
    final compressionGun = CompressionGun();

    expect(
      () => compressionGun.compressVideo(
        VideoCompressionConfig(
          path: ' ',
          engine: IosVideoCompressorEngine.avFoundationFast,
        ),
      ),
      throwsArgumentError,
    );
    expect(
      () => compressionGun.compressVideo(
        VideoCompressionConfig(
          path: 'video.mp4',
          outputPath: '  ',
          engine: IosVideoCompressorEngine.avFoundationFast,
        ),
      ),
      throwsArgumentError,
    );
    expect(
      () => compressionGun.cancelVideoCompression(' '),
      throwsArgumentError,
    );
  });

  test('cancelVideoCompression delegates to platform', () async {
    final compressionGun = CompressionGun();
    final fakePlatform = MockCompressionGunPlatform();
    CompressionGunPlatform.instance = fakePlatform;

    await compressionGun.cancelVideoCompression('task-123');
    expect(fakePlatform.lastCancelledTaskId, 'task-123');
  });
}
