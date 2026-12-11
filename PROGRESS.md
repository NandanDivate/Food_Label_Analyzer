
# Food Label Analyzer — Project Progress & Architecture Report

> **Project Goal:** Android application that photographs packaged-food labels, reads them on-device via OCR, parses nutrition facts deterministically, validates physical constraints, and highlights flags for review without hallucinating numbers.

---

## 1. Summary of Completed Build Steps

According to the build specification in [AGENTS.md](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/AGENTS.md):

| Step | Milestone | Status | Details |
|:---|:---|:---:|:---|
| **Step 1** | Flutter project runs on phone/emulator | **Completed** | Configured for Android (`minSdk 21`), Material 3 theme. |
| **Step 2** | Pick image & display | **Completed** | Camera & Gallery integration using `image_picker`. |
| **Step 3** | On-device ML Kit OCR & raw dump | **Completed** | `google_mlkit_text_recognition` runs Latin OCR, shows text block count and scrollable raw text. |
| **Step 4** | Adaptive row-rebuilding & Energy / Protein parser | **Completed** | Word-level bounding boxes grouped by adaptive $0.5 \times \text{medianHeight}$ tolerance; strict energy rules. |
| **Step 5** | Remaining nutrition fields & multi-field validation | **Completed** | Added Serving Size, Total Fat, Saturated Fat, Trans Fat, Carbohydrates, Sugars, Dietary Fibre, Sodium (mg), plus Per-100 g vs Per-Serving (`CALCULATED`). |
| **Enhancement** | Image cropping before OCR | **Completed** | `image_cropper` (`uCrop` on Android) lets users crop to the nutrition table before running OCR. |
| **Enhancement** | Missing nutrition fallback alert | **Completed** | Displays top warning banner if none of calories, protein, fat, or carbs can be found. |
| **Step 6** | Validation + review state | **Completed** | Negative checks, <=100 g bounds, sat fat/sugar/sodium bounds, kJ/kcal check, 4/4/9 rule. |
| **Step 7** | Result screen with editing + disclaimer | **Completed** | Tappable cards edit/fill values, re-run `validateParsedLabel`, mark `EDITED`, non-medical disclaimer. |
| **Step 8** | Local history | **Completed** | SQLite (`sqflite`) stores product name, date, raw OCR text, image path, and parsed JSON. |
| **Step 9** | Rule-based observations | **Completed** | UK FSA (2016) & FSSAI (2018) / ICMR-NIN (2020) per-100 g alerts/highlights + overall consumption verdict card. |
| **Optional** | Opt-in Gemini Vision fallback | **Completed** | User-supplied key, `temperature: 0.0`, verbatim quote required, forced `NEEDS REVIEW`, no overwrite of OCR fields. |
| **Stretch 1** | Compare two saved products | **Completed** | Side-by-side per-100 g comparison from Saved History (`CompareScreen`), skips unverified fields. |
| **Stretch 2** | Ingredient list + allergen highlight | **Completed** | Extracts `Ingredients:` text and highlights Codex/FSSAI allergen categories with word-boundary matching. |
| **Stretch 3** | Barcode scan | **Completed** | ML Kit barcode scan + manual entry with Open Food Facts per-100 g lookup. |

---

## 2. Architecture & Pipeline Overview

The application strictly implements an on-device, deterministic pipeline with **zero backend, zero cloud, and zero LLM hallucination**:

```
[Camera / Gallery Image]
          │
          ▼
[Crop Screen (image_cropper)]  ──► User isolates the nutrition table
          │
          ▼
[Google ML Kit Text Recognition] ──► Extracts TextBlocks, TextLines, TextElements
          │
          ▼
[Adaptive Row Rebuilding] ──► Groups word-level tokens using 0.5 × median element height
          │
          ▼
[Deterministic Regex Parser] ──► Label-anchored, same-row extraction (Per 100 g priority)
          │
          ▼
[Cross-Field Validation Engine] ──► Physical constraints (macros ≤ 100g, sat fat ≤ fat, sugars ≤ carbs)
          │                         and kJ ↔ kcal 4.184 consistency check
          ▼
[Card-Based Results Screen] ──► Displays values, units, raw source strings, and review badges
```

