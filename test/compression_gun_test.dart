import 'package:flutter_test/flutter_test.dart';
import 'package:compression_gun/compression_gun.dart';
import 'package:compression_gun/compression_gun_pigeon.dart';
import 'package:compression_gun/compression_gun_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockCompressionGunPlatform
    with MockPlatformInterfaceMixin
    implements CompressionGunPlatform {
  @override
  Future<String?> compressImage(CompressionConfig config) =>
      Future.value(config.path);
}

void main() {
  final initialPlatform = CompressionGunPlatform.instance;

  test('PigeonCompressionGun is the default instance', () {
    expect(initialPlatform, isInstanceOf<PigeonCompressionGun>());
  });

  test('compressImage returns compressed path', () async {
    final compressionGun = CompressionGun();
    final fakePlatform = MockCompressionGunPlatform();
    CompressionGunPlatform.instance = fakePlatform;

    final result = await compressionGun.compressImage(
      CompressionConfig(path: 'test.jpg', quality: 80),
    );
    expect(result, 'test.jpg');
  });
}
