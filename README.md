# compression_gun

A Flutter plugin for fast native image compression (Android, iOS, macOS) and iOS video compression (`AVFoundation` + `VideoToolbox`) powered by [Pigeon](https://pub.dev/packages/pigeon) with zero third-party native dependencies.

## Features

### Image Compression (Android, iOS, macOS)
- Native JPEG image compression off the main UI thread (Kotlin coroutines on Android, `ImageIO`/`CoreGraphics` on iOS & macOS).
- Configurable JPEG `quality` (`0` to `100`).
- Optional proportional downscaling with `maxWidth` and `maxHeight` (aspect-ratio preserved, never upscaled).
- Automatic EXIF orientation normalization and alpha-channel flattening onto a white background.
- Memory-safe subsampled decoding (`inSampleSize` on Android, thumbnail decoding via `ImageIO` on Apple platforms).

### Video Compression (iOS)
- Pure `AVFoundation` + `VideoToolbox` hardware H.264 pipeline with zero third-party dependencies (`AVFoundationFastCompressor`).
- Targets up to 720p (shorter side), 30 fps, and ~2.2 Mbps bitrate ceiling.
- GPU HDR-to-SDR (BT.709) conversion, 60 fps non-reference frame skipping on HDR, and automatic fallback composition.
- Bypasses already-small / target-bitrate videos and reverts to original if output grows larger (non-HDR).
- Supports progress callbacks (`onProgress`) and cancellation (`cancelVideoCompression`).

## Platform Support

| Platform | Image Compression | Video Compression |
| :--- | :---: | :---: |
| Android (API 24+) | ✅ | — |
| iOS (15.0+) | ✅ | ✅ |
| macOS (12.0+) | ✅ | — |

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
    VideoCompressionConfig(path: inputPath),
    onProgress: (progress) {
      print('Progress: ${progress.toStringAsFixed(0)}%');
    },
  );

  print('Output: ${result.outputPath} (${result.encoder})');
}
```
