import 'package:flutter_test/flutter_test.dart';
import 'package:compression_gun/compression_gun.dart';
import 'package:compression_gun/compression_gun_pigeon.dart';
import 'package:compression_gun/compression_gun_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockCompressionGunPlatform
    with MockPlatformInterfaceMixin
    implements CompressionGunPlatform {
  @override
  Future<String?> getPlatformVersion() => Future.value('42');
}

void main() {
  final initialPlatform = CompressionGunPlatform.instance;

  test('PigeonCompressionGun is the default instance', () {
    expect(initialPlatform, isInstanceOf<PigeonCompressionGun>());
  });

  test('getPlatformVersion', () async {
    CompressionGun compressionGunPlugin = CompressionGun();
    MockCompressionGunPlatform fakePlatform = MockCompressionGunPlatform();
    CompressionGunPlatform.instance = fakePlatform;

    expect(await compressionGunPlugin.getPlatformVersion(), '42');
  });
}