---

## 3. Detailed Component Breakdown

### A. Adaptive Row Rebuilding (`rebuildRows` in `lib/label_parser.dart`)
* **Word-Level Precision:** Extracts individual `TextElement` bounding boxes instead of full text lines.
* **Row-Adaptive Tolerance:**
  $$\text{tolerance} = 0.5 \times \text{medianElementHeight}(\text{row})$$
  Adapts automatically to font size variations across photos (zoomed in vs zoomed out).
* **2D Sorting:**
  * Elements inside each row are sorted horizontally by $x$ (`box.left`).
  * Rebuilt rows are sorted vertically by $y$ ($\text{box.top} + \frac{\text{box.height}}{2}$).

---

### B. Energy Parsing & Consistency Check (`_parseEnergy`)
* **Strict Unit Matching:**
  * Numbers followed by `kJ`, `k j`, `k.j.`, or `K` (not followed by `cal`) on the Energy row are parsed as **kJ**.
  * Numbers followed by `kcal` or placed inside parentheses containing `kcal` (e.g. `(430 kcal)`, `(kcal 430)`) are parsed as **kcal**.
  * **Bare numbers are never treated as kcal.**
* **Next-Row Fallback:**
  * If `kcal` is not printed on the `Energy` keyword row, the parser inspects the row directly below.
* **Column-Position Pairing:**
  * Column 1 kJ is paired with Column 1 kcal (Per 100 g).
  * Column 2 kJ is paired with Column 2 kcal (Per Serving), if present.
  * Cross-column comparisons (e.g. 100g kJ against per-serving kcal) are completely prevented.
* **Thermochemical Consistency Check:**
  $$\text{Expected kcal} = \frac{\text{kJ}}{4.184}$$
  If $|\text{Expected kcal} - \text{Printed kcal}| / \text{Printed kcal} > 5\%$, the field is flagged with `ReviewReason.kjKcalMismatch` citing `(4.184 kJ/kcal conversion)`.

---

### C. Multi-Field Extraction (`parseLabel`)
Every field uses the **label-anchored, same-row** method:
1. **Calories / Energy:** Normalized to `kcal`.
2. **Protein:** Grams (`g`).
3. **Total Fat:** Excludes rows mentioning saturated or trans fat to prevent sub-type collision.
4. **Saturated Fat:** Matches `saturated fat`, `sat. fat`, `saturates`, `of which saturates`.
5. **Trans Fat:** Matches `trans fat`, `trans fatty acids`, `transfat`.
6. **Carbohydrates:** Matches `total carbohydrate`, `carbohydrates`, `carbs`.
7. **Total Sugars:** Matches `total sugars`, `of which sugars`, `sugars`.
8. **Dietary Fibre:** Matches `dietary fibre`, `dietary fiber`, `fibre`, `fiber`.
9. **Sodium:** Standardized to milligrams (`mg`). If printed in grams (`g`), converts via $\text{g} \times 1000$.

* **First Number Rule:** The first quantity appearing directly after the matched label on that row is treated as the Per 100 g value.
* **Preserving Inexact Values:** Quantities with `<` (e.g. `<0.1 g`, `<0.01 g`) are preserved as text (`"<0.1"`, `"g"`) rather than losing the prefix.
* **No Guessing:** If a field is not present on the label, it evaluates to `null` and displays `"not found"` in grey italics.

---

