# Food Label Analyzer — College Mini Project Spec

## Goal
Android app. User photographs a packaged-food label. App reads it, shows nutrition facts, flags concerns. Demo-quality only. No production, no server.

## Core principle
App explains what the label says. App never invents numbers.

## Stack (fixed, do not change)
- Flutter + Dart (Android only)
- Google ML Kit Text Recognition (on-device OCR, Latin script / English labels)
- image_picker (camera + gallery)
- sqflite or Hive (local history)
- NO backend, NO Firebase, NO OpenCV
- Optional local-only SQLite demo login allowed (no server/cloud auth)
- Optional opt-in Gemini API fallback allowed only when deterministic OCR misses fields (user-supplied key, strictly grounded, flagged "needs review")

## Scope (MVP)
1. Home screen: Scan button + history list.
2. Pick image from camera or gallery.
3. Run OCR. Keep raw text.
4. Parse these fields from raw text: serving size, calories, protein, carbohydrates, sugar, total fat, saturated fat, fibre, sodium.
5. Handle common OCR typos (e.g. "Protien", "Enerjy", "Sat. Fat").
6. Validate: no negatives, sane ranges, calories roughly match macros (4/4/9 rule). Flag, never silently fix.
7. Result screen: values in cards. Flagged values highlighted. User can edit any value.
8. Per-100g vs per-serving clearly labeled. Calculated values marked "calculated".
9. Rule-based observations (high sugar / sodium / sat fat, good protein / fibre). Every observation shows its reason and threshold source.
10. Save scan to local history.

## Stretch (only if MVP works)
- Ingredient list + allergen highlight
- Compare two saved products
- Barcode scan

## Rules for the agent
- Build in small vertical slices. Run the app after every step.
- No fake data. Mock data only behind a clearly marked demo flag.
- Always store raw OCR text next to parsed values.
- Low confidence or missing field => show "needs review". Never guess.
- Thresholds must come from a documented source (WHO, FSSAI, or UK traffic-light per 100 g). Cite it in code comments.
- Explain every file created, in simple language. User is a beginner.
- Not medical advice. Show a disclaimer on the result screen.

## Build order
1. Flutter project runs on phone.
2. Pick image, show it.
3. ML Kit OCR, print raw text.
4. Parser for calories + protein only.
5. Add remaining fields.
6. Validation + review state.
7. Result screen with editing.
8. Local history.
9. Rule-based observations.
10. Stretch items.

## Test set
Collect 20 real packets (biscuits, chips, noodles, cereal, drinks). Photograph each. Record manual ground truth in a spreadsheet. Measure how many fields parser gets right. Use this table in the project report.

## Report / viva material
- Problem: labels are hard to read quickly.
- Pipeline diagram: Image -> OCR -> Parser -> Validation -> Rules -> Result.
- Why deterministic parser instead of pure LLM: no hallucinated numbers.
- Results: field accuracy on your 20-packet test set (real measured numbers only).
- Limitations: English only, needs clear photo, thresholds are general.
