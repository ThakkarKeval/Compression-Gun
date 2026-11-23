import 'package:flutter_test/flutter_test.dart';
import 'package:compression_gun/compression_gun.dart';
import 'package:compression_gun/compression_gun_pigeon.dart';
import 'package:compression_gun/compression_gun_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockCompressionGunPlatform
    with MockPlatformInterfaceMixin
    implements CompressionGunPlatform {}

void main() {
  final initialPlatform = CompressionGunPlatform.instance;

  test('PigeonCompressionGun is the default instance', () {
    expect(initialPlatform, isInstanceOf<PigeonCompressionGun>());
  });

  test('can instantiate CompressionGun', () {
    final compressionGun = CompressionGun();
    expect(compressionGun, isNotNull);
  });
}
