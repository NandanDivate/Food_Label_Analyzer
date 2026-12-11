import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:food_label_analyzer/barcode_lookup.dart';
import 'package:food_label_analyzer/compare_screen.dart';
import 'package:food_label_analyzer/gemini_fallback.dart';
import 'package:food_label_analyzer/history_db.dart';
import 'package:food_label_analyzer/ingredient_analyzer.dart';
import 'package:food_label_analyzer/label_parser.dart';
import 'package:food_label_analyzer/login_screen.dart';
import 'package:food_label_analyzer/nutrition_rules.dart';

void main() {
  test('validateParsedLabel flags negative values', () {
    const label = ParsedLabel(
      protein: ParsedField(value: '-2', unit: 'g', source: 'Manual entry', isEdited: true),
    );
    final res = validateParsedLabel(label);
    expect(res.protein?.needsReview, isTrue);
    expect(res.protein?.reviewReason, ReviewReason.negativeValue);
  });

  test('validateParsedLabel flags 4/4/9 calorie mismatch and clears after fix', () {
    const bad = ParsedLabel(
      calories: ParsedField(value: '100', unit: 'kcal', source: 'Energy 100 kcal'),
      protein: ParsedField(value: '10', unit: 'g', source: 'Protein 10g'),
      carbohydrates: ParsedField(value: '50', unit: 'g', source: 'Carbs 50g'),
      fat: ParsedField(value: '20', unit: 'g', source: 'Fat 20g'),
    );
    final flagged = validateParsedLabel(bad);
    expect(flagged.calories?.needsReview, isTrue);
    expect(flagged.calories?.reviewReason, ReviewReason.caloriesMacroMismatch);

    // Fix calories to match 10*4 + 50*4 + 20*9 = 420 kcal
    const fixed = ParsedLabel(
      calories: ParsedField(
        value: '420',
        unit: 'kcal',
        source: 'Energy 100 kcal',
        isEdited: true,
      ),
      protein: ParsedField(value: '10', unit: 'g', source: 'Protein 10g'),
      carbohydrates: ParsedField(value: '50', unit: 'g', source: 'Carbs 50g'),
      fat: ParsedField(value: '20', unit: 'g', source: 'Fat 20g'),
    );
    final cleared = validateParsedLabel(fixed);
    expect(cleared.calories?.needsReview, isFalse);
  });

  test('ParsedLabel JSON round-trip preserves values, edits, and review flags', () {
    const original = ParsedLabel(
      calories: ParsedField(value: '450', unit: 'kcal', source: 'Energy 450 kcal'),
      protein: ParsedField(
        value: '120',
        unit: 'g',
        source: 'Protein 120 g',
        needsReview: true,
        reviewReason: ReviewReason.exceedsHundredGrams,
        reviewNote: 'Too high',
        isEdited: true,
      ),
    );
    final restored = ParsedLabel.fromJson(original.toJson());
    expect(restored.calories?.value, '450');
    expect(restored.protein?.value, '120');
    expect(restored.protein?.needsReview, isTrue);
    expect(restored.protein?.reviewReason, ReviewReason.exceedsHundredGrams);
    expect(restored.protein?.isEdited, isTrue);
    expect(restored.reviewCount, 1);
  });

  test('evaluateNutritionRules flags concerns, highlights positives, and skips needsReview', () {
    const label = ParsedLabel(
      sugars: ParsedField(value: '30', unit: 'g', source: 'Sugars 30g'),
      saturatedFat: ParsedField(value: '8', unit: 'g', source: 'Sat fat 8g'),
      sodium: ParsedField(value: '850', unit: 'mg', source: 'Sodium 850mg'),
      protein: ParsedField(value: '9', unit: 'g', source: 'Protein 9g'),
      fibre: ParsedField(
        value: '120',
        unit: 'g',
        source: 'Fibre 120g',
        needsReview: true,
        reviewReason: ReviewReason.exceedsHundredGrams,
      ),
    );
    final obs = evaluateNutritionRules(label);
    final titles = obs.map((o) => o.title).toList();
    expect(titles, containsAll([
      'High Total Sugars',
      'High Saturated Fat',
      'High Sodium',
      'Good Source of Protein',
    ]));
    expect(titles, isNot(contains('Good Source of Dietary Fibre')));
  });

  test('mergeAiFallback keeps deterministic fields, rejects bad guesses, flags AI fields', () {
    const existing = ParsedLabel(
      protein: ParsedField(value: '8.5', unit: 'g', source: 'Protein 8.5g'),
    );
    final res = mergeAiFallback(existing, {
      'protein': {'value': '99', 'unit': 'g', 'quote': 'Protein 99g'},
      'calories': {'value': '450', 'unit': 'kcal', 'quote': 'Energy 450 kcal'},
      'fat': {'value': 'about 10', 'unit': 'g', 'quote': 'Fat ~10g'},
      'sugars': {'value': '12', 'unit': 'g', 'quote': ''},
      'sodium': {'value': '0.4', 'unit': 'g', 'quote': 'Sodium 0.4 g'},
    });

    expect(res.merged.protein?.value, '8.5');
    expect(res.merged.protein?.needsReview, isFalse);
    expect(res.merged.calories?.value, '450');
    expect(res.merged.calories?.needsReview, isTrue);
    expect(res.merged.calories?.reviewReason, ReviewReason.aiFallback);
    expect(res.merged.fat, isNull);
    expect(res.merged.sugars, isNull);
    expect(res.merged.sodium?.value, '400');
    expect(res.merged.sodium?.unit, 'mg');
    expect(res.fieldsAdded, 2);
  });

  testWidgets('CompareScreen compares verified fields and marks unverified ones',
      (WidgetTester tester) async {
    final records = [
      ScanRecord(
        id: 1,
        productName: 'Oats Biscuit',
        createdAt: DateTime(2026, 12, 11),
        rawOcrText: '',
        parsed: const ParsedLabel(
          protein: ParsedField(value: '8', unit: 'g', source: 'Protein 8g'),
          sugars: ParsedField(value: '14', unit: 'g', source: 'Sugars 14g'),
        ),
      ),
      ScanRecord(
        id: 2,
        productName: 'Cream Biscuit',
        createdAt: DateTime(2026, 12, 11),
        rawOcrText: '',
        parsed: const ParsedLabel(
          protein: ParsedField(value: '5', unit: 'g', source: 'Protein 5g'),
          sugars: ParsedField(
            value: '25',
            unit: 'g',
            source: 'Sugars 25g',
            needsReview: true,
            reviewReason: ReviewReason.aiFallback,
          ),
        ),
      ),
    ];

    await tester.pumpWidget(MaterialApp(home: CompareScreen(records: records)));

    expect(find.text('Higher: Oats Biscuit'), findsOneWidget);
    expect(find.text('Lower: Oats Biscuit'), findsNothing);
    expect(find.text('needs review'), findsOneWidget);
  });

  test('analyzeIngredients highlights allergens and avoids millet/coconut false positives', () {
    const sample =
        'Ingredients: Refined Wheat Flour (Maida), Milk Solids, Soya Lecithin, '
        'Roasted Groundnuts, Millet, Coconut Oil.\nNutrition Information per 100g: Energy 450 kcal';
    final res = analyzeIngredients(sample);
    expect(res.foundExplicitHeader, isTrue);
    expect(res.ingredientText, isNot(contains('Energy 450 kcal')));
    final cats = res.allergens.map((a) => a.category).toList();
    expect(cats, containsAll(['Gluten / Wheat', 'Milk / Dairy', 'Soy', 'Peanuts']));
    expect(cats, isNot(contains('Tree Nuts')));
  });

  test('summarizeConsumption returns goodChoice, limitIntake, and needsReview accurately', () {
    const healthy = ParsedLabel(
      fat: ParsedField(value: '2.0', unit: 'g', source: 'Fat 2.0g'),
      saturatedFat: ParsedField(value: '0.5', unit: 'g', source: 'Sat 0.5g'),
      sugars: ParsedField(value: '3.0', unit: 'g', source: 'Sugars 3.0g'),
      sodium: ParsedField(value: '80', unit: 'mg', source: 'Sodium 80mg'),
      protein: ParsedField(value: '7.0', unit: 'g', source: 'Protein 7.0g'),
    );
    expect(summarizeConsumption(healthy).verdict, ConsumptionVerdict.goodChoice);

    const junk = ParsedLabel(
      sugars: ParsedField(value: '32', unit: 'g', source: 'Sugars 32g'),
      sodium: ParsedField(value: '750', unit: 'mg', source: 'Sodium 750mg'),
    );
    expect(summarizeConsumption(junk).verdict, ConsumptionVerdict.limitIntake);

    const flagged = ParsedLabel(
      sugars: ParsedField(
        value: '32',
        unit: 'g',
        source: 'Sugars 32g',
        needsReview: true,
        reviewReason: ReviewReason.aiFallback,
      ),
    );
    expect(summarizeConsumption(flagged).verdict, ConsumptionVerdict.needsReview);
  });

  testWidgets('LoginScreen renders Sign In, Create Account, and Guest demo option',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(home: LoginScreen(onAuthenticated: (_) {})),
    );
    expect(find.text('Local Demo Login (Offline)'), findsOneWidget);
    expect(find.text('Sign In'), findsNWidgets(2));
    expect(find.text('Create Account'), findsOneWidget);
    expect(find.text('Continue as Guest (Demo)'), findsOneWidget);
  });

  test('parseLabel extracts servingSize and scaleFieldForServing marks calculated', () {
    final parsed = parseLabel(const [
      LabelRow(text: 'Serving Size 30 g', y: 10),
      LabelRow(text: 'Energy 450 kcal', y: 30),
      LabelRow(text: 'Protein 8.0 g', y: 50),
    ]);
    expect(parsed.servingSize?.value, '30');
    expect(parsed.servingSize?.unit, 'g');

    final perServingCal = scaleFieldForServing(parsed.calories, parsed.servingSize);
    expect(perServingCal?.value, '135');
    expect(perServingCal?.unit, 'kcal');
    expect(perServingCal?.isCalculated, isTrue);

    final perServingPro = scaleFieldForServing(parsed.protein, parsed.servingSize);
    expect(perServingPro?.value, '2.4');
    expect(perServingPro?.isCalculated, isTrue);
  });

  test('parseOpenFoodFactsProduct maps explicit per-100g nutriments and sodium g->mg', () {
    final res = parseOpenFoodFactsProduct('8901058000085', {
      'product_name': 'Maggi Noodles',
      'serving_size': '70 g',
      'ingredients_text': 'Wheat flour, palm oil, salt',
      'nutriments': {
        'energy-kcal_100g': 427,
        'proteins_100g': 8.2,
        'fat_100g': 15.7,
        'carbohydrates_100g': 63.5,
        'sodium_100g': 1.03,
      },
    });
    expect(res.productName, 'Maggi Noodles');
    expect(res.parsed.servingSize?.value, '70');
    expect(res.parsed.calories?.value, '427');
    expect(res.parsed.sodium?.value, '1030');
    expect(res.parsed.sodium?.unit, 'mg');
    expect(res.ingredientsText, contains('Wheat flour'));
  });
}
