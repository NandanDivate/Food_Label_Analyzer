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
| **Step 5** | Remaining nutrition fields & multi-field validation | **Completed** | Added Total Fat, Saturated Fat, Trans Fat, Carbohydrates, Sugars, Dietary Fibre, Sodium (mg). |
| **Enhancement** | Image cropping before OCR | **Completed** | `image_cropper` (`uCrop` on Android) lets users crop to the nutrition table before running OCR. |
| **Enhancement** | Missing nutrition fallback alert | **Completed** | Displays top warning banner if none of calories, protein, fat, or carbs can be found. |
| **Step 6** | Validation + review state / result screen editing | *Next* | Allowing users to manually tap and edit flagged or missing numbers. |
| **Step 7** | Local History | *Pending* | Local database (`sqflite` or `Hive`) for storing scan records. |
| **Step 8** | Rule-based Observations | *Pending* | High sugar/sodium/sat-fat alerts based on WHO/FSSAI benchmarks. |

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

* [`lib/main.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/main.dart): App UI, camera/gallery picker, crop invocation, OCR execution, and card display.
* [`lib/label_parser.dart`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/lib/label_parser.dart): Word-level adaptive row rebuilding (`rebuildRows`), deterministic regex parsing (`parseLabel`), and validation checks.
* [`pubspec.yaml`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/pubspec.yaml): Project dependencies (`google_mlkit_text_recognition`, `image_picker`, `image_cropper`).
* [`android/app/src/main/AndroidManifest.xml`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/android/app/src/main/AndroidManifest.xml): Android permissions (`CAMERA`) and `UCropActivity` declaration.
* [`android/app/build.gradle.kts`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/android/app/build.gradle.kts): Android build configuration (`minSdk = 21`).
* [`AGENTS.md`](file:///c:/Users/nanda/Desktop/Food_Label_Analyzer/AGENTS.md): Project specification, college mini project requirements, and viva material.

---

## 5. Next Steps

1. **Step 6 — Result Screen & Field Editing:**
   * Allow users to tap on any parsed card to edit numbers directly (e.g. correcting OCR typos or filling in "not found" fields).
2. **Step 7 — Local History:**
   * Store scans locally (product name, timestamp, raw OCR text, parsed fields, review flags) using `sqflite` or `Hive`.
3. **Step 8 — Rule-based Observations:**
   * Benchmark against official thresholds (e.g. WHO, UK traffic light per 100 g: High Sugar $> 22.5\text{ g}$, High Sodium $> 600\text{ mg}$, High Saturated Fat $> 5\text{ g}$).
