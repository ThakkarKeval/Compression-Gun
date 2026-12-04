import 'package:flutter_test/flutter_test.dart';

import 'package:compression_gun_example/main.dart';

void main() {
  testWidgets('Verify example widget renders', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());

    expect(find.text('Compression Gun Example'), findsOneWidget);
    expect(find.text('Generate & Compress Sample Image'), findsOneWidget);
  });
}
