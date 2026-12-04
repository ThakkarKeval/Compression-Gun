# compression_gun

A Flutter plugin for fast native image compression (Android, iOS, macOS) and iOS video compression powered by [Pigeon](https://pub.dev/packages/pigeon).

## Features

### Image Compression (Android, iOS, macOS)
- Native JPEG image compression off the main UI thread (Kotlin coroutines on Android, `ImageIO`/`CoreGraphics` on iOS & macOS).
- Configurable JPEG `quality` (`0` to `100`).
- Optional proportional downscaling with `maxWidth` and `maxHeight` (aspect-ratio preserved, never upscaled).
- Automatic EXIF orientation normalization and alpha-channel flattening onto a white background.
- Memory-safe subsampled decoding (`inSampleSize` on Android, thumbnail decoding via `ImageIO` on Apple platforms).

### Video Compression (iOS)
Three selectable iOS video compression engines via `IosVideoCompressorEngine`:
- `IosVideoCompressorEngine.avFoundationFast`: Pure `AVFoundation` + `VideoToolbox` hardware H.264 pipeline with GPU HDR→SDR conversion, frame-rate capping (30 fps), non-reference frame skipping on 60 fps HDR, and zero third-party dependencies.
- `IosVideoCompressorEngine.ffmpegVideoToolbox`: FFmpegKit + `h264_videotoolbox` hardware encoder with GPU `scale_vt` / CPU `zscale` HDR→SDR fallback and ordered fallback attempts.
- `IosVideoCompressorEngine.ffmpegX264`: FFmpegKit + `libx264` software encoder (CRF 23/26, capped bitrate) requiring a GPL `ffmpeg-kit` build (`ffmpeg-kit-ios-min-gpl` or equivalent).

Includes progress callbacks (`onProgress`), task cancellation (`cancelVideoCompression`), bypass for already small/target-bitrate videos, and automatic revert if the output grows larger than the source (non-HDR).

## Platform Support

| Platform | Image Compression | Video Compression |
| :--- | :---: | :---: |
| Android (API 24+) | ✅ | — |
| iOS (15.0+) | ✅ | ✅ |
| macOS (12.0+) | ✅ | — |

## iOS `ffmpegkit` Dependency Note

`ios/compression_gun.podspec` declares `s.dependency 'ffmpeg-kit-ios-min-gpl'` for the two FFmpeg-based engines. Because upstream `arthenica/ffmpeg-kit` prebuilt binaries were retired in 2025, CocoaPods users may need to point `ffmpeg-kit-ios-min-gpl` to a mirror or local `.podspec` in their app's `Podfile`. When `ffmpegkit` is not linked (for example in SwiftPM builds without an `ffmpegkit` package), `IosVideoCompressorEngine.avFoundationFast` continues to work normally, and selecting an FFmpeg engine throws `PlatformException(code: 'FFMPEG_KIT_UNAVAILABLE')`.

## Usage

### Image Compression

```dart
import 'package:compression_gun/compression_gun.dart';

Future<void> compressImageExample(String inputPath) async {
  final compressionGun = CompressionGun();

  final compressedPath = await compressionGun.compressImage(
    CompressionConfig(
      path: inputPath,
      quality: 75,
      maxWidth: 1280,
      maxHeight: 1280,
    ),
  );

  if (compressedPath != null) {
    print('Compressed image saved at: $compressedPath');
  }
}
```

### Video Compression (iOS)

```dart
import 'package:compression_gun/compression_gun.dart';

Future<void> compressVideoExample(String inputPath) async {
  final compressionGun = CompressionGun();

  final result = await compressionGun.compressVideo(
    VideoCompressionConfig(
      path: inputPath,
      engine: IosVideoCompressorEngine.avFoundationFast,
    ),
    onProgress: (progress) {
      print('Progress: ${progress.toStringAsFixed(0)}%');
    },
  );

  print('Output: ${result.outputPath} (${result.encoder})');
}
```
