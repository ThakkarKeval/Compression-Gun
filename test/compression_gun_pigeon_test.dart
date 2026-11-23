import 'package:flutter_test/flutter_test.dart';
import 'package:compression_gun/compression_gun_pigeon.dart';
import 'package:compression_gun/src/messages.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('can instantiate PigeonCompressionGun with api', () {
    final api = CompressionGunPluginApi();
    final plugin = PigeonCompressionGun(api: api);
    expect(plugin, isNotNull);
  });
}
