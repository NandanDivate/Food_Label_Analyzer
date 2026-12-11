// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/main.dart
//
// PURPOSE:
//   Material 3 entry point, local demo auth gate, Scan & History tabs,
//   image picker/cropper, ML Kit OCR, collapsible result sections, editable
//   nutrition cards, observations, verdict card, allergens, and collapsed Debug.
// ─────────────────────────────────────────────────────────────────────────────

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';

import 'barcode_lookup.dart';
import 'compare_screen.dart';
import 'gemini_fallback.dart';
import 'history_db.dart';
import 'ingredient_analyzer.dart';
import 'label_parser.dart';
import 'login_screen.dart';
import 'nutrition_rules.dart';
import 'theme.dart';

void main() {
  runApp(const FoodLabelAnalyzerApp());
}

class FoodLabelAnalyzerApp extends StatelessWidget {
  final ThemeMode themeMode;

  const FoodLabelAnalyzerApp({
    super.key,
    this.themeMode = ThemeMode.system,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Food Label Analyzer',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      home: const _AuthGate(),
    );
  }
}

class _AuthGate extends StatefulWidget {
  const _AuthGate();

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  String? _activeUser;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _restoreSession();
  }

  Future<void> _restoreSession() async {
    try {
      final user = await HistoryDb.instance.getActiveDemoUser();
      if (mounted) {
        setState(() {
          _activeUser = user;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _logout() async {
    try {
      await HistoryDb.instance.setActiveDemoUser(null);
    } catch (_) {}
    if (mounted) setState(() => _activeUser = null);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_activeUser == null) {
      return LoginScreen(
        onAuthenticated: (username) => setState(() => _activeUser = username),
      );
    }
    return HomeScreen(username: _activeUser!, onLogout: _logout);
  }
}

class HomeScreen extends StatefulWidget {
  final String username;
  final VoidCallback? onLogout;

  const HomeScreen({
    super.key,
    this.username = 'Guest',
    this.onLogout,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedNavIndex = 0;

  File? _pickedImage;
  bool _isLoading = false;
  bool _isAnalyzing = false;

  String? _rawOcrText;
  int _blockCount = 0;
  List<LabelRow> _rebuiltRows = [];
  ParsedLabel? _parsed;
  IngredientAnalysis? _ingredientAnalysis;
  bool _showPerServing = false;

  List<ScanRecord> _history = [];
  int? _activeScanId;
  String? _activeProductName;
  DateTime? _activeCreatedAt;
  bool _isRunningAi = false;
  String? _geminiApiKey;

  final ImagePicker _picker = ImagePicker();
  final TextRecognizer _textRecognizer =
      TextRecognizer(script: TextRecognitionScript.latin);
  final BarcodeScanner _barcodeScanner = BarcodeScanner();

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    try {
      final scans = await HistoryDb.instance.getAllScans();
      final key = await HistoryDb.instance.getGeminiApiKey();
      if (mounted) {
        setState(() {
          _history = scans;
          _geminiApiKey = key;
        });
      }
    } catch (_) {
      // Ignore in widget tests where platform SQLite channel is unavailable.
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    final scheme = Theme.of(context).colorScheme;
    setState(() => _isLoading = true);

    try {
      final XFile? pickedFile = await _picker.pickImage(
        source: source,
        imageQuality: 85,
      );
      if (pickedFile == null) return;

      final CroppedFile? croppedFile = await ImageCropper().cropImage(
        sourcePath: pickedFile.path,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop Nutrition Table',
            toolbarColor: scheme.primary,
            toolbarWidgetColor: scheme.onPrimary,
            initAspectRatio: CropAspectRatioPreset.original,
            lockAspectRatio: false,
          ),
          IOSUiSettings(title: 'Crop Nutrition Table'),
        ],
      );
      if (croppedFile == null) return;

      setState(() {
        _pickedImage = File(croppedFile.path);
        _rawOcrText = null;
        _blockCount = 0;
        _rebuiltRows = [];
        _parsed = null;
        _ingredientAnalysis = null;
        _showPerServing = false;
        _activeScanId = null;
        _activeProductName = null;
        _activeCreatedAt = null;
      });
    } catch (e) {
      if (mounted) _showErrorSnack('Could not pick image: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _runOcr() async {
    if (_pickedImage == null) return;

    setState(() {
      _isAnalyzing = true;
      _rawOcrText = null;
      _blockCount = 0;
      _rebuiltRows = [];
      _parsed = null;
      _ingredientAnalysis = null;
      _showPerServing = false;
      _activeScanId = null;
      _activeProductName = null;
      _activeCreatedAt = null;
    });

    try {
      final inputImage = InputImage.fromFile(_pickedImage!);
      final recognizedText = await _textRecognizer.processImage(inputImage);
      final String combined =
          recognizedText.blocks.map((block) => block.text).join('\n\n');

      final List<LabelRow> rows = rebuildRows(recognizedText);
      final ParsedLabel parsed = parseLabel(rows);
      final String ocrDump =
          combined.isEmpty ? '(No text detected)' : combined;

      setState(() {
        _rawOcrText = ocrDump;
        _blockCount = recognizedText.blocks.length;
        _rebuiltRows = rows;
        _parsed = parsed;
        _ingredientAnalysis = analyzeIngredients(ocrDump);
      });
    } catch (e) {
      if (mounted) _showErrorSnack('OCR failed: $e');
    } finally {
      if (mounted) setState(() => _isAnalyzing = false);
    }
  }

  Future<void> _scanIngredientsPhoto() async {
    final scheme = Theme.of(context).colorScheme;
    final ImageSource? source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Camera (Ingredients)'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Gallery (Ingredients)'),
              onTap: () => Navigator.of(ctx).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;

    try {
      final XFile? picked =
          await _picker.pickImage(source: source, imageQuality: 85);
      if (picked == null) return;

      final CroppedFile? cropped = await ImageCropper().cropImage(
        sourcePath: picked.path,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop Ingredients List',
            toolbarColor: scheme.primary,
            toolbarWidgetColor: scheme.onPrimary,
            initAspectRatio: CropAspectRatioPreset.original,
            lockAspectRatio: false,
          ),
          IOSUiSettings(title: 'Crop Ingredients List'),
        ],
      );
      if (cropped == null) return;

      final recognized = await _textRecognizer
          .processImage(InputImage.fromFile(File(cropped.path)));
      final text = recognized.blocks.map((b) => b.text).join('\n').trim();
      if (!mounted) return;
      setState(() => _ingredientAnalysis = analyzeIngredients(text));
    } catch (e) {
      if (mounted) _showErrorSnack('Could not scan ingredients: $e');
    }
  }

  Future<bool> _configureGeminiKey() async {
    final String? entered = await showDialog<String>(
      context: context,
      builder: (_) => _PromptDialog(
        title: 'Gemini API Key (Local Only)',
        initialValue: _geminiApiKey ?? '',
        labelText: 'API Key',
        hintText: 'Paste key from aistudio.google.com (leave blank to clear)',
        helperFooter:
            'Stored locally on-device. Used only when you tap Gemini Fallback.',
      ),
    );
    if (entered == null) return false;

    await HistoryDb.instance.setGeminiApiKey(entered);
    final saved = await HistoryDb.instance.getGeminiApiKey();
    if (mounted) {
      setState(() => _geminiApiKey = saved);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved == null
                ? 'Gemini API key cleared'
                : 'Gemini API key saved locally',
          ),
        ),
      );
    }
    return saved != null;
  }

  Future<void> _runGeminiFallback() async {
    if (_pickedImage == null || _parsed == null || _rawOcrText == null) return;

    if (_geminiApiKey == null) {
      final hasKey = await _configureGeminiKey();
      if (!hasKey || _geminiApiKey == null) return;
    }

    setState(() => _isRunningAi = true);
    try {
      final result = await runGeminiFallback(
        apiKey: _geminiApiKey!,
        croppedImage: _pickedImage!,
        rawOcrText: _rawOcrText!,
        existing: _parsed!,
      );
      if (!mounted) return;
      setState(() => _parsed = result.merged);

      if (_activeScanId != null) {
        await HistoryDb.instance.updateScan(
          ScanRecord(
            id: _activeScanId,
            productName: _activeProductName ?? 'Scanned Label',
            createdAt: _activeCreatedAt ?? DateTime.now(),
            rawOcrText: _rawOcrText!,
            imagePath: _pickedImage?.path,
            parsed: result.merged,
          ),
        );
        await _loadHistory();
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.fieldsAdded > 0
                  ? 'Gemini filled ${result.fieldsAdded} missing field(s) — marked NEEDS REVIEW.'
                  : 'Gemini found no additional readable per-100 g values.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) _showErrorSnack('$e');
    } finally {
      if (mounted) setState(() => _isRunningAi = false);
    }
  }

  Future<void> _saveCurrentScan() async {
    if (_parsed == null || _rawOcrText == null) return;

    final String? enteredName = await showDialog<String>(
      context: context,
      builder: (_) => _PromptDialog(
        title: _activeScanId == null ? 'Save Scan' : 'Update Saved Scan',
        initialValue: _activeProductName ?? '',
        labelText: 'Product name',
        hintText: 'e.g. Britannia Marie Gold',
        textCapitalization: TextCapitalization.words,
      ),
    );
    if (enteredName == null) return;

    final String name = enteredName.isEmpty ? 'Scanned Label' : enteredName;
    final DateTime createdAt = _activeCreatedAt ?? DateTime.now();
    final record = ScanRecord(
      id: _activeScanId,
      productName: name,
      createdAt: createdAt,
      rawOcrText: _rawOcrText!,
      imagePath: _pickedImage?.path,
      parsed: _parsed!,
    );

    if (_activeScanId == null) {
      final newId = await HistoryDb.instance.insertScan(record);
      setState(() {
        _activeScanId = newId;
        _activeProductName = name;
        _activeCreatedAt = createdAt;
      });
    } else {
      await HistoryDb.instance.updateScan(record);
      setState(() => _activeProductName = name);
    }

    await _loadHistory();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved "$name" to local history')),
      );
    }
  }

  void _loadHistoryRecord(ScanRecord record) {
    File? loadedImage;
    if (record.imagePath != null) {
      final f = File(record.imagePath!);
      if (f.existsSync()) loadedImage = f;
    }

    setState(() {
      _pickedImage = loadedImage;
      _rawOcrText = record.rawOcrText;
      _blockCount = 0;
      _rebuiltRows = [];
      _parsed = record.parsed;
      _ingredientAnalysis = analyzeIngredients(record.rawOcrText);
      _activeScanId = record.id;
      _activeProductName = record.productName;
      _activeCreatedAt = record.createdAt;
      _selectedNavIndex = 0;
    });
  }

  Future<void> _deleteHistoryRecord(ScanRecord record) async {
    if (record.id == null) return;
    await HistoryDb.instance.deleteScan(record.id!);
    if (_activeScanId == record.id) {
      setState(() {
        _activeScanId = null;
        _activeProductName = null;
        _activeCreatedAt = null;
      });
    }
    await _loadHistory();
  }

  Future<void> _editField({
    required String label,
    required String defaultUnit,
    required ParsedField? current,
    required ParsedLabel Function(ParsedField? updated) applyEdit,
  }) async {
    final String? savedValue = await showDialog<String>(
      context: context,
      builder: (_) => _PromptDialog(
        title: 'Edit $label',
        initialValue: current?.value ?? '',
        labelText: 'Value per 100 g ($defaultUnit)',
        hintText: 'e.g. 12.5 or <0.1 (leave blank to clear)',
        keyboardType: const TextInputType.numberWithOptions(
          decimal: true,
          signed: true,
        ),
        helperFooter: current != null && current.source.isNotEmpty
            ? 'Source: "${current.source}"'
            : null,
        validator: (raw) {
          if (raw.isEmpty) return null;
          final cleaned = raw.replaceFirst(RegExp(r'^<\s*'), '');
          if (double.tryParse(cleaned) == null) {
            return 'Enter a valid number (e.g. 12.5 or <0.1)';
          }
          return null;
        },
      ),
    );
    if (savedValue == null) return;

    final ParsedField? nextField = savedValue.isEmpty
        ? null
        : ParsedField(
            value: savedValue,
            unit: current?.unit ?? defaultUnit,
            source: current?.source ?? 'Manual entry',
            isEdited: true,
          );

    final revalidated = validateParsedLabel(applyEdit(nextField));
    setState(() => _parsed = revalidated);

    if (_activeScanId != null && _rawOcrText != null) {
      await HistoryDb.instance.updateScan(
        ScanRecord(
          id: _activeScanId,
          productName: _activeProductName ?? 'Scanned Label',
          createdAt: _activeCreatedAt ?? DateTime.now(),
          rawOcrText: _rawOcrText!,
          imagePath: _pickedImage?.path,
          parsed: revalidated,
        ),
      );
      await _loadHistory();
    }
  }

  /// Scans a barcode photo via ML Kit (or accepts manual barcode entry) and
  /// looks up per-100 g nutrition facts on Open Food Facts.
  Future<void> _scanBarcode() async {
    final String? action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Camera (Barcode Photo)'),
              onTap: () => Navigator.of(ctx).pop('camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Gallery (Barcode Photo)'),
              onTap: () => Navigator.of(ctx).pop('gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.dialpad_outlined),
              title: const Text('Enter Barcode Number'),
              onTap: () => Navigator.of(ctx).pop('manual'),
            ),
          ],
        ),
      ),
    );
    if (action == null) return;

    String? barcodeValue;
    try {
      if (action == 'manual') {
        if (!mounted) return;
        barcodeValue = await showDialog<String>(
          context: context,
          builder: (_) => const _PromptDialog(
            title: 'Enter Product Barcode',
            initialValue: '',
            labelText: 'EAN / UPC Barcode',
            hintText: 'e.g. 8901058000085',
            keyboardType: TextInputType.number,
          ),
        );
        if (barcodeValue == null || barcodeValue.trim().isEmpty) return;
      } else {
        final src = action == 'camera' ? ImageSource.camera : ImageSource.gallery;
        final XFile? picked = await _picker.pickImage(source: src, imageQuality: 85);
        if (picked == null) return;

        setState(() => _isLoading = true);
        final barcodes = await _barcodeScanner
            .processImage(InputImage.fromFile(File(picked.path)));
        barcodeValue = barcodes
            .map((b) => b.rawValue?.trim() ?? '')
            .firstWhere((v) => v.isNotEmpty, orElse: () => '');
        if (barcodeValue.isEmpty) {
          if (mounted) _showErrorSnack('No readable barcode found in that photo.');
          return;
        }
      }

      setState(() => _isLoading = true);
      final result = await lookupOpenFoodFacts(barcodeValue);
      if (!mounted) return;

      setState(() {
        _pickedImage = null;
        _rawOcrText = result.rawSummary;
        _blockCount = 0;
        _rebuiltRows = [];
        _parsed = result.parsed;
        _ingredientAnalysis = (result.ingredientsText != null &&
                result.ingredientsText!.isNotEmpty)
            ? analyzeIngredients('Ingredients: ${result.ingredientsText!}')
            : null;
        _showPerServing = false;
        _activeScanId = null;
        _activeProductName = result.productName;
        _activeCreatedAt = null;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Loaded "${result.productName}" (#${result.barcode})'),
        ),
      );
    } catch (e) {
      if (mounted) _showErrorSnack('$e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showErrorSnack(String message) {
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: TextStyle(color: scheme.onError)),
        backgroundColor: scheme.error,
      ),
    );
  }

  @override
  void dispose() {
    _textRecognizer.close();
    _barcodeScanner.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Food Label Analyzer'),
        actions: [
          if (widget.onLogout != null)
            IconButton(
              icon: const Icon(Icons.logout),
              tooltip: 'Sign out (${widget.username})',
              onPressed: widget.onLogout,
            ),
        ],
      ),
      body: SafeArea(
        child: AnimatedSwitcher(
          duration: AppDurations.short,
          child: _selectedNavIndex == 0
              ? _buildScanTab(context)
              : _buildHistoryTab(context),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedNavIndex,
        onDestinationSelected: (index) =>
            setState(() => _selectedNavIndex = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.document_scanner_outlined),
            selectedIcon: Icon(Icons.document_scanner),
            label: 'Scan',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history),
            label: 'History',
          ),
        ],
      ),
    );
  }

  Widget _buildScanTab(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return SingleChildScrollView(
      key: const ValueKey('scan'),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              Text(
                _activeProductName ?? 'New Label Scan',
                style: text.titleMedium?.copyWith(color: scheme.onSurface),
              ),
              Chip(
                avatar: Icon(
                  Icons.person_outline,
                  size: 16,
                  color: scheme.onSecondaryContainer,
                ),
                label: Text(
                  widget.username,
                  style: text.labelMedium?.copyWith(
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                backgroundColor: scheme.secondaryContainer,
                side: BorderSide.none,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          _buildHeroScanCard(context),

          if (_rawOcrText != null) ..._buildResultsArea(context),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _buildHeroScanCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final bool stackButtons = MediaQuery.textScalerOf(context).scale(1.0) > 1.35;

    return Card(
      elevation: 2,
      color: scheme.surfaceContainerLow,
      shape: AppTheme.outlinedCardShape(scheme, radius: AppRadii.hero),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: AnimatedSwitcher(
          duration: AppDurations.short,
          child: _isLoading
              ? const Padding(
                  key: ValueKey('loading'),
                  padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
                  child: Center(child: CircularProgressIndicator()),
                )
              : Column(
                  key: ValueKey(_pickedImage?.path ?? 'empty'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_pickedImage == null) ...[
                      Center(
                        child: Container(
                          padding: const EdgeInsets.all(AppSpacing.lg),
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.document_scanner_outlined,
                            size: 42,
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        'Scan a Food Label',
                        textAlign: TextAlign.center,
                        style: text.headlineSmall?.copyWith(
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Snap or pick a packet photo, crop tightly to the nutrition table, then analyze.',
                        textAlign: TextAlign.center,
                        style: text.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ] else ...[
                      Text(
                        'Cropped Nutrition Table',
                        style: text.titleSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 220),
                          child: Image.file(_pickedImage!, fit: BoxFit.contain),
                        ),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.lg),
                    if (stackButtons) ...[
                      OutlinedButton.icon(
                        onPressed: _isLoading
                            ? null
                            : () => _pickImage(ImageSource.gallery),
                        icon: const Icon(Icons.photo_library_outlined),
                        label: const Text('Gallery'),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      ElevatedButton.icon(
                        onPressed: _isLoading
                            ? null
                            : () => _pickImage(ImageSource.camera),
                        icon: const Icon(Icons.camera_alt_outlined),
                        label: const Text('Camera'),
                      ),
                    ] else
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _isLoading
                                  ? null
                                  : () => _pickImage(ImageSource.gallery),
                              icon: const Icon(Icons.photo_library_outlined),
                              label: const Text('Gallery'),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: _isLoading
                                  ? null
                                  : () => _pickImage(ImageSource.camera),
                              icon: const Icon(Icons.camera_alt_outlined),
                              label: const Text('Camera'),
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: AppSpacing.sm),
                    OutlinedButton.icon(
                      onPressed:
                          _isLoading || _isAnalyzing ? null : _scanBarcode,
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Scan Barcode (Open Food Facts)'),
                    ),
                    if (_pickedImage != null) ...[
                      const SizedBox(height: AppSpacing.md),
                      FilledButton.icon(
                        onPressed: _isAnalyzing ? null : _runOcr,
                        icon: _isAnalyzing
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: scheme.onPrimary,
                                ),
                              )
                            : const Icon(Icons.text_snippet_outlined),
                        label: Text(
                          _isAnalyzing ? 'Running OCR...' : 'Analyze Label',
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }

  List<Widget> _buildResultsArea(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final parsed = _parsed;

    final bool noCoreNutritionFound = parsed != null &&
        parsed.calories == null &&
        parsed.protein == null &&
        parsed.fat == null &&
        parsed.carbohydrates == null;

    final bool hasMissingFields = parsed != null &&
        (parsed.calories == null ||
            parsed.protein == null ||
            parsed.fat == null ||
            parsed.saturatedFat == null ||
            parsed.transFat == null ||
            parsed.carbohydrates == null ||
            parsed.sugars == null ||
            parsed.fibre == null ||
            parsed.sodium == null);

    return [
      if (noCoreNutritionFound) ...[
        const SizedBox(height: AppSpacing.lg),
        Card(
          color: scheme.errorContainer,
          shape: AppTheme.outlinedCardShape(
            scheme,
            borderColor: scheme.error,
            borderWidth: 1.5,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, color: scheme.onErrorContainer),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    "We couldn't find readable nutrition information. Try taking a clearer photo.",
                    style: text.bodyMedium?.copyWith(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],

      if (parsed != null) ...[
        const SizedBox(height: AppSpacing.lg),
        _buildVerdictCard(context, parsed),
      ],

      if (_pickedImage != null && hasMissingFields) ...[
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _isRunningAi ? null : _runGeminiFallback,
                icon: _isRunningAi
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome_outlined),
                label: Text(
                  _isRunningAi
                      ? 'Running Gemini Fallback...'
                      : 'Fill Missing with Gemini (Opt-in)',
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            IconButton.outlined(
              onPressed: _isRunningAi ? null : _configureGeminiKey,
              tooltip: _geminiApiKey == null
                  ? 'Set Gemini API Key'
                  : 'Update / Clear Gemini API Key',
              icon: Icon(
                _geminiApiKey == null
                    ? Icons.key_off_outlined
                    : Icons.key_outlined,
              ),
            ),
          ],
        ),
      ],

      if (parsed != null) ...[
        const SizedBox(height: AppSpacing.lg),
        _CollapsibleSection(
          title: 'Observations',
          subtitle: 'Rule-based alerts per 100 g',
          initiallyExpanded: true,
          children: _buildObservationsChildren(context, parsed),
        ),
        const SizedBox(height: AppSpacing.md),
        _CollapsibleSection(
          title: 'Parsed Nutrition',
          subtitle: _showPerServing
              ? 'Per Serving (calculated) • Tap any card to edit per-100 g'
              : 'Per 100 g • Tap any card to edit',
          initiallyExpanded: true,
          children: _buildParsedFieldCards(context, parsed),
        ),
        const SizedBox(height: AppSpacing.md),
        _CollapsibleSection(
          title: 'Ingredients & Allergens',
          subtitle: 'Word-boundary allergen match',
          initiallyExpanded: true,
          children: _buildIngredientsChildren(context),
        ),
      ],

      const SizedBox(height: AppSpacing.md),
      _CollapsibleSection(
        title: 'Debug',
        subtitle:
            '$_blockCount OCR block${_blockCount == 1 ? '' : 's'} • ${_rebuiltRows.length} row${_rebuiltRows.length == 1 ? '' : 's'}',
        initiallyExpanded: false,
        children: _buildDebugChildren(context),
      ),

      if (parsed != null) ...[
        const SizedBox(height: AppSpacing.lg),
        FilledButton.tonalIcon(
          onPressed: _saveCurrentScan,
          icon: Icon(
            _activeScanId == null
                ? Icons.bookmark_add_outlined
                : Icons.bookmark_added_outlined,
          ),
          label: Text(
            _activeScanId == null
                ? 'Save Scan to History'
                : 'Saved as "${_activeProductName ?? 'Scanned Label'}" (Update)',
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Informational only — not medical advice. Always verify values on the physical label.',
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
      ],
    ];
  }

  Widget _buildVerdictCard(BuildContext context, ParsedLabel parsed) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final summary = summarizeConsumption(parsed);

    final (Color bg, Color fg, Color border, IconData icon) =
        switch (summary.verdict) {
      ConsumptionVerdict.goodChoice => (
          scheme.primaryContainer,
          scheme.onPrimaryContainer,
          scheme.primary,
          Icons.verified_outlined,
        ),
      ConsumptionVerdict.moderate => (
          scheme.secondaryContainer,
          scheme.onSecondaryContainer,
          scheme.secondary,
          Icons.balance_outlined,
        ),
      ConsumptionVerdict.limitIntake => (
          scheme.errorContainer,
          scheme.onErrorContainer,
          scheme.error,
          Icons.report_problem_outlined,
        ),
      ConsumptionVerdict.needsReview => (
          scheme.tertiaryContainer,
          scheme.onTertiaryContainer,
          scheme.tertiary,
          Icons.help_outline,
        ),
    };

    return Card(
      color: bg,
      shape: AppTheme.outlinedCardShape(
        scheme,
        borderColor: border,
        borderWidth: 1.4,
        radius: AppRadii.hero,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: fg, size: 28),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    summary.headline,
                    style: text.titleMedium?.copyWith(color: fg),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    summary.summaryText,
                    style: text.bodyMedium?.copyWith(color: fg),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    summary.basisNote,
                    style: text.bodySmall?.copyWith(
                      color: fg,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildObservationsChildren(
      BuildContext context, ParsedLabel parsed) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final observations = evaluateNutritionRules(parsed);

    if (observations.isEmpty) {
      return [
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Text(
            'No high-sugar/sodium/fat flags or protein/fibre highlights triggered.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ];
    }

    return observations.map((obs) {
      final isConcern = obs.severity == ObservationSeverity.concern;
      final bg = isConcern ? scheme.errorContainer : scheme.primaryContainer;
      final fg =
          isConcern ? scheme.onErrorContainer : scheme.onPrimaryContainer;
      final border = isConcern ? scheme.error : scheme.primary;

      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(color: border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                isConcern
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_outline,
                color: fg,
                size: 22,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(obs.title, style: text.titleSmall?.copyWith(color: fg)),
                    const SizedBox(height: AppSpacing.xs / 2),
                    Text(obs.reason, style: text.bodyMedium?.copyWith(color: fg)),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'Source: ${obs.source}',
                      style: text.bodySmall?.copyWith(
                        color: fg,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }).toList();
  }

  List<Widget> _buildParsedFieldCards(BuildContext context, ParsedLabel parsed) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    ParsedLabel copyWith({
      ParsedField? servingSize,
      ParsedField? calories,
      ParsedField? protein,
      ParsedField? fat,
      ParsedField? saturatedFat,
      ParsedField? transFat,
      ParsedField? carbohydrates,
      ParsedField? sugars,
      ParsedField? fibre,
      ParsedField? sodium,
      bool setServing = false,
      bool setCal = false,
      bool setPro = false,
      bool setFat = false,
      bool setSat = false,
      bool setTrans = false,
      bool setCarbs = false,
      bool setSugars = false,
      bool setFibre = false,
      bool setSodium = false,
    }) {
      return ParsedLabel(
        servingSize: setServing ? servingSize : parsed.servingSize,
        calories: setCal ? calories : parsed.calories,
        protein: setPro ? protein : parsed.protein,
        fat: setFat ? fat : parsed.fat,
        saturatedFat: setSat ? saturatedFat : parsed.saturatedFat,
        transFat: setTrans ? transFat : parsed.transFat,
        carbohydrates: setCarbs ? carbohydrates : parsed.carbohydrates,
        sugars: setSugars ? sugars : parsed.sugars,
        fibre: setFibre ? fibre : parsed.fibre,
        sodium: setSodium ? sodium : parsed.sodium,
      );
    }

    final specs = [
      (
        'Calories / Energy',
        Icons.local_fire_department_outlined,
        parsed.calories,
        'kcal',
        (ParsedField? f) => copyWith(calories: f, setCal: true),
      ),
      (
        'Protein',
        Icons.fitness_center_outlined,
        parsed.protein,
        'g',
        (ParsedField? f) => copyWith(protein: f, setPro: true),
      ),
      (
        'Total Fat',
        Icons.opacity_outlined,
        parsed.fat,
        'g',
        (ParsedField? f) => copyWith(fat: f, setFat: true),
      ),
      (
        'Saturated Fat',
        Icons.water_drop_outlined,
        parsed.saturatedFat,
        'g',
        (ParsedField? f) => copyWith(saturatedFat: f, setSat: true),
      ),
      (
        'Trans Fat',
        Icons.remove_circle_outline,
        parsed.transFat,
        'g',
        (ParsedField? f) => copyWith(transFat: f, setTrans: true),
      ),
      (
        'Carbohydrates',
        Icons.grain_outlined,
        parsed.carbohydrates,
        'g',
        (ParsedField? f) => copyWith(carbohydrates: f, setCarbs: true),
      ),
      (
        'Total Sugars',
        Icons.cookie_outlined,
        parsed.sugars,
        'g',
        (ParsedField? f) => copyWith(sugars: f, setSugars: true),
      ),
      (
        'Dietary Fibre',
        Icons.eco_outlined,
        parsed.fibre,
        'g',
        (ParsedField? f) => copyWith(fibre: f, setFibre: true),
      ),
      (
        'Sodium',
        Icons.soup_kitchen_outlined,
        parsed.sodium,
        'mg',
        (ParsedField? f) => copyWith(sodium: f, setSodium: true),
      ),
    ];

    final bool hasValidServing = parsed.servingSize != null &&
        scaleFieldForServing(
              const ParsedField(value: '100', unit: 'g', source: ''),
              parsed.servingSize,
            ) !=
            null;

    return [
      SegmentedButton<bool>(
        segments: [
          const ButtonSegment<bool>(
            value: false,
            label: Text('Per 100 g'),
          ),
          ButtonSegment<bool>(
            value: true,
            label: Text(
              parsed.servingSize != null
                  ? 'Per Serving (${parsed.servingSize!.value} ${parsed.servingSize!.unit})'
                  : 'Per Serving',
            ),
          ),
        ],
        selected: {_showPerServing},
        onSelectionChanged: (set) => setState(() => _showPerServing = set.first),
      ),
      const SizedBox(height: AppSpacing.sm),
      _parsedFieldCard(
        label: 'Serving Size',
        icon: Icons.scale_outlined,
        field: parsed.servingSize,
        onTap: () => _editField(
          label: 'Serving Size',
          defaultUnit: 'g',
          current: parsed.servingSize,
          applyEdit: (f) => copyWith(servingSize: f, setServing: true),
        ),
      ),
      if (_showPerServing && !hasValidServing) ...[
        const SizedBox(height: AppSpacing.sm),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: scheme.tertiaryContainer,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(color: scheme.tertiary),
          ),
          child: Text(
            'Tap "Serving Size" above to enter grams or ml and calculate per-serving values.',
            style: text.bodySmall?.copyWith(color: scheme.onTertiaryContainer),
          ),
        ),
      ],
      const SizedBox(height: AppSpacing.sm),
      for (int i = 0; i < specs.length; i++) ...[
        _parsedFieldCard(
          label: specs[i].$1,
          icon: specs[i].$2,
          field: _showPerServing && hasValidServing
              ? scaleFieldForServing(specs[i].$3, parsed.servingSize)
              : specs[i].$3,
          onTap: () => _editField(
            label: specs[i].$1,
            defaultUnit: specs[i].$4,
            current: specs[i].$3,
            applyEdit: specs[i].$5,
          ),
        ),
        if (i < specs.length - 1) const SizedBox(height: AppSpacing.sm),
      ],
    ];
  }

  Widget _parsedFieldCard({
    required String label,
    required IconData icon,
    required ParsedField? field,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    final bool found = field != null;
    final bool needsReview = field?.needsReview ?? false;
    final bool isEdited = field?.isEdited ?? false;
    final bool isCalculated = field?.isCalculated ?? false;

    final Color bg = needsReview
        ? scheme.errorContainer
        : found
            ? scheme.surface
            : scheme.surfaceContainer;
    final Color border = needsReview ? scheme.error : scheme.outlineVariant;
    final Color iconColor = needsReview
        ? scheme.onErrorContainer
        : found
            ? scheme.primary
            : scheme.onSurfaceVariant;
    final Color primaryText =
        needsReview ? scheme.onErrorContainer : scheme.onSurface;
    final Color secondaryText =
        needsReview ? scheme.onErrorContainer : scheme.onSurfaceVariant;

    return Card(
      elevation: found ? 1 : 0,
      color: bg,
      shape: AppTheme.outlinedCardShape(
        scheme,
        borderColor: border,
        borderWidth: needsReview ? 1.5 : 1.0,
        radius: AppRadii.md,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  needsReview ? Icons.warning_amber_rounded : icon,
                  color: iconColor,
                  size: 24,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        spacing: AppSpacing.xs,
                        runSpacing: AppSpacing.xs,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            label,
                            style: text.titleSmall?.copyWith(color: secondaryText),
                          ),
                          Wrap(
                            spacing: AppSpacing.xs,
                            runSpacing: AppSpacing.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (isCalculated)
                                _badgeChip(
                                  context,
                                  icon: Icons.calculate_outlined,
                                  label: 'CALCULATED',
                                  bg: scheme.tertiaryContainer,
                                  fg: scheme.onTertiaryContainer,
                                  border: scheme.tertiary,
                                ),
                              if (isEdited)
                                _badgeChip(
                                  context,
                                  icon: Icons.check,
                                  label: 'EDITED',
                                  bg: scheme.secondaryContainer,
                                  fg: scheme.onSecondaryContainer,
                                  border: scheme.secondary,
                                ),
                              if (needsReview)
                                _badgeChip(
                                  context,
                                  icon: Icons.warning_amber_rounded,
                                  label: 'NEEDS REVIEW',
                                  bg: scheme.surface,
                                  fg: scheme.error,
                                  border: scheme.error,
                                ),
                              Icon(
                                Icons.edit_outlined,
                                size: 16,
                                color: secondaryText,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    if (found) ...[
                      Text(
                        '${field.value} ${field.unit}'.trim(),
                        style: text.headlineSmall?.copyWith(color: primaryText),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'From: "${field.source}"',
                        style: text.bodySmall?.copyWith(
                          color: secondaryText,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                      if (needsReview && field.reviewNote != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(AppSpacing.sm),
                          decoration: BoxDecoration(
                            color: scheme.surface,
                            borderRadius: BorderRadius.circular(AppRadii.sm),
                            border: Border.all(color: scheme.error),
                          ),
                          child: Text(
                            field.reviewNote!,
                            style: text.bodySmall?.copyWith(
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ] else
                      Text(
                        'not found (tap to enter)',
                        style: text.bodyLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badgeChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color bg,
    required Color fg,
    required Color border,
  }) {
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: fg),
          const SizedBox(width: AppSpacing.xs),
          Text(label, style: text.labelSmall?.copyWith(color: fg)),
        ],
      ),
    );
  }

  List<Widget> _buildIngredientsChildren(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final analysis = _ingredientAnalysis;

    return [
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed:
              _isLoading || _isAnalyzing ? null : _scanIngredientsPhoto,
          icon: const Icon(Icons.document_scanner_outlined, size: 18),
          label: const Text('Scan Ingredients Photo'),
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      if (analysis == null || analysis.ingredientText.isEmpty)
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Text(
            'No ingredient text found in this crop. Tap "Scan Ingredients Photo" to scan the ingredient list.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        )
      else ...[
        if (!analysis.foundExplicitHeader)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              'No "Ingredients:" header detected — scanned full OCR text.',
              style: text.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        if (analysis.allergens.isEmpty)
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(AppRadii.md),
              border: Border.all(color: scheme.primary),
            ),
            child: Text(
              'No common listed allergens matched. Always read the full package text below.',
              style: text.bodySmall?.copyWith(color: scheme.onPrimaryContainer),
            ),
          )
        else
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: analysis.allergens.map((match) {
              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs + 2,
                ),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                  border: Border.all(color: scheme.error),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 14,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(
                      child: Text(
                        '${match.category}: ${match.matchedTerms.join(", ")}',
                        style: text.labelMedium?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        const SizedBox(height: AppSpacing.sm),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 150),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(AppRadii.md),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                analysis.ingredientText,
                style: text.bodySmall?.copyWith(color: scheme.onSurface),
              ),
            ),
          ),
        ),
      ],
    ];
  }

  List<Widget> _buildDebugChildren(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return [
      Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Raw OCR Text',
            style: text.titleSmall?.copyWith(color: scheme.onSurface),
          ),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(AppRadii.sm),
            ),
            child: Text(
              '$_blockCount block${_blockCount == 1 ? '' : 's'}',
              style: text.labelMedium?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.sm),
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 240),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: SingleChildScrollView(
            child: SelectableText(
              _rawOcrText ?? '',
              style: text.bodySmall?.copyWith(
                fontFamily: 'monospace',
                color: scheme.onSurface,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: AppSpacing.lg),
      Text(
        'Rebuilt Rows (${_rebuiltRows.length})',
        style: text.titleSmall?.copyWith(color: scheme.onSurface),
      ),
      const SizedBox(height: AppSpacing.xs),
      if (_rebuiltRows.isEmpty)
        Text(
          'No rebuilt rows (loaded from history or no words detected).',
          style: text.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontStyle: FontStyle.italic,
          ),
        )
      else
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(AppRadii.md),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: ListView.builder(
              shrinkWrap: true,
              physics: const ClampingScrollPhysics(),
              itemCount: _rebuiltRows.length,
              itemBuilder: (context, index) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${index + 1}. ',
                        style: text.labelSmall?.copyWith(color: scheme.primary),
                      ),
                      Expanded(
                        child: Text(
                          _rebuiltRows[index].text,
                          style: text.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                            color: scheme.onSurface,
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

  Widget _buildHistoryTab(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return SingleChildScrollView(
      key: const ValueKey('history'),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              Text(
                'Saved History (${_history.length})',
                style: text.titleLarge?.copyWith(color: scheme.onSurface),
              ),
              if (_history.length >= 2)
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CompareScreen(records: _history),
                      ),
                    );
                  },
                  icon: const Icon(Icons.compare_arrows, size: 18),
                  label: const Text('Compare'),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (_history.isEmpty)
            Card(
              color: scheme.surfaceContainerLow,
              shape: AppTheme.outlinedCardShape(scheme, radius: AppRadii.hero),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.history_outlined,
                        size: 36,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      'No Saved Scans Yet',
                      style: text.titleMedium?.copyWith(color: scheme.onSurface),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      'Analyze a label in the Scan tab and tap "Save Scan to History".',
                      textAlign: TextAlign.center,
                      style: text.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            ..._history.map((record) {
              final cal = record.parsed.calories;
              final pro = record.parsed.protein;
              final calText = cal != null ? '${cal.value} ${cal.unit}' : '-';
              final proText = pro != null ? '${pro.value} ${pro.unit}' : '-';
              final reviews = record.parsed.reviewCount;
              final dt = record.createdAt.toLocal();
              final dateStr =
                  '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
                  '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

              return Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Card(
                  color: _activeScanId == record.id
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerLow,
                  child: ListTile(
                    leading: Icon(
                      reviews > 0
                          ? Icons.warning_amber_rounded
                          : Icons.receipt_long_outlined,
                      color: reviews > 0 ? scheme.error : scheme.primary,
                    ),
                    title: Text(
                      record.productName,
                      style: text.titleSmall?.copyWith(color: scheme.onSurface),
                    ),
                    subtitle: Text(
                      '$dateStr • Energy: $calText • Protein: $proText'
                      '${reviews > 0 ? ' • $reviews flag${reviews == 1 ? '' : 's'}' : ''}',
                      style: text.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Delete scan',
                      onPressed: () => _deleteHistoryRecord(record),
                    ),
                    onTap: () => _loadHistoryRecord(record),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}

/// Collapsible Material 3 section with short (< 300 ms) expand/collapse animation.
class _CollapsibleSection extends StatefulWidget {
  final String title;
  final String subtitle;
  final bool initiallyExpanded;
  final List<Widget> children;

  const _CollapsibleSection({
    required this.title,
    required this.subtitle,
    required this.initiallyExpanded,
    required this.children,
  });

  @override
  State<_CollapsibleSection> createState() => _CollapsibleSectionState();
}

class _CollapsibleSectionState extends State<_CollapsibleSection> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Card(
      color: scheme.surfaceContainerLow,
      shape: AppTheme.outlinedCardShape(scheme),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.md,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          style: text.titleMedium?.copyWith(
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.subtitle,
                          style: text.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0.0,
                    duration: AppDurations.short,
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedCrossFade(
            firstChild: const SizedBox(width: double.infinity),
            secondChild: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.children,
              ),
            ),
            crossFadeState: _expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            duration: AppDurations.short,
            sizeCurve: Curves.easeInOut,
          ),
        ],
      ),
    );
  }
}

/// Reusable text-input dialog that disposes its [TextEditingController] safely
/// after the closing route animation completes.
class _PromptDialog extends StatefulWidget {
  final String title;
  final String initialValue;
  final String labelText;
  final String hintText;
  final TextInputType keyboardType;
  final TextCapitalization textCapitalization;
  final String? helperFooter;
  final String? Function(String trimmed)? validator;

  const _PromptDialog({
    required this.title,
    required this.initialValue,
    required this.labelText,
    required this.hintText,
    this.keyboardType = TextInputType.text,
    this.textCapitalization = TextCapitalization.none,
    this.helperFooter,
    this.validator,
  });

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: widget.keyboardType,
            textCapitalization: widget.textCapitalization,
            decoration: InputDecoration(
              labelText: widget.labelText,
              hintText: widget.hintText,
              errorText: _errorText,
            ),
          ),
          if (widget.helperFooter != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              widget.helperFooter!,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final raw = _controller.text.trim();
            final err = widget.validator?.call(raw);
            if (err != null) {
              setState(() => _errorText = err);
              return;
            }
            Navigator.of(context).pop(raw);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
