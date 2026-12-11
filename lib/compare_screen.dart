// ─────────────────────────────────────────────────────────────────────────────
// FILE: lib/compare_screen.dart
//
// PURPOSE:
//   Material 3 side-by-side comparison of two saved food-label scans (per 100 g).
//   Uses AppTheme ColorScheme roles (no hard-coded colors) for light & dark mode.
// ─────────────────────────────────────────────────────────────────────────────

import 'package:flutter/material.dart';

import 'history_db.dart';
import 'label_parser.dart';
import 'theme.dart';

class CompareScreen extends StatefulWidget {
  final List<ScanRecord> records;

  const CompareScreen({super.key, required this.records});

  @override
  State<CompareScreen> createState() => _CompareScreenState();
}

class _CompareScreenState extends State<CompareScreen> {
  late int _leftIndex;
  late int _rightIndex;

  @override
  void initState() {
    super.initState();
    _leftIndex = 0;
    _rightIndex = widget.records.length > 1 ? 1 : 0;
  }

  double? _verifiedNumeric(ParsedField? field, {bool isSodium = false}) {
    if (field == null || field.needsReview) return null;
    final trimmed = field.value.trim();
    if (trimmed.startsWith('<')) return null;
    final val = double.tryParse(trimmed);
    if (val == null) return null;
    if (isSodium && field.unit.toLowerCase() == 'g') return val * 1000.0;
    return val;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final left = widget.records[_leftIndex];
    final right = widget.records[_rightIndex];

    final rows = <_CompareRow>[
      _CompareRow('Calories', left.parsed.calories, right.parsed.calories, higherIsBetter: false),
      _CompareRow('Protein', left.parsed.protein, right.parsed.protein, higherIsBetter: true),
      _CompareRow('Total Fat', left.parsed.fat, right.parsed.fat, higherIsBetter: false),
      _CompareRow('Sat. Fat', left.parsed.saturatedFat, right.parsed.saturatedFat, higherIsBetter: false),
      _CompareRow('Trans Fat', left.parsed.transFat, right.parsed.transFat, higherIsBetter: false),
      _CompareRow('Carbs', left.parsed.carbohydrates, right.parsed.carbohydrates, higherIsBetter: null),
      _CompareRow('Sugars', left.parsed.sugars, right.parsed.sugars, higherIsBetter: false),
      _CompareRow('Fibre', left.parsed.fibre, right.parsed.fibre, higherIsBetter: true),
      _CompareRow('Sodium', left.parsed.sodium, right.parsed.sodium, higherIsBetter: false, isSodium: true),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('Compare Products (per 100 g)')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _productPicker(
                      label: 'Product A',
                      selectedIndex: _leftIndex,
                      onChanged: (idx) => setState(() => _leftIndex = idx),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: _productPicker(
                      label: 'Product B',
                      selectedIndex: _rightIndex,
                      onChanged: (idx) => setState(() => _rightIndex = idx),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              ...rows.map((r) => _buildCompareCard(r, left.productName, right.productName)),
              const SizedBox(height: AppSpacing.sm),
              Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Text(
                  'Informational comparison of recorded per-100 g values only — not medical advice. Fields marked "needs review" or "not found" are not compared.',
                  style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _productPicker({
    required String label,
    required int selectedIndex,
    required ValueChanged<int> onChanged,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: selectedIndex,
          isExpanded: true,
          items: List.generate(widget.records.length, (i) {
            return DropdownMenuItem<int>(
              value: i,
              child: Text(
                widget.records[i].productName,
                overflow: TextOverflow.ellipsis,
              ),
            );
          }),
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }

  Widget _buildCompareCard(_CompareRow row, String leftName, String rightName) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    final leftVal = _verifiedNumeric(row.left, isSodium: row.isSodium);
    final rightVal = _verifiedNumeric(row.right, isSodium: row.isSodium);

    int winner = 0;
    if (row.higherIsBetter != null && leftVal != null && rightVal != null && leftVal != rightVal) {
      final leftWins = row.higherIsBetter! ? leftVal > rightVal : leftVal < rightVal;
      winner = leftWins ? -1 : 1;
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      row.label,
                      style: text.titleSmall?.copyWith(color: scheme.onSurface),
                    ),
                    if (winner != 0)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                          vertical: AppSpacing.xs,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(AppRadii.sm),
                        ),
                        child: Text(
                          '${row.higherIsBetter! ? "Higher" : "Lower"}: ${winner == -1 ? leftName : rightName}',
                          style: text.labelSmall?.copyWith(
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Expanded(child: _valueCell(leftName, row.left, isHighlighted: winner == -1)),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: _valueCell(rightName, row.right, isHighlighted: winner == 1)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _valueCell(String title, ParsedField? field, {required bool isHighlighted}) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    final bool found = field != null;
    final bool needsReview = field?.needsReview ?? false;

    final Color bg = needsReview
        ? scheme.errorContainer
        : isHighlighted
            ? scheme.primaryContainer
            : scheme.surfaceContainer;
    final Color fg = needsReview
        ? scheme.onErrorContainer
        : isHighlighted
            ? scheme.onPrimaryContainer
            : found
                ? scheme.onSurface
                : scheme.onSurfaceVariant;
    final Color border = needsReview
        ? scheme.error
        : isHighlighted
            ? scheme.primary
            : scheme.outlineVariant;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.bodySmall?.copyWith(color: fg),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            found ? '${field.value} ${field.unit}'.trim() : 'not found',
            style: text.titleMedium?.copyWith(
              fontStyle: found ? FontStyle.normal : FontStyle.italic,
              color: fg,
            ),
          ),
          if (needsReview) ...[
            const SizedBox(height: AppSpacing.xs),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.warning_amber_rounded, size: 12, color: fg),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  'needs review',
                  style: text.labelSmall?.copyWith(color: fg),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CompareRow {
  final String label;
  final ParsedField? left;
  final ParsedField? right;
  final bool? higherIsBetter;
  final bool isSodium;

  const _CompareRow(
    this.label,
    this.left,
    this.right, {
    required this.higherIsBetter,
    this.isSodium = false,
  });
}
