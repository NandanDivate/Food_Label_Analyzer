// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/gemini_fallback.dart
//
// PURPOSE:
//   Optional, opt-in Gemini Vision fallback for cropped food labels where
//   deterministic ML Kit OCR missed fields.
//   Anti-hallucination guardrails:
//     - Never overwrites fields already found by deterministic OCR.
//     - Temperature = 0.0 with strict JSON responseSchema (nullable fields).
//     - Requires numeric value + verbatim label quote; rejects unquoted values.
//     - Forces every AI-filled field to "NEEDS REVIEW" (aiFallback) and runs
//       validateParsedLabel() so physical constraints still apply.
// ─────────────────────────────────────────────────────────────────────────────

import 'dart:convert';
import 'dart:io';

import 'label_parser.dart';

class GeminiFallbackResult {
  final ParsedLabel merged;
  final int fieldsAdded;

  const GeminiFallbackResult({
    required this.merged,
    required this.fieldsAdded,
  });
}

const List<String> _defaultFlashModels = [
  'gemini-3.8-flash',
  'gemini-3.5-flash-lite',
  'gemini-3.6-flash',
  'gemini-3.1-flash-lite',
  'gemini-2.5-flash',
];

/// Calls an available Gemini Flash model on [croppedImage] + [rawOcrText] and
/// merges only missing fields into [existing]. Throws a clear message on error.
Future<GeminiFallbackResult> runGeminiFallback({
  required String apiKey,
  required File croppedImage,
  required String rawOcrText,
  required ParsedLabel existing,
}) async {
  final bytes = await croppedImage.readAsBytes();
  final base64Image = base64Encode(bytes);
  final String mimeType = croppedImage.path.toLowerCase().endsWith('.png')
      ? 'image/png'
      : 'image/jpeg';

  const String prompt = '''
You are extracting nutrition facts strictly from the attached cropped food label photo.
Rules:
1. Extract ONLY "per 100 g" (or "per 100 ml") values visible in the table.
2. NEVER guess, estimate, interpolate, or calculate missing values from other numbers.
3. If a nutrient is missing, cut off, or illegible, set its value, unit, and quote to null.
4. Keep "<" prefixes intact (e.g. "<0.1").
5. For calories, return kcal (do not return kJ as calories).
6. For every non-null nutrient, provide the exact verbatim text row/snippet from the image in "quote".
''';

  Map<String, dynamic> fieldSchema(String unitHint) => {
        'type': 'OBJECT',
        'properties': {
          'value': {
            'type': 'STRING',
            'nullable': true,
            'description': 'Numeric string such as "12.5" or "<0.1", or null if unreadable.',
          },
          'unit': {
            'type': 'STRING',
            'nullable': true,
            'description': 'Unit printed on the label (expected $unitHint), or null.',
          },
          'quote': {
            'type': 'STRING',
            'nullable': true,
            'description': 'Exact verbatim snippet from the nutrition table.',
          },
        },
      };

  final body = jsonEncode({
    'contents': [
      {
        'parts': [
          {
            'text': '$prompt\nOn-device OCR text for reference:\n$rawOcrText',
          },
          {
            'inline_data': {
              'mime_type': mimeType,
              'data': base64Image,
            },
          },
        ],
      },
    ],
    'generationConfig': {
      'temperature': 0.0,
      'responseMimeType': 'application/json',
      'responseSchema': {
        'type': 'OBJECT',
        'properties': {
          'calories': fieldSchema('kcal'),
          'protein': fieldSchema('g'),
          'fat': fieldSchema('g'),
          'saturatedFat': fieldSchema('g'),
          'transFat': fieldSchema('g'),
          'carbohydrates': fieldSchema('g'),
          'sugars': fieldSchema('g'),
          'fibre': fieldSchema('g'),
          'sodium': fieldSchema('mg or g'),
        },
      },
    },
  });

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final trimmedKey = apiKey.trim();
    final List<String> tried = [];
    String? lastError;

    Future<GeminiFallbackResult?> tryModel(String modelName) async {
      tried.add(modelName);
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$modelName:generateContent',
      );
      final request = await client.postUrl(uri);
      request.headers.set('Content-Type', 'application/json');
      request.headers.set('x-goog-api-key', trimmedKey);
      request.add(utf8.encode(body));

      final response = await request.close().timeout(const Duration(seconds: 30));
      final responseText = await response.transform(utf8.decoder).join();

      if (response.statusCode == 200) {
        final decoded = jsonDecode(responseText) as Map<String, dynamic>;
        final candidates = decoded['candidates'] as List<dynamic>?;
        final firstPart =
            ((candidates?.firstOrNull as Map<String, dynamic>?)?['content']
                    as Map<String, dynamic>?)?['parts'] as List<dynamic>?;
        final jsonText =
            (firstPart?.firstOrNull as Map<String, dynamic>?)?['text'] as String?;

        if (jsonText == null || jsonText.trim().isEmpty) {
          throw Exception('Gemini returned an empty response.');
        }

        final aiMap = jsonDecode(jsonText) as Map<String, dynamic>;
        return mergeAiFallback(existing, aiMap);
      }

      String detail = 'HTTP ${response.statusCode}';
      try {
        final errJson = jsonDecode(responseText) as Map<String, dynamic>;
        final msg = (errJson['error'] as Map<String, dynamic>?)?['message'];
        if (msg is String && msg.isNotEmpty) detail = msg;
      } catch (_) {}

      final lower = detail.toLowerCase();
      final bool modelUnavailable = response.statusCode == 404 ||
          lower.contains('no longer available') ||
          lower.contains('not found') ||
          lower.contains('not supported');

      if (!modelUnavailable) {
        throw Exception('Gemini API error: $detail');
      }
      lastError = detail;
      return null;
    }

    // 1. Try known current Flash models first.
    for (final model in _defaultFlashModels) {
      final result = await tryModel(model);
      if (result != null) return result;
    }

    // 2. Fallback: query /v1beta/models to auto-discover an available Flash model.
    final discovered = await _discoverFlashModels(client, trimmedKey);
    for (final model in discovered) {
      if (tried.contains(model)) continue;
      final result = await tryModel(model);
      if (result != null) return result;
    }

    throw Exception('Gemini API error: ${lastError ?? "No available Flash model found."}');
  } finally {
    client.close(force: true);
  }
}

