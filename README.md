# Food Label Analyzer — College Mini Project

Android application that scans and analyzes packaged-food nutrition labels using on-device OCR, parses key nutritional values, flags dietary concerns, and saves scans locally.

## Core Principles & Stack
- **Architecture**: Pure on-device, no backend, no login, deterministic parser (no LLM hallucination).
- **Framework**: Flutter + Dart (Android)
- **OCR Engine**: Google ML Kit Text Recognition (Latin script / English)
- **Camera/Gallery**: `image_picker`
- **Local Storage**: `sqflite`

## MVP Features
1. **Home Screen**: Scan button & scan history list.
2. **Image Input**: Pick from camera or gallery.
3. **On-Device OCR**: Reads label text without internet.
4. **Deterministic Parser**: Extracts calories, protein, carbs, sugar, total fat, saturated fat, fibre, sodium, serving size.
5. **Validation**: 4/4/9 calorie-macro cross-check, non-negative bounds, review state flagging.
6. **Results & Editing**: Editable nutritional card views with per-100g and per-serving breakdowns.
7. **Rule-Based Health Flags**: Highlights high sugar, sodium, or saturated fat against standard dietary thresholds.
8. **Local History**: Scan persistence.

## Project Structure
- `lib/main.dart`: App entry point and `HomeScreen`.
- `android/`: Native Android configurations and Gradle build files.
- `test/widget_test.dart`: Automated UI tests.
- `AGENTS.md`: Full project specification and build roadmap.
