// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/label_parser.dart
//
// PURPOSE:
//   Row rebuilding from word-level OCR bounding boxes and deterministic
//   label-first parsing for food nutrition facts.
//
//   1. ROW REBUILDING (rebuildRows)
//      - Takes word-level TextElements from ML Kit.
//      - Computes center-y for each element: (box.top + box.bottom) / 2.
//      - Places element in an existing row only if its center-y is within
//        0.5 × median element height of that row.
//      - Otherwise starts a new row.
//      - Sorts elements in each row horizontally by x (box.left).
//      - Sorts rebuilt rows vertically by y (top to bottom).
//
//   2. DETERMINISTIC PARSER (parseLabel)
//      - Finds label keyword first in the row (Energy, Protein).
//      - Reads numbers from that SAME ROW ONLY.
//      - Handles OCR typos like "enerjy", "protien".
//
//   3. VALIDATION CHECKS
//      - Physical constraint: macronutrients (protein, fat, carbs) <= 100 g
//        per 100 g. If > 100, marks "needs review".
//      - kJ / kcal consistency: If both kJ and kcal are found,
//        kJ / 4.184 must be within 5% of kcal, else marks "needs review".
// ─────────────────────────────────────────────────────────────────────────────

import 'dart:ui' show Rect;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

/// Single rebuilt row of text grouped by vertical alignment.
class LabelRow {
  final String text;
  final double y;

  const LabelRow({required this.text, required this.y});
}

/// Why a parsed value needs user review.
enum ReviewReason {
  /// Macronutrient exceeds 100 g per 100 g (physically impossible).
  exceedsHundredGrams,

  /// kJ and kcal energy figures disagree by more than 5%.
  kjKcalMismatch,

  /// Saturated fat exceeds total fat.
  saturatedFatExceedsTotalFat,

  /// Sugars exceed total carbohydrates.
  sugarsExceedCarbohydrates,

  /// Sodium exceeds 40,000 mg per 100 g (pure salt limit).
  sodiumTooHigh,

  /// A value is negative (physically impossible).
  negativeValue,

  /// Printed calories differ significantly from 4/4/9 macro estimate.
  caloriesMacroMismatch,

  /// Extracted by optional AI fallback; must be verified by the user.
  aiFallback,
}

/// A parsed nutrition field with value, unit, source row, and review flags.
class ParsedField {
  final String value;
  final String unit;
  final String source;
  final bool needsReview;
  final ReviewReason? reviewReason;
  final String? reviewNote;
  final bool isEdited;
  final bool isCalculated;

  const ParsedField({
    required this.value,
    required this.unit,
    required this.source,
    this.needsReview = false,
    this.reviewReason,
    this.reviewNote,
    this.isEdited = false,
    this.isCalculated = false,
  });

  ParsedField withReview({
    required ReviewReason reason,
    required String note,
  }) {
    return ParsedField(
      value: value,
      unit: unit,
      source: source,
      needsReview: true,
      reviewReason: reason,
      reviewNote: note,
      isEdited: isEdited,
      isCalculated: isCalculated,
    );
  }

  /// Returns a copy with re-checkable validation flags cleared.
  ParsedField clearValidation() {
    return ParsedField(
      value: value,
      unit: unit,
      source: source,
      isEdited: isEdited,
      isCalculated: isCalculated,
    );
  }

  /// Serializes this field to a JSON map for local SQLite storage.
  Map<String, dynamic> toJson() => {
        'value': value,
        'unit': unit,
        'source': source,
        'needsReview': needsReview,
        'reviewReason': reviewReason?.name,
        'reviewNote': reviewNote,
        'isEdited': isEdited,
      };

  /// Reconstructs a [ParsedField] from a JSON map.
  factory ParsedField.fromJson(Map<String, dynamic> json) {
    final String? reasonName = json['reviewReason'] as String?;
    ReviewReason? reason;
    if (reasonName != null) {
      for (final r in ReviewReason.values) {
        if (r.name == reasonName) {
          reason = r;
          break;
        }
      }
    }
    return ParsedField(
      value: json['value'] as String? ?? '',
      unit: json['unit'] as String? ?? '',
      source: json['source'] as String? ?? '',
      needsReview: json['needsReview'] as bool? ?? false,
      reviewReason: reason,
      reviewNote: json['reviewNote'] as String?,
      isEdited: json['isEdited'] as bool? ?? false,
    );
  }
}

