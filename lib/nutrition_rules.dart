// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/nutrition_rules.dart
//
// PURPOSE:
//   Deterministic, rule-based observations for parsed nutrition values (per 100 g).
//   Every rule shows its exact reason and documented threshold source.
//   Fields that are missing or flagged "needs review" are never evaluated.
//
// DOCUMENTED SOURCES (solid foods, per 100 g):
//   1. UK Department of Health / Food Standards Agency (FSA),
//      "Guide to creating a front of pack (FoP) nutrition label for pre-packed
//      products sold through retail outlets" (2016 update):
//      - Total Fat:      Low <= 3.0 g | Medium > 3.0 to 17.5 g | High > 17.5 g
//      - Saturated Fat:  Low <= 1.5 g | Medium > 1.5 to 5.0 g  | High > 5.0 g
//      - Total Sugars:   Low <= 5.0 g | Medium > 5.0 to 22.5 g | High > 22.5 g
//      - Salt (2.5x Na): Low <= 0.3 g (120 mg Na) | Med <= 1.5 g (600 mg Na) | High > 1.5 g (600 mg Na)
//
//   2. Food Safety and Standards Authority of India (FSSAI),
//      "Food Safety and Standards (Advertising and Claims) Regulations, 2018",
//      Schedule I (Nutrient Content Claims for solid foods, per 100 g):
//      - "Source of protein": >= 10% of RDA per 100 g.
//        Using ICMR-NIN (2020) adult man protein RDA (54 g): >= 5.4 g per 100 g.
//      - "Source of dietary fibre": >= 3.0 g per 100 g.
// ─────────────────────────────────────────────────────────────────────────────

import 'label_parser.dart';

enum ObservationSeverity { concern, positive }

enum ConsumptionVerdict {
  goodChoice,
  moderate,
  limitIntake,
  needsReview,
}

/// Overall plain-English nutrition summary based strictly on verified per-100 g values.
class ConsumptionSummary {
  final ConsumptionVerdict verdict;
  final String headline;
  final String summaryText;
  final String basisNote;

  const ConsumptionSummary({
    required this.verdict,
    required this.headline,
    required this.summaryText,
    required this.basisNote,
  });
}

/// One rule-based observation explaining what the label says and why.
class NutritionObservation {
  final String title;
  final ObservationSeverity severity;
  final String reason;
  final String source;

  const NutritionObservation({
    required this.title,
    required this.severity,
    required this.reason,
    required this.source,
  });
}

/// Evaluates documented per-100 g nutrition rules over verified [ParsedLabel] fields.
/// Skips any field that is missing, flagged [ParsedField.needsReview], or prefixed with '<'.
List<NutritionObservation> evaluateNutritionRules(ParsedLabel label) {
  final List<NutritionObservation> observations = [];

  double? reliableValue(ParsedField? field) {
    if (field == null || field.needsReview) return null;
    final trimmed = field.value.trim();
    if (trimmed.startsWith('<')) return null;
    return double.tryParse(trimmed);
  }

  // 1. High Total Sugars (> 22.5 g / 100 g) — UK FSA Traffic Light (2016)
  final double? sugarsG = reliableValue(label.sugars);
  if (sugarsG != null && sugarsG > 22.5) {
    observations.add(
      NutritionObservation(
        title: 'High Total Sugars',
        severity: ObservationSeverity.concern,
        reason: '${label.sugars!.value} g per 100 g is above the 22.5 g threshold.',
        source: 'UK FSA Traffic Light (2016): Red > 22.5 g / 100 g',
      ),
    );
  }

  // 2. High Saturated Fat (> 5.0 g / 100 g) — UK FSA Traffic Light (2016)
  final double? satFatG = reliableValue(label.saturatedFat);
  if (satFatG != null && satFatG > 5.0) {
    observations.add(
      NutritionObservation(
        title: 'High Saturated Fat',
        severity: ObservationSeverity.concern,
        reason: '${label.saturatedFat!.value} g per 100 g is above the 5.0 g threshold.',
        source: 'UK FSA Traffic Light (2016): Red > 5.0 g / 100 g',
      ),
    );
  }

  // 3. High Total Fat (> 17.5 g / 100 g) — UK FSA Traffic Light (2016)
  final double? totalFatG = reliableValue(label.fat);
  if (totalFatG != null && totalFatG > 17.5) {
    observations.add(
      NutritionObservation(
        title: 'High Total Fat',
        severity: ObservationSeverity.concern,
        reason: '${label.fat!.value} g per 100 g is above the 17.5 g threshold.',
        source: 'UK FSA Traffic Light (2016): Red > 17.5 g / 100 g',
      ),
    );
  }

  // 4. High Sodium (> 600 mg / 100 g = > 1.5 g salt) — UK FSA Traffic Light (2016)
  final double? sodiumRaw = reliableValue(label.sodium);
  if (sodiumRaw != null) {
    final double sodiumMg =
        label.sodium!.unit.toLowerCase() == 'g' ? sodiumRaw * 1000.0 : sodiumRaw;
    if (sodiumMg > 600.0) {
      observations.add(
        NutritionObservation(
          title: 'High Sodium',
          severity: ObservationSeverity.concern,
          reason: '${sodiumMg.toStringAsFixed(0)} mg per 100 g is above 600 mg (1.5 g salt).',
          source: 'UK FSA Traffic Light (2016): Red > 1.5 g salt (600 mg Na) / 100 g',
        ),
      );
    }
  }

  // 5. Good Source of Protein (>= 5.4 g / 100 g) — FSSAI Claims Reg. (2018) + ICMR-NIN (2020)
  final double? proteinG = reliableValue(label.protein);
  if (proteinG != null && proteinG >= 5.4) {
    observations.add(
      NutritionObservation(
        title: 'Good Source of Protein',
        severity: ObservationSeverity.positive,
        reason: '${label.protein!.value} g per 100 g meets >= 10% of RDA (5.4 g).',
        source: 'FSSAI Claims Reg. (2018) Schedule I & ICMR-NIN (2020): >= 5.4 g / 100 g',
      ),
    );
  }

  // 6. Good Source of Dietary Fibre (>= 3.0 g / 100 g) — FSSAI Claims Reg. (2018)
  final double? fibreG = reliableValue(label.fibre);
  if (fibreG != null && fibreG >= 3.0) {
    observations.add(
      NutritionObservation(
        title: 'Good Source of Dietary Fibre',
        severity: ObservationSeverity.positive,
        reason: '${label.fibre!.value} g per 100 g meets the >= 3.0 g threshold.',
        source: 'FSSAI Claims Reg. (2018) Schedule I: >= 3.0 g / 100 g',
      ),
    );
  }

  return observations;
}

