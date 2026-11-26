import 'package:flutter_test/flutter_test.dart';
import 'package:linkhopp_example/main.dart';

void main() {
  testWidgets('without an API key the app shows the hint', (tester) async {
    await tester.pumpWidget(const ExampleApp());
    expect(find.textContaining('No API key'), findsOneWidget);
  });
}