/// All parsed fields extracted from a food label.
class ParsedLabel {
  final ParsedField? servingSize;
  final ParsedField? calories;
  final ParsedField? protein;
  final ParsedField? fat;
  final ParsedField? saturatedFat;
  final ParsedField? transFat;
  final ParsedField? carbohydrates;
  final ParsedField? sugars;
  final ParsedField? fibre;
  final ParsedField? sodium;

  const ParsedLabel({
    this.servingSize,
    this.calories,
    this.protein,
    this.fat,
    this.saturatedFat,
    this.transFat,
    this.carbohydrates,
    this.sugars,
    this.fibre,
    this.sodium,
  });

  /// Counts how many fields currently require user review.
  int get reviewCount => [
        servingSize,
        calories,
        protein,
        fat,
        saturatedFat,
        transFat,
        carbohydrates,
        sugars,
        fibre,
        sodium,
      ].where((f) => f != null && f.needsReview).length;

  /// Serializes all parsed fields to a JSON map.
  Map<String, dynamic> toJson() => {
        'servingSize': servingSize?.toJson(),
        'calories': calories?.toJson(),
        'protein': protein?.toJson(),
        'fat': fat?.toJson(),
        'saturatedFat': saturatedFat?.toJson(),
        'transFat': transFat?.toJson(),
        'carbohydrates': carbohydrates?.toJson(),
        'sugars': sugars?.toJson(),
        'fibre': fibre?.toJson(),
        'sodium': sodium?.toJson(),
      };

  /// Reconstructs a [ParsedLabel] from a JSON map.
  factory ParsedLabel.fromJson(Map<String, dynamic> json) {
    ParsedField? readField(String key) {
      final raw = json[key];
      if (raw is Map<String, dynamic>) return ParsedField.fromJson(raw);
      return null;
    }

    return ParsedLabel(
      servingSize: readField('servingSize'),
      calories: readField('calories'),
      protein: readField('protein'),
      fat: readField('fat'),
      saturatedFat: readField('saturatedFat'),
      transFat: readField('transFat'),
      carbohydrates: readField('carbohydrates'),
      sugars: readField('sugars'),
      fibre: readField('fibre'),
      sodium: readField('sodium'),
    );
  }
}

/// Internal helper for a word element with bounding box metrics.
class _WordElement {
  final String text;
  final double x;
  final double centerY;
  final double height;

  _WordElement({
    required this.text,
    required this.x,
    required this.centerY,
    required this.height,
  });
}

/// Internal helper to accumulate words into a single row.
class _RowAccumulator {
  final List<_WordElement> elements = [];

  double get centerY {
    if (elements.isEmpty) return 0.0;
    double sum = 0.0;
    for (final e in elements) {
      sum += e.centerY;
    }
    return sum / elements.length;
  }

  double get medianHeight {
    if (elements.isEmpty) return 20.0;
    final List<double> sorted = elements.map((e) => e.height).toList()..sort();
    final int mid = sorted.length ~/ 2;
    if (sorted.length.isOdd) {
      return sorted[mid];
    } else {
      return (sorted[mid - 1] + sorted[mid]) / 2.0;
    }
  }

