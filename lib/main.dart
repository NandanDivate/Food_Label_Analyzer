// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/main.dart
//
// Build steps implemented here:
//   Step 1 – App skeleton (MaterialApp + HomeScreen)
//   Step 2 – Image picker (camera + gallery buttons, show image on screen)
//   Step 3 – On-device OCR with ML Kit (Analyze button, raw text + block count)
//   Step 4 – Row rebuilding from bounding boxes + parsing calories & protein
// ─────────────────────────────────────────────────────────────────────────────

// 'dart:io' gives us the File class, which represents a file on disk.
// We need it to display the image the user picked.
import 'dart:io';

// Flutter's material design widgets (buttons, scaffold, app bar, etc.)
import 'package:flutter/material.dart';

// image_picker is the package we added to pubspec.yaml.
// ImagePicker  – the class that opens camera / gallery
// ImageSource  – an enum: ImageSource.camera  or  ImageSource.gallery
// XFile        – a cross-platform file reference returned after picking
import 'package:image_picker/image_picker.dart';

// image_cropper lets the user crop the photo directly to the nutrition table
import 'package:image_cropper/image_cropper.dart';

// google_mlkit_text_recognition is the package we added to pubspec.yaml.
// TextRecognizer  - the main object that runs OCR on an image
// InputImage      - wraps the image file into a format ML Kit understands
// RecognizedText  - the result; contains a list of TextBlock objects
// TextBlock       - one coherent block of text (e.g. a column or section)
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

// label_parser.dart is our own file (in lib/).
// It provides:
//   rebuildRows()  – groups OCR words by y-position into horizontal rows
//   parseLabel()   – searches rows for calorie and protein values
//   LabelRow       – data class: one rebuilt row of text
//   ParsedLabel    – data class: holds the two parsed fields
import 'label_parser.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ENTRY POINT
// ─────────────────────────────────────────────────────────────────────────────

void main() {
  // runApp() inflates the widget tree and attaches it to the screen.
  runApp(const FoodLabelAnalyzerApp());
}

// ─────────────────────────────────────────────────────────────────────────────
// ROOT WIDGET  (StatelessWidget – has no changing data of its own)
// ─────────────────────────────────────────────────────────────────────────────

class FoodLabelAnalyzerApp extends StatelessWidget {
  const FoodLabelAnalyzerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      // Title shown in the Android task switcher
      title: 'Food Label Analyzer',

      // Hides the red "DEBUG" banner in the top-right corner
      debugShowCheckedModeBanner: false,

      // App-wide colour theme built around teal
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.teal,
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),

      // The first screen the user sees
      home: const HomeScreen(),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// HOME SCREEN  (StatefulWidget – holds the picked image, which can change)
//
// StatefulWidget is used here because the screen needs to remember the image
// the user picked and redraw itself when a new image arrives.
// ─────────────────────────────────────────────────────────────────────────────

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  // createState() links this widget to its mutable state object.
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

// The underscore (_) makes _HomeScreenState private to this file.
class _HomeScreenState extends State<HomeScreen> {
  // ── State variables ──────────────────────────────────────────────────────

  // _pickedImage holds the file path of the image the user chose.
  // It starts as null (no image chosen yet).
  File? _pickedImage;

  // _isLoading is true while we are waiting for the picker to return.
  // We use it to show a spinner so the UI does not feel frozen.
  bool _isLoading = false;

  // _rawOcrText stores everything ML Kit found in the image as one string.
  // It is null before the user taps Analyze.
  String? _rawOcrText;

  // _blockCount tells us how many separate text blocks ML Kit detected.
  // A "block" is one coherent section of text (e.g. a column on the label).
  int _blockCount = 0;

  // _isAnalyzing is true only while OCR is running.
  bool _isAnalyzing = false;

  // _rebuiltRows holds the output of rebuildRows():
  // one LabelRow per horizontal line in the label, sorted top-to-bottom.
  // It is empty before the user taps Analyze.
  List<LabelRow> _rebuiltRows = [];

  // _parsed holds the two parsed fields (calories, protein).
  // It is null before Analyze runs.
  ParsedLabel? _parsed;

  // ImagePicker is the object from the image_picker package that
  // actually opens the camera or gallery dialog.
  final ImagePicker _picker = ImagePicker();

