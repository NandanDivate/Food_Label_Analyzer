import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:food_label_analyzer/main.dart';
import 'package:food_label_analyzer/theme.dart';

void main() {
  testWidgets('App launches on local demo LoginScreen in dark mode',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const FoodLabelAnalyzerApp(themeMode: ThemeMode.dark),
    );
    await tester.pumpAndSettle();

    expect(find.text('Food Label Analyzer'), findsOneWidget);
    expect(find.text('Local Demo Login (Offline)'), findsOneWidget);
    expect(find.text('Continue as Guest (Demo)'), findsOneWidget);
  });

  testWidgets('HomeScreen renders Scan hero card and History bottom nav',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: ThemeMode.dark,
        home: const MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(1.6)),
          child: HomeScreen(username: 'Guest'),
        ),
      ),
    );

    expect(find.text('Scan a Food Label'), findsOneWidget);
    expect(find.text('Scan'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);

    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.text('No Saved Scans Yet'), findsOneWidget);
  });
}