  void add(_WordElement el) {
    elements.add(el);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 1. ROW REBUILDING
// ─────────────────────────────────────────────────────────────────────────────

/// Rebuilds table rows using word-level elements and row-adaptive height tolerance.
List<LabelRow> rebuildRows(RecognizedText recognizedText) {
  final List<_WordElement> allWords = [];

  // Extract all word-level elements from ML Kit hierarchy:
  // TextBlock -> TextLine -> TextElement
  for (final block in recognizedText.blocks) {
    for (final line in block.lines) {
      for (final element in line.elements) {
        final Rect box = element.boundingBox;
        if (box.height <= 0) continue;

        final double centerY = box.top + (box.height / 2.0);
        allWords.add(_WordElement(
          text: element.text,
          x: box.left,
          centerY: centerY,
          height: box.height,
        ));
      }
    }
  }

  if (allWords.isEmpty) return [];

  // Sort words roughly by top-to-bottom first to process in natural order
  allWords.sort((a, b) => a.centerY.compareTo(b.centerY));

  final List<_RowAccumulator> rowAccumulators = [];

  for (final word in allWords) {
    _RowAccumulator? bestRow;
    double minDistance = double.infinity;

    for (final row in rowAccumulators) {
      final double tolerance = 0.5 * row.medianHeight;
      final double distance = (word.centerY - row.centerY).abs();

      if (distance <= tolerance && distance < minDistance) {
        minDistance = distance;
        bestRow = row;
      }
    }

    if (bestRow != null) {
      bestRow.add(word);
    } else {
      final newRow = _RowAccumulator();
      newRow.add(word);
      rowAccumulators.add(newRow);
    }
  }

  // Sort rows vertically by center-y
  rowAccumulators.sort((a, b) => a.centerY.compareTo(b.centerY));

  // Build LabelRow objects: elements in each row sorted by x (left to right)
  return rowAccumulators.map((row) {
    row.elements.sort((a, b) => a.x.compareTo(b.x));
    final String text = row.elements.map((e) => e.text).join(' ').trim();
    return LabelRow(text: text, y: row.centerY);
  }).where((r) => r.text.isNotEmpty).toList();
}

// ─────────────────────────────────────────────────────────────────────────────
// 2. DETERMINISTIC PARSER & VALIDATION
// ─────────────────────────────────────────────────────────────────────────────

/// Parses nutrition values from rebuilt rows and applies validation checks.
ParsedLabel parseLabel(List<LabelRow> rows) {
  final raw = ParsedLabel(
    servingSize: _parseServingSize(rows),
    calories: _parseEnergy(rows),
    protein: _parseProtein(rows),
    fat: _parseFat(rows),
    saturatedFat: _parseSaturatedFat(rows),
    transFat: _parseTransFat(rows),
    carbohydrates: _parseCarbs(rows),
    sugars: _parseSugars(rows),
    fibre: _parseFibre(rows),
    sodium: _parseSodium(rows),
  );
  return validateParsedLabel(raw);
}

/// Re-runs all validation checks on [label] (used after OCR and after user edits).
/// Never silently fixes values — only flags anomalies with "needs review".
ParsedLabel validateParsedLabel(ParsedLabel label) {
  ParsedField? resetIfRecheckable(ParsedField? f) {
    if (f == null) return null;
    // Preserve kJ/kcal mismatch or AI fallback flag until the user edits/confirms.
    if (!f.isEdited &&
        (f.reviewReason == ReviewReason.kjKcalMismatch ||
            f.reviewReason == ReviewReason.aiFallback)) {
      return f;
    }
    return f.clearValidation();
  }

  ParsedField? servingSize = resetIfRecheckable(label.servingSize);
  ParsedField? calories = resetIfRecheckable(label.calories);
  ParsedField? protein = resetIfRecheckable(label.protein);
  ParsedField? fat = resetIfRecheckable(label.fat);
  ParsedField? saturatedFat = resetIfRecheckable(label.saturatedFat);
  ParsedField? transFat = resetIfRecheckable(label.transFat);
  ParsedField? carbs = resetIfRecheckable(label.carbohydrates);
  ParsedField? sugars = resetIfRecheckable(label.sugars);
  ParsedField? fibre = resetIfRecheckable(label.fibre);
  ParsedField? sodium = resetIfRecheckable(label.sodium);

  // Check 1: No negative values
  if (servingSize != null) servingSize = _validateNonNegative(servingSize, 'Serving Size');
  if (calories != null) calories = _validateNonNegative(calories, 'Calories');
  if (protein != null) protein = _validateNonNegative(protein, 'Protein');
  if (fat != null) fat = _validateNonNegative(fat, 'Total Fat');
  if (saturatedFat != null) saturatedFat = _validateNonNegative(saturatedFat, 'Saturated Fat');
  if (transFat != null) transFat = _validateNonNegative(transFat, 'Trans Fat');
  if (carbs != null) carbs = _validateNonNegative(carbs, 'Carbohydrates');
  if (sugars != null) sugars = _validateNonNegative(sugars, 'Total Sugars');
  if (fibre != null) fibre = _validateNonNegative(fibre, 'Dietary Fibre');
  if (sodium != null) sodium = _validateNonNegative(sodium, 'Sodium');

  bool canApplyStricterCheck(ParsedField? f) =>
      f != null && (!f.needsReview || f.reviewReason == ReviewReason.aiFallback);

  // Check 2: Range validation (macronutrients per 100g must be <= 100g)
  if (canApplyStricterCheck(protein)) {
    protein = _validatePerHundredG(protein!, 'Protein');
  }
  if (canApplyStricterCheck(fat)) {
    fat = _validatePerHundredG(fat!, 'Total Fat');
  }
  if (canApplyStricterCheck(saturatedFat)) {
    saturatedFat = _validatePerHundredG(saturatedFat!, 'Saturated Fat');
  }
  if (canApplyStricterCheck(transFat)) {
    transFat = _validatePerHundredG(transFat!, 'Trans Fat');
  }
  if (canApplyStricterCheck(carbs)) {
    carbs = _validatePerHundredG(carbs!, 'Carbohydrates');
  }
  if (canApplyStricterCheck(sugars)) {
    sugars = _validatePerHundredG(sugars!, 'Total Sugars');
  }
  if (canApplyStricterCheck(fibre)) {
    fibre = _validatePerHundredG(fibre!, 'Dietary Fibre');
  }

  // Check 3: Saturated fat must be <= total fat
  if (canApplyStricterCheck(saturatedFat) && fat != null) {
    final satVal = _numericVal(saturatedFat!.value);
    final totalFatVal = _numericVal(fat.value);
    if (satVal != null && totalFatVal != null && satVal > totalFatVal) {
      saturatedFat = saturatedFat.withReview(
        reason: ReviewReason.saturatedFatExceedsTotalFat,
        note: 'Saturated fat (${saturatedFat.value} ${saturatedFat.unit}) cannot '
            'exceed Total Fat (${fat.value} ${fat.unit}). Check label for OCR misread.',
      );
    }
  }

  // Check 4: Sugars must be <= carbohydrates
  if (canApplyStricterCheck(sugars) && carbs != null) {
    final sugarsVal = _numericVal(sugars!.value);
    final carbsVal = _numericVal(carbs.value);
    if (sugarsVal != null && carbsVal != null && sugarsVal > carbsVal) {
      sugars = sugars.withReview(
        reason: ReviewReason.sugarsExceedCarbohydrates,
        note: 'Sugars (${sugars.value} ${sugars.unit}) cannot exceed '
            'Carbohydrates (${carbs.value} ${carbs.unit}). Check label for OCR misread.',
      );
    }
  }

  // Check 5: Sodium per 100 g must be <= 40,000 mg (pure salt limit is ~39,340 mg)
  if (canApplyStricterCheck(sodium)) {
    final sodVal = _numericVal(sodium!.value);
    if (sodVal != null) {
      final double inMg = sodium.unit.toLowerCase() == 'g' ? sodVal * 1000.0 : sodVal;
      if (inMg > 40000.0) {
        sodium = sodium.withReview(
          reason: ReviewReason.sodiumTooHigh,
          note: 'Sodium (${sodium.value} ${sodium.unit}) per 100 g exceeds 40,000 mg '
              '(pure table salt limit is ~39,340 mg). Physically impossible — check label.',
        );
      }
    }
  }

  // Check 6: Calories vs macros (4 kcal/g protein, 4 kcal/g carbs, 9 kcal/g fat)
  if (canApplyStricterCheck(calories) &&
      protein != null &&
      carbs != null &&
      fat != null) {
    final kcal = _numericVal(calories!.value);
    final p = _numericVal(protein.value);
    final c = _numericVal(carbs.value);
    final f = _numericVal(fat.value);
    if (kcal != null && p != null && c != null && f != null && p >= 0 && c >= 0 && f >= 0) {
      final double expectedKcal = (p * 4.0) + (c * 4.0) + (f * 9.0);
      final double diff = (expectedKcal - kcal).abs();
      final double denom = expectedKcal > kcal ? expectedKcal : kcal;
      if (diff > 25.0 && denom > 0 && (diff / denom) > 0.20) {
        calories = calories.withReview(
          reason: ReviewReason.caloriesMacroMismatch,
          note: 'Calories (${calories.value} kcal) differs from 4/4/9 macro estimate '
              '(${expectedKcal.toStringAsFixed(0)} kcal). Check Energy, Protein, Carbs, or Fat.',
        );
      }
    }
  }

  return ParsedLabel(
    servingSize: servingSize,
    calories: calories,
    protein: protein,
    fat: fat,
    saturatedFat: saturatedFat,
    transFat: transFat,
    carbohydrates: carbs,
    sugars: sugars,
    fibre: fibre,
    sodium: sodium,
  );
}

/// Extracts double value from a numeric string that may have a '<' prefix.
double? _numericVal(String valStr) {
  final clean = valStr.replaceAll(RegExp(r'[<>\s]'), '');
  return double.tryParse(clean);
}

/// Validates that a field is not negative.
ParsedField _validateNonNegative(ParsedField field, String nutrientName) {
  final double? val = _numericVal(field.value);
  if (val != null && val < 0) {
    return field.withReview(
      reason: ReviewReason.negativeValue,
      note: '$nutrientName (${field.value} ${field.unit}) cannot be negative.',
    );
  }
  return field;
}

/// Validates that a nutrient per 100 g does not exceed 100 g.
ParsedField _validatePerHundredG(ParsedField field, String nutrientName) {
  if (field.unit.toLowerCase() == 'mg') return field;
  final double? val = _numericVal(field.value);
  if (val != null && val > 100.0) {
    return field.withReview(
      reason: ReviewReason.exceedsHundredGrams,
      note: '$nutrientName is ${field.value} ${field.unit}, which exceeds 100 g '
          'per 100 g (physically impossible). Likely OCR misread or wrong column.',
    );
  }
  return field;
}

// ─────────────────────────────────────────────────────────────────────────────
// REGEX PATTERNS & FIELD EXTRACTORS
// ─────────────────────────────────────────────────────────────────────────────

/// OCR typos & synonyms for Energy / Calories
final RegExp _energyKeywordRe = RegExp(
  r'\b(energ[yi]|energie|calories?|calor[iy]es|enerjy)\b',
  caseSensitive: false,
);

/// OCR typos & synonyms for Protein
final RegExp _proteinKeywordRe = RegExp(
  r'\b(prote[iy]n|proteins|proten)\b',
  caseSensitive: false,
);

/// OCR typos & synonyms for Fat
final RegExp _fatKeywordRe = RegExp(
  r'\b(total\s*fat|fat|lipides?)\b',
  caseSensitive: false,
);

/// OCR typos & synonyms for Saturated Fat
final RegExp _satFatKeywordRe = RegExp(
  r'\b(saturated\s*fat|sat\.?\s*fat|saturates|of\s*which\s*saturates|saturated\s*fatty\s*acids?|saturated)\b',
  caseSensitive: false,
);

/// OCR typos & synonyms for Trans Fat
final RegExp _transFatKeywordRe = RegExp(
  r'\b(trans\s*fat|trans\s*fatty\s*acids?|transfat|trans\s*fats?)\b',
  caseSensitive: false,
);

/// OCR typos & synonyms for Carbohydrates
final RegExp _carbsKeywordRe = RegExp(
  r'\b(total\s*carbohydrate|total\s*carbs?|carbohydrates?|carbs?|glucides?)\b',
  caseSensitive: false,
);

/// OCR typos & synonyms for Sugars
final RegExp _sugarsKeywordRe = RegExp(
  r'\b(total\s*sugars?|of\s*which\s*sugars?|sugars?|sucres?)\b',
  caseSensitive: false,
);

/// OCR typos & synonyms for Dietary Fibre
final RegExp _fibreKeywordRe = RegExp(
  r'\b(dietary\s*fib[re]{2}|fib[re]{2}s?)\b',
  caseSensitive: false,
);

/// OCR typos & synonyms for Sodium
final RegExp _sodiumKeywordRe = RegExp(
  r'\b(sodium|sodio)\b',
  caseSensitive: false,
);

/// Regex for nutrient value (handles "<0.1 g" keeping "<" prefix, or regular numbers)
final RegExp _nutrientValueRe = RegExp(
  r'(?<prefix><\s*)?(?<num>\d+(?:\.\d+)?)\s*(?<unit>mg|g\b)?',
  caseSensitive: false,
);

/// Clean and normalise row string for matching
String _normalise(String s) {
  return s
      .toLowerCase()
      .replaceAll(RegExp(r'[:|/\\]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Checks if text contains valid kJ value(s).
/// On the Energy row, treats a number followed by "K" or "kJ" as kJ
/// (OCR often reads kJ as K).
List<double> _extractAllValidKj(String text) {
  // Matches a number followed by kJ, k j, or K (not followed by cal)
  final RegExp kjRe = RegExp(
    r'(?<num>\d+(?:\.\d+)?)\s*(?:kj\b|k\s*\.?\s*j\.?\b|k\s*kj\b|k\b(?!cal))',
    caseSensitive: false,
  );
  final List<double> result = [];
  for (final m in kjRe.allMatches(text)) {
    final numStr = m.namedGroup('num');
    if (numStr != null && numStr.isNotEmpty) {
      final val = double.tryParse(numStr);
      if (val != null) {
        result.add(val);
      }
    }
  }
  return result;
}

/// Extracts all valid kcal value(s) in order from left to right:
/// - Inside parentheses with kcal (e.g. "(430 kcal) (129 kcal)")
/// - Or followed by "kcal" (e.g. "430 kcal ... 129 kcal")
/// - Never treats a bare number as kcal.
List<String> _extractAllValidKcal(String text) {
  final List<String> results = [];

  // Check 1: Inside parentheses that contain "kcal"
  final parenMatches = RegExp(r'\(([^)]+)\)').allMatches(text);
  for (final pm in parenMatches) {
    final inside = pm.group(1)!;
    if (RegExp(r'\bk\s*cal\b', caseSensitive: false).hasMatch(inside)) {
      final numMatches = RegExp(r'(?<num>\d+(?:\.\d+)?)').allMatches(inside);
      for (final nm in numMatches) {
        final n = nm.namedGroup('num');
        if (n != null && n.isNotEmpty) {
          results.add(n);
        }
      }
    }
  }

  // If found inside parentheses with kcal, return those in column order
  if (results.isNotEmpty) {
    return results;
  }

  // Check 2: Numbers followed by "kcal"
  final followedMatches = RegExp(
    r'(?<num>\d+(?:\.\d+)?)\s*k\s*cal\b',
    caseSensitive: false,
  ).allMatches(text);
  for (final fm in followedMatches) {
    final n = fm.namedGroup('num');
    if (n != null && n.isNotEmpty) {
      results.add(n);
    }
  }

  // Never treat a bare number as kcal
  return results;
}

/// Extracts calories and validates kJ / kcal consistency.
/// - On the Energy row, treats a number followed by "K" or "kJ" as kJ.
/// - If kcal is not on the Energy row, checks the next row directly below.
/// - Never treats a bare number as kcal.
/// - Uses column 1 (per 100 g) as the main value.
/// - Pairs values by column position: first kJ with first kcal, second kJ with second kcal.
/// - Runs the 4.184 check only on same-column pairs.
ParsedField? _parseEnergy(List<LabelRow> rows) {
  List<double> allKj = [];
  List<String> allKcal = [];
  String sourceRowText = '';

  for (int i = 0; i < rows.length; i++) {
    final row = rows[i];
    final norm = _normalise(row.text);

    // Locate row containing an energy/calories keyword
    if (!_energyKeywordRe.hasMatch(norm)) continue;

    // Check Energy row for valid kJ matches (treats "K" or "kJ" as kJ)
    allKj = _extractAllValidKj(row.text);

    // Check Energy row for kcal first
    allKcal = _extractAllValidKcal(row.text);
    sourceRowText = row.text;

    // If kcal is not on the Energy row, check the next row directly below
    if (allKcal.isEmpty && i + 1 < rows.length) {
      final nextRow = rows[i + 1];
      allKcal = _extractAllValidKcal(nextRow.text);
      if (allKcal.isNotEmpty) {
        sourceRowText = nextRow.text;
        // If no kJ was on the Energy row, check next row for kJ too
        if (allKj.isEmpty) {
          allKj = _extractAllValidKj(nextRow.text);
        }
      }
    }

    if (allKcal.isNotEmpty) {
      break; // Found energy row and kcal values
    }
  }

  if (allKcal.isEmpty) return null;

  // Rule: Use column 1 (per 100 g) as the main value
  ParsedField calories = ParsedField(
    value: allKcal[0],
    unit: 'kcal',
    source: sourceRowText,
  );

  // Consistency check: 1 kcal = 4.184 kJ
  // Pair values by column position: first kJ with first kcal, second kJ with second kcal.
  // Run the 4.184 check ONLY on same-column pairs.
  final int numPairs = allKj.length < allKcal.length ? allKj.length : allKcal.length;

  for (int col = 0; col < numPairs; col++) {
    final double kjVal = allKj[col];
    final double? kcalVal = double.tryParse(allKcal[col]);

    if (kcalVal != null && kcalVal > 0) {
      final double expectedKcal = kjVal / 4.184;
      final double diff = (expectedKcal - kcalVal).abs() / kcalVal;

      if (diff > 0.05) {
        final String colNote = numPairs > 1 ? ' (column ${col + 1})' : '';
        calories = calories.withReview(
          reason: ReviewReason.kjKcalMismatch,
          note: 'Energy mismatch$colNote: ${kjVal.toStringAsFixed(1)} kJ ÷ 4.184 = '
              '${expectedKcal.toStringAsFixed(1)} kcal, but label lists '
              '${allKcal[col]} kcal (${(diff * 100).toStringAsFixed(1)}% difference > 5%). '
              '(4.184 kJ/kcal conversion)',
        );
        break; // Flag once if any column pair mismatches
      }
    }
  }

  return calories;
}

/// Standard label-anchored parser for a nutrient:
/// - Finds the label keyword in the row
/// - Reads the FIRST number after that keyword on that SAME ROW ONLY (Per 100 g)
/// - Preserves '<' prefix (e.g. "<0.1 g")
/// - Returns null if not found (never guesses)
ParsedField? _parseStandardNutrient({
  required List<LabelRow> rows,
  required RegExp keywordRe,
  String defaultUnit = 'g',
  RegExp? excludeIfRowMatches,
}) {
  for (final row in rows) {
    final String norm = _normalise(row.text);
    if (excludeIfRowMatches != null && excludeIfRowMatches.hasMatch(norm)) {
      continue;
    }
    final match = keywordRe.firstMatch(norm);
    if (match == null) continue;

    // Scan strictly after the keyword on the same row
    final String sameRowAfterKeyword = norm.substring(match.end);
    final m = _nutrientValueRe.firstMatch(sameRowAfterKeyword);
    if (m == null) continue;

    final String num = m.namedGroup('num') ?? '';
    if (num.isEmpty) continue;

    final String prefix = m.namedGroup('prefix') != null ? '<' : '';
    final String unit = (m.namedGroup('unit') ?? defaultUnit).toLowerCase();

    return ParsedField(
      value: '$prefix$num',
      unit: unit,
      source: row.text,
    );
  }
  return null;
}

/// Find protein: label-anchored, same-row only
ParsedField? _parseProtein(List<LabelRow> rows) {
  return _parseStandardNutrient(
    rows: rows,
    keywordRe: _proteinKeywordRe,
  );
}

/// Find total fat: label-anchored, excludes saturated/trans rows
ParsedField? _parseFat(List<LabelRow> rows) {
  return _parseStandardNutrient(
    rows: rows,
    keywordRe: _fatKeywordRe,
    excludeIfRowMatches: RegExp(r'\b(saturated|sat\b|saturates|trans)\b', caseSensitive: false),
  );
}

/// Find saturated fat: label-anchored, same-row only
ParsedField? _parseSaturatedFat(List<LabelRow> rows) {
  return _parseStandardNutrient(
    rows: rows,
    keywordRe: _satFatKeywordRe,
  );
}

/// Find trans fat: label-anchored, same-row only
ParsedField? _parseTransFat(List<LabelRow> rows) {
  return _parseStandardNutrient(
    rows: rows,
    keywordRe: _transFatKeywordRe,
  );
}

/// Find carbohydrates: label-anchored, same-row only
ParsedField? _parseCarbs(List<LabelRow> rows) {
  return _parseStandardNutrient(
    rows: rows,
    keywordRe: _carbsKeywordRe,
  );
}

/// Find total sugars: label-anchored, same-row only
ParsedField? _parseSugars(List<LabelRow> rows) {
  return _parseStandardNutrient(
    rows: rows,
    keywordRe: _sugarsKeywordRe,
    excludeIfRowMatches: RegExp(r'\badded\s*sugars?\b', caseSensitive: false),
  );
}

/// Find dietary fibre: label-anchored, same-row only
ParsedField? _parseFibre(List<LabelRow> rows) {
  return _parseStandardNutrient(
    rows: rows,
    keywordRe: _fibreKeywordRe,
  );
}

/// Find sodium: label-anchored, same-row only, normalized to mg
ParsedField? _parseSodium(List<LabelRow> rows) {
  for (final row in rows) {
    final String norm = _normalise(row.text);
    final match = _sodiumKeywordRe.firstMatch(norm);
    if (match == null) continue;

    final String sameRowAfterKeyword = norm.substring(match.end);
    final m = _nutrientValueRe.firstMatch(sameRowAfterKeyword);
    if (m == null) continue;

    final String num = m.namedGroup('num') ?? '';
    if (num.isEmpty) continue;

    final String prefix = m.namedGroup('prefix') != null ? '<' : '';
    final String unitFound = (m.namedGroup('unit') ?? 'mg').toLowerCase();

    // If label listed sodium in grams, convert to mg: 1 g = 1000 mg
    if (unitFound == 'g') {
      final double? gVal = double.tryParse(num);
      if (gVal != null) {
        final double mgVal = gVal * 1000.0;
        final String mgStr = mgVal == mgVal.roundToDouble()
            ? mgVal.toInt().toString()
            : mgVal.toStringAsFixed(1);
        return ParsedField(
          value: '$prefix$mgStr',
          unit: 'mg',
          source: row.text,
        );
      }
    }

    return ParsedField(
      value: '$prefix$num',
      unit: 'mg',
      source: row.text,
    );
  }
  return null;
}

final RegExp _servingSizeKeywordRe = RegExp(
  r'\b(serving\s*size|serve\s*size|per\s*serve|portion\s*size|sering\s*size)\b',
  caseSensitive: false,
);

/// Extracts serving size (e.g. "30 g", "200 ml") from the serving-size row.
ParsedField? _parseServingSize(List<LabelRow> rows) {
  for (final row in rows) {
    final norm = _normalise(row.text);
    final match = _servingSizeKeywordRe.firstMatch(norm);
    if (match == null) continue;

    final after = norm.substring(match.end);
    final m = RegExp(
      r'(?<num>\d+(?:\.\d+)?)\s*(?<unit>g|ml)\b',
      caseSensitive: false,
    ).firstMatch(after);
    if (m == null) continue;

    final num = m.namedGroup('num') ?? '';
    final unit = (m.namedGroup('unit') ?? 'g').toLowerCase();
    if (num.isEmpty) continue;

    return ParsedField(
      value: num,
      unit: unit,
      source: row.text,
    );
  }
  return null;
}

/// Scales a per-100 g [per100g] field to match [servingSize] (in g or ml).
/// Marks the returned value with [ParsedField.isCalculated] = true.
ParsedField? scaleFieldForServing(
  ParsedField? per100g,
  ParsedField? servingSize,
) {
  if (per100g == null || servingSize == null) return null;
  final double? servingAmt = _numericVal(servingSize.value);
  if (servingAmt == null || servingAmt <= 0) return null;
  final String srvUnit = servingSize.unit.toLowerCase();
  if (srvUnit != 'g' && srvUnit != 'ml') return null;

  final String trimmed = per100g.value.trim();
  final bool hasLt = trimmed.startsWith('<');
  final double? baseVal = _numericVal(trimmed);
  if (baseVal == null) return null;

  final double scaled = baseVal * (servingAmt / 100.0);
  final String formatted = scaled == scaled.roundToDouble()
      ? scaled.toInt().toString()
      : scaled < 10
          ? scaled.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')
          : scaled.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');

  return ParsedField(
    value: '${hasLt ? '<' : ''}$formatted',
    unit: per100g.unit,
    source: 'Calculated from ${per100g.value} ${per100g.unit}/100g × $servingAmt $srvUnit',
    needsReview: per100g.needsReview,
    reviewReason: per100g.reviewReason,
    reviewNote: per100g.reviewNote,
    isEdited: per100g.isEdited,
    isCalculated: true,
  );
}
