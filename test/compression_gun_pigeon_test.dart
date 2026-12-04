import 'package:compression_gun/compression_gun_pigeon.dart';
import 'package:compression_gun/src/messages.g.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PigeonCompressionGun forwards compressImage to host api', () async {
    final api = _FakeCompressionGunPluginApi();
    final plugin = PigeonCompressionGun(api: api);

    final result = await plugin.compressImage(
      CompressionConfig(path: '/tmp/input.png', quality: 75, maxWidth: 800),
    );

    expect(result, '/tmp/output.jpg');
    expect(api.receivedConfig?.path, '/tmp/input.png');
    expect(api.receivedConfig?.quality, 75);
    expect(api.receivedConfig?.maxWidth, 800);
  });

  test('PigeonCompressionGun forwards compressVideo and routes progress', () async {
    final api = _FakeCompressionGunPluginApi();
    final plugin = PigeonCompressionGun(api: api);
    final progressValues = <double>[];

    api.onCompressVideoInvoked = (config) async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final encoded = CompressionGunFlutterApi.pigeonChannelCodec.encodeMessage(
        <Object?>[config.taskId!, 42.0],
      );
      await messenger.handlePlatformMessage(
        'dev.flutter.pigeon.compression_gun.CompressionGunFlutterApi.onVideoProgress',
        encoded,
        (_) {},
      );
    };

    final result = await plugin.compressVideo(
      VideoCompressionConfig(
        path: '/tmp/input.mp4',
        engine: IosVideoCompressorEngine.ffmpegX264,
      ),
      onProgress: progressValues.add,
    );

    expect(result.outputPath, '/tmp/output.mp4');
    expect(result.encoder, 'x264');
    expect(api.receivedVideoConfig?.path, '/tmp/input.mp4');
    expect(api.receivedVideoConfig?.engine, IosVideoCompressorEngine.ffmpegX264);
    expect(api.receivedVideoConfig?.taskId, isNotNull);
    expect(progressValues, [42.0]);
  });

  test('PigeonCompressionGun forwards cancelVideoCompression to host api', () async {
    final api = _FakeCompressionGunPluginApi();
    final plugin = PigeonCompressionGun(api: api);

    await plugin.cancelVideoCompression('task-abc');
    expect(api.cancelledTaskId, 'task-abc');
  });
}

class _FakeCompressionGunPluginApi implements CompressionGunPluginApi {
  CompressionConfig? receivedConfig;
  VideoCompressionConfig? receivedVideoConfig;
  String? cancelledTaskId;
  Future<void> Function(VideoCompressionConfig config)? onCompressVideoInvoked;

  @override
  Future<String?> compressImage(CompressionConfig config) async {
    receivedConfig = config;
    return '/tmp/output.jpg';
  }

  @override
  Future<VideoCompressionResult> compressVideo(VideoCompressionConfig config) async {
    receivedVideoConfig = config;
    if (onCompressVideoInvoked != null) {
      await onCompressVideoInvoked!(config);
    }
    return VideoCompressionResult(
      outputPath: config.outputPath ?? '/tmp/output.mp4',
      encoder: 'x264',
      bitrate: 2000000,
      durationSeconds: 0.5,
      usedOriginal: false,
    );
  }

  @override
  Future<void> cancelVideoCompression(String taskId) async {
    cancelledTaskId = taskId;
  }

  @override
  // ignore: non_constant_identifier_names
  BinaryMessenger? get pigeonVar_binaryMessenger => null;

  @override
  // ignore: non_constant_identifier_names
  String get pigeonVar_messageChannelSuffix => '';
}
