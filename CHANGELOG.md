## 0.0.1

* Initial release with native image compression support for Android, iOS, and macOS.
* Added `CompressionGun.compressImage` with configurable `quality`, `maxWidth`, and `maxHeight`.
* Preserves aspect ratio without upscaling, applies EXIF orientation, and flattens alpha to white for JPEG output.
