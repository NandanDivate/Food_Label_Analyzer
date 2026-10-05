import 'package:flutter_test/flutter_test.dart';
import 'package:food_label_analyzer/main.dart';

void main() {
  testWidgets('App renders Home Screen with Scan Label button', (WidgetTester tester) async {
    await tester.pumpWidget(const FoodLabelAnalyzerApp());

    // Verify app title and Scan Label button are present
    expect(find.text('Food Label Analyzer'), findsWidgets);
    expect(find.text('Scan Label'), findsOneWidget);
  });
}
