// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/barcode_lookup.dart
//
// PURPOSE:
//   Stretch feature: Open Food Facts barcode lookup paired with ML Kit
//   on-device barcode scanning. Imports only explicit per-100 g values
//   returned by Open Food Facts (no guessing) and runs validateParsedLabel().
// ─────────────────────────────────────────────────────────────────────────────

import 'dart:convert';
import 'dart:io';

import 'label_parser.dart';

class BarcodeProductResult {
  final String barcode;
  final String productName;
  final ParsedLabel parsed;
  final String rawSummary;
  final String? ingredientsText;

  const BarcodeProductResult({
    required this.barcode,
    required this.productName,
    required this.parsed,
    required this.rawSummary,
    this.ingredientsText,
  });
}

/// Fetches nutrition facts for [barcode] from Open Food Facts API v2.
Future<BarcodeProductResult> lookupOpenFoodFacts(String barcode) async {
  final cleanCode = barcode.trim();
  if (cleanCode.isEmpty) {
    throw Exception('Barcode cannot be empty.');
  }

  final uri = Uri.parse(
    'https://world.openfoodfacts.org/api/v2/product/$cleanCode.json'
    '?fields=product_name,serving_size,ingredients_text,nutriments',
  );

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.getUrl(uri);
    req.headers.set('User-Agent', 'FoodLabelAnalyzer-MiniProject/1.0 (Android)');
    final res = await req.close().timeout(const Duration(seconds: 20));
    final body = await res.transform(utf8.decoder).join();

    if (res.statusCode == 404) {
      throw Exception('Product not found in Open Food Facts for barcode $cleanCode.');
    }
    if (res.statusCode != 200) {
      throw Exception('Open Food Facts lookup failed (HTTP ${res.statusCode}).');
    }

    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final status = decoded['status'] as int? ?? 0;
    final product = decoded['product'];
    if (status != 1 || product is! Map<String, dynamic>) {
      throw Exception('Product not found in Open Food Facts for barcode $cleanCode.');
    }

    return parseOpenFoodFactsProduct(cleanCode, product);
  } finally {
    client.close(force: true);
  }
}

/// Parses an Open Food Facts `product` JSON object into a [BarcodeProductResult].
BarcodeProductResult parseOpenFoodFactsProduct(
  String barcode,
  Map<String, dynamic> product,
) {
  final String name =
      (product['product_name'] as String? ?? '').trim().isNotEmpty
          ? (product['product_name'] as String).trim()
          : 'Barcode $barcode';

  final nutriments =
      (product['nutriments'] as Map<String, dynamic>?) ?? const {};
  final String src = 'Open Food Facts (#$barcode)';

  String formatNum(num v) {
    final d = v.toDouble();
    if (d == d.roundToDouble()) return d.toInt().toString();
    return d < 10
        ? d.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')
        : d.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  }

  ParsedField? numField(String key, String unit, {double scale = 1.0}) {
    final raw = nutriments[key];
    num? val;
    if (raw is num) {
      val = raw;
    } else if (raw is String) {
      val = num.tryParse(raw.trim());
    }
    if (val == null) return null;
    return ParsedField(
      value: formatNum(val * scale),
      unit: unit,
      source: src,
    );
  }

  ParsedField? servingField;
  final rawServing = (product['serving_size'] as String? ?? '').trim();
  if (rawServing.isNotEmpty) {
    final m = RegExp(
      r'(?<num>\d+(?:\.\d+)?)\s*(?<unit>g|ml)\b',
      caseSensitive: false,
    ).firstMatch(rawServing);
    if (m != null) {
      servingField = ParsedField(
        value: m.namedGroup('num')!,
        unit: m.namedGroup('unit')!.toLowerCase(),
        source: '$src ($rawServing)',
      );
    }
  }

  final rawParsed = ParsedLabel(
    servingSize: servingField,
    calories: numField('energy-kcal_100g', 'kcal'),
    protein: numField('proteins_100g', 'g'),
    fat: numField('fat_100g', 'g'),
    saturatedFat: numField('saturated-fat_100g', 'g'),
    transFat: numField('trans-fat_100g', 'g'),
    carbohydrates: numField('carbohydrates_100g', 'g'),
    sugars: numField('sugars_100g', 'g'),
    fibre: numField('fiber_100g', 'g'),
    sodium: numField('sodium_100g', 'mg', scale: 1000.0),
  );

  final String? ingredientsText =
      (product['ingredients_text'] as String?)?.trim();
  final String rawSummary = [
    'Barcode: $barcode',
    'Product: $name',
    if (rawServing.isNotEmpty) 'Serving Size: $rawServing',
    if (ingredientsText != null && ingredientsText.isNotEmpty)
      'Ingredients: $ingredientsText',
  ].join('\n');

  return BarcodeProductResult(
    barcode: barcode,
    productName: name,
    parsed: validateParsedLabel(rawParsed),
    rawSummary: rawSummary,
    ingredientsText: ingredientsText,
  );
}
