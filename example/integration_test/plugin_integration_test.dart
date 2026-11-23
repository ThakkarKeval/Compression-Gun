import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:compression_gun/compression_gun.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('instantiate plugin test', (WidgetTester tester) async {
    final plugin = CompressionGun();
    expect(plugin, isNotNull);
  });
}
