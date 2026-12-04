import 'package:pigeon/pigeon.dart';

// This file is where you define the interface between Dart code and host
// platform code. After editing this file, run
//   dart run pigeon --input pigeon/messages.dart
// to re-generate all of the output files.
//
// If you add new platforms to your plugin, add the corresponding output
// options in the PigeonOptions below.
//
// To learn more about Pigeon, see https://pub.dev/packages/pigeon.

@ConfigurePigeon(
  PigeonOptions(
    dartPackageName: 'compression_gun',
    dartOut: 'lib/src/messages.g.dart',
    cppHeaderOut: 'windows/messages.g.h',
    cppSourceOut: 'windows/messages.g.cpp',
    cppOptions: CppOptions(namespace: 'compression_gun'),
    gobjectHeaderOut: 'linux/messages.g.h',
    gobjectSourceOut: 'linux/messages.g.cc',
    kotlinOut: 'android/src/main/kotlin/com/cavernlabs/compression/gun/compression_gun/Messages.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.cavernlabs.compression.gun.compression_gun',
    ),
    swiftOut: [
      'ios/compression_gun/Sources/compression_gun/Messages.g.swift',
      'macos/compression_gun/Sources/compression_gun/Messages.g.swift',
    ],
  ),
)
class CompressionConfig {
  String path;
  int quality;
  int? maxWidth;
  int? maxHeight;

  CompressionConfig({
    required this.path,
    required this.quality,
    this.maxWidth,
    this.maxHeight,
  });
}

class VideoCompressionConfig {
  String path;
  String? outputPath;
  String? taskId;

  VideoCompressionConfig({
    required this.path,
    this.outputPath,
    this.taskId,
  });
}

class VideoCompressionResult {
  String outputPath;
  String encoder;
  double durationSeconds;
  bool usedOriginal;

  VideoCompressionResult({
    required this.outputPath,
    required this.encoder,
    required this.durationSeconds,
    required this.usedOriginal,
  });
}

@HostApi()
abstract class CompressionGunPluginApi {
  @async
  String? compressImage(CompressionConfig config);

  @async
  VideoCompressionResult compressVideo(VideoCompressionConfig config);

  void cancelVideoCompression(String taskId);
}

@FlutterApi()
abstract class CompressionGunFlutterApi {
  void onVideoProgress(String taskId, double progress);
}