  // TextRecognizer is the ML Kit object that reads text from an image.
  // Script.latin means it will recognise Latin-alphabet text (English, etc.).
  // Created once and reused - creating it is slightly expensive.
  final TextRecognizer _textRecognizer =
      TextRecognizer(script: TextRecognitionScript.latin);

  // ── Core method ──────────────────────────────────────────────────────────

  /// Opens either the camera or the gallery depending on [source].
  ///
  /// [source] is either ImageSource.camera or ImageSource.gallery.
  Future<void> _pickImage(ImageSource source) async {
    // Show the loading spinner while waiting for the user to pick.
    setState(() => _isLoading = true);

    try {
      // pickImage() opens the camera / gallery.
      // imageQuality: 85 slightly compresses the image to save memory.
      // It returns null if the user cancels without picking anything.
      final XFile? pickedFile = await _picker.pickImage(
        source: source,
        imageQuality: 85,
      );

      // If the user cancelled picking, do nothing.
      if (pickedFile == null) return;

      // Open cropping screen so the user can crop to the nutrition table
      final CroppedFile? croppedFile = await ImageCropper().cropImage(
        sourcePath: pickedFile.path,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop Nutrition Table',
            toolbarColor: Colors.teal,
            toolbarWidgetColor: Colors.white,
            initAspectRatio: CropAspectRatioPreset.original,
            lockAspectRatio: false,
          ),
          IOSUiSettings(
            title: 'Crop Nutrition Table',
          ),
        ],
      );

      // If user cancelled cropping, do nothing
      if (croppedFile == null) return;