/// Summarizes whether the food is a good everyday choice or should be limited,
/// using ONLY verified per-100 g UK FSA (2016) & FSSAI (2018) rules.
ConsumptionSummary summarizeConsumption(ParsedLabel label) {
  const String basis =
      'Basis: UK FSA Traffic Light (2016) & FSSAI Claims Reg. (2018) per 100 g. Not medical advice.';

  if (label.reviewCount > 0) {
    return ConsumptionSummary(
      verdict: ConsumptionVerdict.needsReview,
      headline: 'Verify Flagged Values First',
      summaryText:
          '${label.reviewCount} field${label.reviewCount == 1 ? '' : 's'} flagged "needs review". '
          'Tap the highlighted card(s) to confirm or fix before relying on a summary.',
      basisNote: basis,
    );
  }

  double? reliableNum(ParsedField? field, {bool isSodium = false}) {
    if (field == null || field.needsReview) return null;
    final raw = field.value.trim();
    if (raw.startsWith('<')) {
      // '<0.1' means strictly below the small printed value, safe to treat as low.
      final parsed = double.tryParse(raw.substring(1).trim());
      if (parsed == null) return null;
      return (isSodium && field.unit.toLowerCase() == 'g') ? parsed * 1000.0 : parsed;
    }
    final parsed = double.tryParse(raw);
    if (parsed == null) return null;
    return (isSodium && field.unit.toLowerCase() == 'g') ? parsed * 1000.0 : parsed;
  }

  final List<String> highItems = [];
  final List<String> mediumItems = [];
  final List<String> lowItems = [];
  final List<String> positiveItems = [];

  void classify(String name, double? val, double lowMax, double highMin, String unit) {
    if (val == null) return;
    final formatted = val == val.roundToDouble() ? val.toInt().toString() : val.toStringAsFixed(1);
    if (val > highMin) {
      highItems.add('$name ($formatted $unit)');
    } else if (val > lowMax) {
      mediumItems.add('$name ($formatted $unit)');
    } else {
      lowItems.add(name);
    }
  }

  classify('Total Fat', reliableNum(label.fat), 3.0, 17.5, 'g');
  classify('Sat. Fat', reliableNum(label.saturatedFat), 1.5, 5.0, 'g');
  classify('Sugars', reliableNum(label.sugars), 5.0, 22.5, 'g');
  classify('Sodium', reliableNum(label.sodium, isSodium: true), 120.0, 600.0, 'mg');

  final double? proteinG = label.protein != null && !label.protein!.value.trim().startsWith('<')
      ? reliableNum(label.protein)
      : null;
  if (proteinG != null && proteinG >= 5.4) {
    positiveItems.add('Protein (${label.protein!.value} g)');
  }

  final double? fibreG = label.fibre != null && !label.fibre!.value.trim().startsWith('<')
      ? reliableNum(label.fibre)
      : null;
  if (fibreG != null && fibreG >= 3.0) {
    positiveItems.add('Fibre (${label.fibre!.value} g)');
  }

  final int riskChecked = highItems.length + mediumItems.length + lowItems.length;
  if (riskChecked == 0) {
    return const ConsumptionSummary(
      verdict: ConsumptionVerdict.needsReview,
      headline: 'Not Enough Data to Judge',
      summaryText:
          'Fat, saturated fat, sugars, and sodium are missing. Scan clearer or enter values manually.',
      basisNote: basis,
    );
  }

  final List<String> parts = [];
  if (highItems.isNotEmpty) parts.add('High in ${highItems.join(", ")}');
  if (mediumItems.isNotEmpty) parts.add('Moderate in ${mediumItems.join(", ")}');
  if (lowItems.isNotEmpty) parts.add('Low in ${lowItems.join(", ")}');
  if (positiveItems.isNotEmpty) parts.add('Good source of ${positiveItems.join(", ")}');
  final String detail = '${parts.join('. ')}.';

  if (highItems.length >= 2 || (highItems.length == 1 && positiveItems.isEmpty)) {
    return ConsumptionSummary(
      verdict: ConsumptionVerdict.limitIntake,
      headline: 'Limit / Occasional Consumption',
      summaryText: '$detail Best consumed occasionally or in smaller portions.',
      basisNote: basis,
    );
  }

  if (highItems.isNotEmpty || mediumItems.isNotEmpty) {
    return ConsumptionSummary(
      verdict: ConsumptionVerdict.moderate,
      headline: 'Moderate — Eat Mindfully',
      summaryText: '$detail Keep portion size in mind as part of daily intake.',
      basisNote: basis,
    );
  }

  return ConsumptionSummary(
    verdict: ConsumptionVerdict.goodChoice,
    headline: 'Good Everyday Choice',
    summaryText: '$detail Checked sugars, fats, and sodium are all in the UK FSA Low (Green) range.',
    basisNote: basis,
  );
}
