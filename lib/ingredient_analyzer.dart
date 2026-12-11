// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/ingredient_analyzer.dart
//
// PURPOSE:
//   Stretch feature: extracts ingredient text from raw OCR output and
//   highlights common allergens deterministically using word-boundary matching.
//
// DOCUMENTED SOURCES FOR ALLERGEN GROUPS:
//   - Codex Alimentarius General Standard for Labelling of Prepackaged Foods
//     (CXS 1-1985, Section 4.2.1.4)
//   - FSSAI Food Safety and Standards (Labelling and Display) Regulations, 2020
//     (Regulation 5(14): Declaration of allergens: cereals containing gluten,
//     crustacea, milk, eggs, fish, peanuts, tree nuts, soybeans, sulphites)
// ─────────────────────────────────────────────────────────────────────────────

class AllergenMatch {
  final String category;
  final List<String> matchedTerms;

  const AllergenMatch({
    required this.category,
    required this.matchedTerms,
  });
}

class IngredientAnalysis {
  final String ingredientText;
  final bool foundExplicitHeader;
  final List<AllergenMatch> allergens;

  const IngredientAnalysis({
    required this.ingredientText,
    required this.foundExplicitHeader,
    required this.allergens,
  });
}

const Map<String, List<String>> _allergenKeywords = {
  'Gluten / Wheat': [
    'wheat',
    'maida',
    'atta',
    'semolina',
    'suji',
    'sooji',
    'barley',
    'rye',
    'oats',
    'gluten',
    'malt',
  ],
  'Milk / Dairy': [
    'milk',
    'milk solids',
    'skimmed milk',
    'whey',
    'casein',
    'caseinate',
    'lactose',
    'butter',
    'ghee',
    'cream',
    'cheese',
    'paneer',
    'curd',
  ],
  'Soy': [
    'soy',
    'soya',
    'soybean',
    'soyabean',
    'soya lecithin',
    'soy lecithin',
  ],
  'Peanuts': [
    'peanut',
    'peanuts',
    'groundnut',
    'groundnuts',
  ],
  'Tree Nuts': [
    'almond',
    'almonds',
    'cashew',
    'cashews',
    'walnut',
    'walnuts',
    'pistachio',
    'pistachios',
    'hazelnut',
    'hazelnuts',
    'pecan',
    'pecans',
    'macadamia',
    'pine nut',
  ],
  'Sesame': [
    'sesame',
    'til',
  ],
  'Egg': [
    'egg',
    'eggs',
    'egg powder',
    'albumin',
  ],
  'Fish / Shellfish': [
    'fish',
    'anchovy',
    'shrimp',
    'prawn',
    'prawns',
    'crab',
    'lobster',
    'shellfish',
  ],
  'Mustard': [
    'mustard',
  ],
  'Sulphites': [
    'sulphite',
    'sulphites',
    'sulfite',
    'sulfites',
    'metabisulphite',
    'metabisulfite',
  ],
};

final RegExp _ingredientsHeaderRe = RegExp(
  r'\b(?:ingredients?|ingred[ie]nts?)\s*:?\s*',
  caseSensitive: false,
);

final RegExp _sectionStopRe = RegExp(
  r'\b(?:nutrition(?:al)?\s+(?:information|facts|value)|storage\s+conditions?|best\s+before|net\s+(?:weight|wt)|mfg\.?\s+by)\b',
  caseSensitive: false,
);

/// Extracts the ingredients block (if present) from [rawText] and matches
/// documented allergen terms using exact word-boundary checks.
IngredientAnalysis analyzeIngredients(String rawText) {
  final cleaned = rawText.replaceAll('\r', '\n').trim();
  if (cleaned.isEmpty || cleaned == '(No text detected)') {
    return const IngredientAnalysis(
      ingredientText: '',
      foundExplicitHeader: false,
      allergens: [],
    );
  }

  String targetText = cleaned;
  bool foundHeader = false;

  final headerMatch = _ingredientsHeaderRe.firstMatch(cleaned);
  if (headerMatch != null) {
    foundHeader = true;
    String after = cleaned.substring(headerMatch.end).trim();
    final stopMatch = _sectionStopRe.firstMatch(after);
    if (stopMatch != null && stopMatch.start > 0) {
      after = after.substring(0, stopMatch.start).trim();
    }
    targetText = after.isEmpty ? cleaned : after;
  }

  final List<AllergenMatch> matches = [];
  for (final entry in _allergenKeywords.entries) {
    final List<String> hits = [];
    for (final term in entry.value) {
      final re = RegExp(
        r'\b' + RegExp.escape(term) + r'\b',
        caseSensitive: false,
      );
      if (re.hasMatch(targetText)) {
        hits.add(term);
      }
    }
    if (hits.isNotEmpty) {
      matches.add(AllergenMatch(category: entry.key, matchedTerms: hits));
    }
  }

  return IngredientAnalysis(
    ingredientText: targetText,
    foundExplicitHeader: foundHeader,
    allergens: matches,
  );
}