      // Update state with cropped image only and reset previous OCR results
      setState(() {
        _pickedImage = File(croppedFile.path);
        _rawOcrText = null;
        _blockCount = 0;
        _rebuiltRows = [];
        _parsed = null;
      });
    } catch (e) {
      // If something goes wrong (e.g. camera permission denied),
      // show a snackbar with the error message instead of crashing.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not pick image: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      // Always hide the spinner when done, even if an error occurred.
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── OCR method ───────────────────────────────────────────────────────────

  /// Runs ML Kit OCR on [_pickedImage], rebuilds rows, parses nutrition values.
  Future<void> _runOcr() async {
    // Guard: do nothing if there is no image yet.
    if (_pickedImage == null) return;

    // Clear previous results and show the spinner.
    setState(() {
      _isAnalyzing  = true;
      _rawOcrText   = null;
      _blockCount   = 0;
      _rebuiltRows  = [];
      _parsed       = null;
    });

    try {
      // ── Step 3 work: run ML Kit OCR ─────────────────────────────────────

      // InputImage.fromFile() converts our File into the format ML Kit expects.
      final InputImage inputImage = InputImage.fromFile(_pickedImage!);

      // processImage() does the actual OCR.  'await' pauses until it is done.
      final RecognizedText recognizedText =
          await _textRecognizer.processImage(inputImage);

      // Join all block texts to show the raw OCR dump (Step 3 display).
      final String combined = recognizedText.blocks
          .map((block) => block.text)
          .join('\n\n');

      // ── Step 4 work: rebuild rows + parse ───────────────────────────────

      // rebuildRows() groups every OCR word by its y-position bounding box
      // and sorts them left-to-right within each row.
      // We pass the full RecognizedText so it can iterate TextElements.
      final List<LabelRow> rows = rebuildRows(recognizedText);

      // parseLabel() runs regex patterns over the rebuilt rows.
      // It returns null for any field it cannot positively identify.
      final ParsedLabel parsed = parseLabel(rows);

      // Store everything in state so build() can display it.
      setState(() {
        _rawOcrText  = combined.isEmpty ? '(No text detected)' : combined;
        _blockCount  = recognizedText.blocks.length;
        _rebuiltRows = rows;
        _parsed      = parsed;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('OCR failed: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isAnalyzing = false);
    }
  }

  // ── Helper: builds the OCR result widgets ────────────────────────────────

  /// Returns a list of widgets that display the raw OCR text and block count.
  /// Called from build() only when _rawOcrText is not null.
  List<Widget> _buildOcrResultWidgets() {
    // Check if none of calories, protein, fat, or carbs were found
    final bool noCoreNutritionFound = _parsed != null &&
        _parsed!.calories == null &&
        _parsed!.protein == null &&
        _parsed!.fat == null &&
        _parsed!.carbohydrates == null;

    return [
      if (noCoreNutritionFound) ...[
        const SizedBox(height: 16),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.amber.shade50,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.amber.shade400, width: 1.5),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline,
                color: Colors.amber.shade900,
                size: 24,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  "We couldn't find readable nutrition information. Try taking a clearer photo.",
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.amber.shade900,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],

      const SizedBox(height: 24),

      // Row with a label and the block count badge.
      Row(
        children: [
          const Text(
            'Raw OCR Text',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const Spacer(),
          // Badge showing the number of text blocks.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              // Uses the app's primary teal colour.
              color: Colors.teal.shade100,
              borderRadius: BorderRadius.circular(12),
            ),
            // _blockCount: how many TextBlock objects ML Kit returned.
            child: Text(
              '$_blockCount block${_blockCount == 1 ? '' : 's'}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.teal.shade800,
              ),
            ),
          ),
        ],
      ),

      const SizedBox(height: 8),

      // Scrollable box containing the raw text.
      // ConstrainedBox limits the height so it does not take over the screen.
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 300),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.grey.shade100,
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(8),
          ),
          // SingleChildScrollView makes the text box scrollable vertically.
          child: SingleChildScrollView(
            child: SelectableText(
              // SelectableText lets the user long-press to copy the OCR text.
              _rawOcrText!,
              style: const TextStyle(
                fontFamily: 'monospace', // monospace makes raw text easier to read
                fontSize: 13,
              ),
            ),
          ),
        ),
      ),

      const SizedBox(height: 8),
      const Text(
        'Raw OCR dump above — words in ML Kit block order.',
        textAlign: TextAlign.center,
        style: TextStyle(color: Colors.grey, fontStyle: FontStyle.italic, fontSize: 12),
      ),

      // ── Rebuilt rows section ───────────────────────────────────────────
      if (_rebuiltRows.isNotEmpty) ..._buildRebuiltRowsWidgets(),

      // ── Parsed values section ──────────────────────────────────────────
      if (_parsed != null) ..._buildParsedValuesWidgets(),
    ];
  }

  // ── Helper: rebuilt rows display ─────────────────────────────────────────

  /// Shows the bounding-box–sorted rows so we can visually verify the
  /// row rebuilder is working correctly before trusting the parser output.
  List<Widget> _buildRebuiltRowsWidgets() {
    return [
      const SizedBox(height: 24),
      const Text(
        'Rebuilt Rows (sorted by position)',
        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
      ),
      const SizedBox(height: 4),
      const Text(
        'Each line = one horizontal row rebuilt from bounding boxes.',
        style: TextStyle(color: Colors.grey, fontSize: 12),
      ),
      const SizedBox(height: 8),

      // ConstrainedBox caps height so the list does not push everything off screen.
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 260),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.blue.shade50,
            border: Border.all(color: Colors.blue.shade200),
            borderRadius: BorderRadius.circular(8),
          ),
          // ListView.builder renders only the visible rows – efficient for long labels.
          child: ListView.builder(
            // shrinkWrap=true lets ListView measure its own height inside the Column.
            shrinkWrap: true,
            // NeverScrollableScrollPhysics is used because the OUTER
            // SingleChildScrollView already handles scrolling.
            // The ConstrainedBox above provides the bounded height needed.
            physics: const ClampingScrollPhysics(),
            itemCount: _rebuiltRows.length,
            itemBuilder: (context, index) {
              final row = _rebuiltRows[index];
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Row number badge (helpful for debugging)
                    Text(
                      '${index + 1}. ',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.blue.shade400,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    // The rebuilt row text.
                    Expanded(
                      child: Text(
                        row.text,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ];
  }

  // ── Helper: parsed values display ────────────────────────────────────────

  /// Shows each parsed nutrition field as a labelled card.
  /// If a field is null (not found), shows "not found" in grey — never a blank.
  List<Widget> _buildParsedValuesWidgets() {
    final parsed = _parsed!; // safe: only called when _parsed != null

    return [
      const SizedBox(height: 24),
      const Text(
        'Parsed Values (per 100 g)',
        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
      ),
      const SizedBox(height: 4),
      const Text(
        'Extracted by deterministic label-anchored regex — no guessing.',
        style: TextStyle(color: Colors.grey, fontSize: 12),
      ),
      const SizedBox(height: 12),

      // Energy / Calories
      _parsedFieldCard(
        label: 'Calories / Energy',
        icon: Icons.local_fire_department_outlined,
        field: parsed.calories,
      ),
      const SizedBox(height: 8),

      // Protein
      _parsedFieldCard(
        label: 'Protein',
        icon: Icons.fitness_center_outlined,
        field: parsed.protein,
      ),
      const SizedBox(height: 8),

      // Total Fat
      _parsedFieldCard(
        label: 'Total Fat',
        icon: Icons.opacity_outlined,
        field: parsed.fat,
      ),
      const SizedBox(height: 8),

      // Saturated Fat
      _parsedFieldCard(
        label: 'Saturated Fat',
        icon: Icons.water_drop_outlined,
        field: parsed.saturatedFat,
      ),
      const SizedBox(height: 8),

      // Trans Fat
      _parsedFieldCard(
        label: 'Trans Fat',
        icon: Icons.remove_circle_outline,
        field: parsed.transFat,
      ),
      const SizedBox(height: 8),

      // Carbohydrates
      _parsedFieldCard(
        label: 'Carbohydrates',
        icon: Icons.grain_outlined,
        field: parsed.carbohydrates,
      ),
      const SizedBox(height: 8),

      // Total Sugars
      _parsedFieldCard(
        label: 'Total Sugars',
        icon: Icons.cookie_outlined,
        field: parsed.sugars,
      ),
      const SizedBox(height: 8),

      // Dietary Fibre
      _parsedFieldCard(
        label: 'Dietary Fibre',
        icon: Icons.eco_outlined,
        field: parsed.fibre,
      ),
      const SizedBox(height: 8),

      // Sodium
      _parsedFieldCard(
        label: 'Sodium',
        icon: Icons.soup_kitchen_outlined,
        field: parsed.sodium,
      ),

      const SizedBox(height: 8),
      const Text(
        'Missing fields are displayed as "not found". Flagged values require review.',
        textAlign: TextAlign.center,
        style: TextStyle(color: Colors.grey, fontStyle: FontStyle.italic, fontSize: 12),
      ),
    ];
  }

  /// Builds one card for a single parsed nutrition field.
  ///
  /// [label] – human-readable field name  (e.g. "Calories / Energy")
  /// [icon]  – Material icon to show on the left
  /// [field] – the ParsedField result, or null if not found
  Widget _parsedFieldCard({
    required String label,
    required IconData icon,
    required ParsedField? field,
  }) {
    final bool found = field != null;
    final bool needsReview = field?.needsReview ?? false;

    Color cardBg = Colors.grey.shade100;
    Color cardBorder = Colors.grey.shade300;
    Color iconColor = Colors.grey;

    if (found) {
      if (needsReview) {
        cardBg = const Color(0xFFFFF8E1); // Warm amber
        cardBorder = Colors.orange.shade400;
        iconColor = Colors.orange.shade800;
      } else {
        cardBg = Colors.teal.shade50;
        cardBorder = Colors.teal.shade200;
        iconColor = Colors.teal;
      }
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: cardBg,
        border: Border.all(
          color: cardBorder,
          width: needsReview ? 1.5 : 1.0,
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Icon on the left
          Padding(
            padding: const EdgeInsets.only(top: 4.0),
            child: Icon(
              needsReview ? Icons.warning_amber_rounded : icon,
              color: iconColor,
              size: 28,
            ),
          ),
          const SizedBox(width: 12),

          // Content column
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header row: Field label + Review badge (if flagged)
                Row(
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 13,
                        color: Colors.black54,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const Spacer(),
                    if (needsReview)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade100,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.orange.shade400),
                        ),
                        child: Text(
                          'NEEDS REVIEW',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: Colors.orange.shade900,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),

                if (found) ...[
                  // The value and unit (e.g. "250 kcal")
                  Text(
                    '${field.value} ${field.unit}'.trim(),
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: needsReview ? Colors.orange.shade900 : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 2),
                  // Source line
                  Text(
                    'From: "${field.source}"',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Colors.grey,
                      fontStyle: FontStyle.italic,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),

                  // Review explanation note if review is needed
                  if (needsReview && field.reviewNote != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Text(
                        field.reviewNote!,
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.orange.shade900,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ] else ...[
                  const Text(
                    'not found',
                    style: TextStyle(
                      fontSize: 16,
                      color: Colors.grey,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Lifecycle ────────────────────────────────────────────────────────────

  @override
  void dispose() {
    // dispose() is called when this screen is removed from the widget tree.
    // We MUST close the TextRecognizer to free ML Kit resources.
    _textRecognizer.close();
    super.dispose();
  }

  // ── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // ── App Bar ───────────────────────────────────────────────────────────
      appBar: AppBar(
        title: const Text('Food Label Analyzer'),
        centerTitle: true,
        elevation: 1,
      ),

      // ── Body ─────────────────────────────────────────────────────────────
      body: SingleChildScrollView(
        // SingleChildScrollView lets the page scroll if the image is tall.
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Header icon + text ──────────────────────────────────────
            const SizedBox(height: 16),
            Icon(
              Icons.document_scanner_outlined,
              size: 72,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              'Scan a Food Label',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Take a photo or pick one from your gallery.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey),
            ),

            const SizedBox(height: 32),

            // ── Buttons row ─────────────────────────────────────────────
            // Row places the two buttons side by side.
            Row(
              children: [
                // Expanded makes each button fill half the row width.
                Expanded(
                  child: ElevatedButton.icon(
                    // Tapping this calls _pickImage with the gallery source.
                    onPressed: _isLoading
                        ? null // Disable button while loading
                        : () => _pickImage(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Gallery'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      textStyle: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),

                // Gap between the two buttons
                const SizedBox(width: 16),

                Expanded(
                  child: ElevatedButton.icon(
                    // Tapping this calls _pickImage with the camera source.
                    onPressed: _isLoading
                        ? null // Disable button while loading
                        : () => _pickImage(ImageSource.camera),
                    icon: const Icon(Icons.camera_alt_outlined),
                    label: const Text('Camera'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      textStyle: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 32),

            // ── Image area ──────────────────────────────────────────────
            // Show a spinner, the picked image, or a placeholder depending
            // on the current state.
            _isLoading
                // While loading: spinning circle in the centre
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(40.0),
                      child: CircularProgressIndicator(),
                    ),
                  )
                : _pickedImage != null
                    // Image chosen: display it with a rounded border
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text(
                            'Chosen Image',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 8),
                          ClipRRect(
                            // ClipRRect rounds the image corners by 12 px.
                            borderRadius: BorderRadius.circular(12),
                            child: Image.file(
                              // Image.file() displays a File object as an image.
                              _pickedImage!,
                              fit: BoxFit.contain,
                            ),
                          ),
                          const SizedBox(height: 16),

                          // ── Analyze button ──────────────────────────────
                          // Only shown when an image is loaded.
                          // Disabled (_isAnalyzing check) while OCR is running.
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: _isAnalyzing ? null : _runOcr,
                              icon: _isAnalyzing
                                  // Tiny spinner inside the button while OCR runs.
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.text_snippet_outlined),
                              label: Text(
                                _isAnalyzing ? 'Running OCR...' : 'Analyze Label',
                              ),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                textStyle: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),

                          // ── OCR results ──────────────────────────────────
                          // _buildOcrResultWidgets() returns the raw-text box.
                          // The spread operator (...) inserts all those widgets
                          // into this Column as if they were listed here directly.
                          if (_rawOcrText != null) ..._buildOcrResultWidgets(),
                        ],
                      )
                    // No image yet: placeholder box
                    : Container(
                        height: 220,
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: Colors.grey.shade300,
                            width: 2,
                          ),
                          borderRadius: BorderRadius.circular(12),
                          color: Colors.grey.shade50,
                        ),
                        child: const Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.image_outlined,
                              size: 56,
                              color: Colors.grey,
                            ),
                            SizedBox(height: 8),
                            Text(
                              'No image selected yet',
                              style: TextStyle(color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
          ],
        ),
      ),
    );
  }
}