### D. Validation Rules & Flags
| Rule | Condition | Review Flag | Action |
|:---|:---|:---|:---|
| **Macro Upper Limit** | Value $> 100\text{ g}$ per $100\text{ g}$ | `exceedsHundredGrams` | Marks "needs review"; physically impossible (conservation of mass). |
| **Saturated Fat Bound** | Saturated Fat $>$ Total Fat | `saturatedFatExceedsTotalFat` | Marks "needs review"; saturated fat cannot exceed total fat. |
| **Sugar Bound** | Sugars $>$ Total Carbohydrates | `sugarsExceedCarbohydrates` | Marks "needs review"; sugars cannot exceed total carbohydrates. |
| **Sodium Upper Limit** | Sodium $> 40,000\text{ mg}$ per $100\text{ g}$ | `sodiumTooHigh` | Marks "needs review"; pure salt limit is $\sim 39,340\text{ mg}$. |
| **Energy Agreement** | $\Delta(\text{kJ} / 4.184, \text{kcal}) > 5\%$ | `kjKcalMismatch` | Marks "needs review" with exact gap calculation. |

---

### E. User Interface Features (`lib/main.dart`)
1. **Camera & Gallery Image Pickers:** Full camera access and photo picker with loading indicators.
2. **Crop Screen:** Opens `image_cropper` immediately after image selection, allowing users to frame the nutrition table.
3. **Card Results with Source Provenance:** Each card displays:
   * Field name & Material design icon
   * Value and unit (or `"not found"` if missing)
   * The exact rebuilt OCR row it was extracted from (satisfying the principle: *"App explains what the label says"*).
4. **Flagged States:** Cards requiring review turn warm amber with an orange border, a **`NEEDS REVIEW`** badge, and an explanation box.
5. **No Core Nutrition Warning:** If calories, protein, fat, and carbohydrates are all missing, a prominent alert prompts the user to take a clearer photo while keeping raw OCR text viewable.

---

## 4. Current File Map

* [`lib/barcode_lookup.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/barcode_lookup.dart): Open Food Facts v2 barcode lookup & JSON mapper paired with ML Kit barcode scanning.
* [`lib/theme.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/theme.dart): Central Material 3 theme (fresh green seed, light & dark modes, type scale, spacing, radii, card styles).
* [`lib/login_screen.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/login_screen.dart): Local-only SQLite demo login (`Sign In`, `Create Account`, and `Continue as Guest`).
* [`lib/main.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/main.dart): Auth gate, camera/gallery picker, cropper, OCR execution, editing, history, observations, allergens, and compare navigation.
* [`lib/label_parser.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/label_parser.dart): Word-level row rebuilding (`rebuildRows`), deterministic parsing (`parseLabel`), validation (`validateParsedLabel`), and JSON serialization.
* [`lib/history_db.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/history_db.dart): Local SQLite storage (`sqflite`) for scan history and local API key setting.
* [`lib/nutrition_rules.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/nutrition_rules.dart): Documented UK FSA (2016) & FSSAI (2018) per-100 g rule-based observations.
* [`lib/gemini_fallback.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/gemini_fallback.dart): Opt-in Gemini Flash fallback with strict anti-hallucination guardrails.
* [`lib/compare_screen.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/compare_screen.dart): Side-by-side comparison of two saved products.
* [`lib/ingredient_analyzer.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/ingredient_analyzer.dart): Ingredient extraction and FSSAI/Codex allergen word-boundary matcher.
* [`pubspec.yaml`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/pubspec.yaml): Project dependencies (`google_mlkit_text_recognition`, `google_mlkit_barcode_scanning`, `image_picker`, `image_cropper`, `sqflite`, `path`).
* [`android/app/src/main/AndroidManifest.xml`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/android/app/src/main/AndroidManifest.xml): Android permissions (`CAMERA`, `INTERNET`) and `UCropActivity` declaration.
* [`android/app/build.gradle.kts`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/android/app/build.gradle.kts): Android build configuration (`minSdk = 21`).
* [`AGENTS.md`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/AGENTS.md): Project specification, college mini project requirements, and viva material.

---

## 5. Next Steps

1. **Test Set Evaluation:** Photograph 20 real packets, record ground truth in a spreadsheet, and measure per-field accuracy for the project report.
2. **Optional Stretch 3:** Barcode scan if needed.
