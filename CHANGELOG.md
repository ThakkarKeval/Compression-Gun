## 0.0.1

* Initial release with native image compression support for Android, iOS, and macOS (`CompressionGun.compressImage`).
* Preserves aspect ratio without upscaling, applies EXIF orientation, and flattens alpha to white for JPEG output.
* Added iOS video compression (`CompressionGun.compressVideo` & `CompressionGun.cancelVideoCompression`) using `AVFoundation` and `VideoToolbox` with GPU HDR-to-SDR conversion, 30 fps frame limiting, progress callbacks, and zero third-party dependencies.