/// Queries Gemini's model list to find generateContent-capable Flash models.
Future<List<String>> _discoverFlashModels(HttpClient client, String apiKey) async {
  try {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models',
    );
    final req = await client.getUrl(uri);
    req.headers.set('x-goog-api-key', apiKey);
    final res = await req.close().timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) return [];

    final raw = await res.transform(utf8.decoder).join();
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final models = json['models'] as List<dynamic>? ?? [];

    final candidates = <String>[];
    for (final item in models) {
      if (item is! Map<String, dynamic>) continue;
      final name = (item['name'] as String? ?? '').replaceFirst('models/', '');
      final methods = (item['supportedGenerationMethods'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList();
      final lower = name.toLowerCase();
      if (!methods.contains('generateContent')) continue;
      if (!lower.contains('flash')) continue;
      if (lower.contains('tts') ||
          lower.contains('audio') ||
          lower.contains('image') ||
          lower.contains('live') ||
          lower.contains('thinking')) {
        continue;
      }
      candidates.add(name);
    }
    // Prefer higher/newer version strings first.
    candidates.sort((a, b) => b.compareTo(a));
    return candidates;
  } catch (_) {
    return [];
  }
}

final RegExp _strictNumberRe = RegExp(r'^<\s*\d+(?:\.\d+)?$|^\d+(?:\.\d+)?$');

/// Merges validated, quoted AI fields ONLY where [existing] is null.
/// Never overwrites deterministic parser output.
GeminiFallbackResult mergeAiFallback(
  ParsedLabel existing,
  Map<String, dynamic> aiJson,
) {
  int added = 0;

  ParsedField? mergeField(
    ParsedField? current,
    String key,
    String defaultUnit, {
    bool normalizeSodiumToMg = false,
  }) {
    // Deterministic OCR result always takes priority.
    if (current != null) return current;

    final raw = aiJson[key];
    if (raw is! Map<String, dynamic>) return null;

    final String rawVal = (raw['value'] as String? ?? '').trim();
    final String quote = (raw['quote'] as String? ?? '').trim();
    if (rawVal.isEmpty || quote.isEmpty) return null;

    final String normalizedVal = rawVal.replaceAll(RegExp(r'^<\s+'), '<');
    if (!_strictNumberRe.hasMatch(normalizedVal)) return null;

    String unit = (raw['unit'] as String? ?? defaultUnit).trim().toLowerCase();
    if (unit.isEmpty) unit = defaultUnit;

    String finalVal = normalizedVal;
    if (normalizeSodiumToMg && unit == 'g') {
      final hasLt = finalVal.startsWith('<');
      final numPart = double.tryParse(hasLt ? finalVal.substring(1) : finalVal);
      if (numPart != null) {
        final double mg = numPart * 1000.0;
        final String mgStr =
            mg == mg.roundToDouble() ? mg.toInt().toString() : mg.toStringAsFixed(1);
        finalVal = '${hasLt ? '<' : ''}$mgStr';
        unit = 'mg';
      }
    }

    added++;
    return ParsedField(
      value: finalVal,
      unit: unit,
      source: 'AI quote: "$quote"',
      needsReview: true,
      reviewReason: ReviewReason.aiFallback,
      reviewNote:
          'Extracted by optional Gemini fallback — verify against the physical label (tap card to confirm/edit).',
    );
  }

  final mergedRaw = ParsedLabel(
    servingSize: existing.servingSize,
    calories: mergeField(existing.calories, 'calories', 'kcal'),
    protein: mergeField(existing.protein, 'protein', 'g'),
    fat: mergeField(existing.fat, 'fat', 'g'),
    saturatedFat: mergeField(existing.saturatedFat, 'saturatedFat', 'g'),
    transFat: mergeField(existing.transFat, 'transFat', 'g'),
    carbohydrates: mergeField(existing.carbohydrates, 'carbohydrates', 'g'),
    sugars: mergeField(existing.sugars, 'sugars', 'g'),
    fibre: mergeField(existing.fibre, 'fibre', 'g'),
    sodium: mergeField(
      existing.sodium,
      'sodium',
      'mg',
      normalizeSodiumToMg: true,
    ),
  );

  return GeminiFallbackResult(
    merged: validateParsedLabel(mergedRaw),
    fieldsAdded: added,
  );
}
