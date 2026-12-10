import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/elements_data.dart';

/// Bảng tuần hoàn 18 cột tương tác đầy đủ 118 nguyên tố cho ChemNote,
/// tối ưu toàn bộ 18 cột trên Huawei MatePad 11.5"S, hiển thị chi tiết nguyên tố
/// không che khuất bảng và tích hợp thế khử chuẩn E° (25°C, SHE).
class PeriodicTableSheet extends StatefulWidget {
  final ValueChanged<String>? onInsertText;

  const PeriodicTableSheet({
    super.key,
    this.onInsertText,
  });

  @override
  State<PeriodicTableSheet> createState() => _PeriodicTableSheetState();
}

class _PeriodicTableSheetState extends State<PeriodicTableSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  ElementCategory? _selectedCategory;
  ChemicalElement? _selectedElement;

  late final Map<String, ChemicalElement> _gridLookup;
  late final List<ChemicalElement> _lanthanides;
  late final List<ChemicalElement> _actinides;

  @override
  void initState() {
    super.initState();
    _gridLookup = {};
    _lanthanides = [];
    _actinides = [];

    for (final el in kChemicalElements) {
      if (el.atomicNumber >= 57 && el.atomicNumber <= 71) {
        _lanthanides.add(el);
      } else if (el.atomicNumber >= 89 && el.atomicNumber <= 103) {
        _actinides.add(el);
      } else {
        _gridLookup['${el.period}_${el.group}'] = el;
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matchesQuery(ChemicalElement el) {
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return el.symbol.toLowerCase().contains(q) ||
        el.nameVi.toLowerCase().contains(q) ||
        el.nameEn.toLowerCase().contains(q) ||
        el.atomicNumber.toString() == q;
  }

  bool _isHighlighted(ChemicalElement el) {
    if (_selectedCategory != null && el.category != _selectedCategory) {
      return false;
    }
    if (_query.isNotEmpty && !_matchesQuery(el)) {
      return false;
    }
    return true;
  }

  String _formatElementForInsert(ChemicalElement el) {
    final enStr = el.electronegativity != null
        ? ' | ĐÂĐ: ${el.electronegativity}'
        : '';
    final e0Str = el.standardReductionPotentials.isNotEmpty
        ? ' | E°: ${el.standardReductionPotentials.first}'
        : '';
    return '${el.symbol} (${el.nameVi}, Z=${el.atomicNumber}, M=${el.atomicMass} g/mol, ${el.electronConfig}$enStr$e0Str)';
  }

  void _copySelectedElement(ChemicalElement el) {
    Clipboard.setData(ClipboardData(text: _formatElementForInsert(el)));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã sao chép ${el.nameVi}'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final searchMatches = _query.isEmpty
        ? const <ChemicalElement>[]
        : kChemicalElements.where(_matchesQuery).take(12).toList();

    return Column(
      children: [
        // Thanh tìm kiếm gọn để nhường tối đa chiều dọc cho Bảng tuần hoàn
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: SizedBox(
            height: 38,
            child: TextField(
              controller: _searchController,
              onChanged: (v) => setState(() => _query = v.trim()),
              style: theme.textTheme.bodyMedium,
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                hintText: 'Tìm ký hiệu, tên (VN/EN) hoặc số hiệu Z...',
                prefixIcon: const Icon(Icons.search, size: 18),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 36,
                  minHeight: 36,
                ),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 17),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ),

        // Kết quả tìm kiếm nhanh dạng chip
        if (searchMatches.isNotEmpty)
          SizedBox(
            height: 36,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              scrollDirection: Axis.horizontal,
              itemCount: searchMatches.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final el = searchMatches[index];
                return ActionChip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  avatar: CircleAvatar(
                    backgroundColor: el.category.color,
                    child: Text(
                      el.symbol,
                      style: const TextStyle(
                        fontSize: 9.5,
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  label: Text(
                    '${el.atomicNumber} · ${el.nameVi}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  onPressed: () => setState(() => _selectedElement = el),
                );
              },
            ),
          ),

        // Thanh lọc nhóm nguyên tố (chú giải màu) nhỏ gọn
        SizedBox(
          height: 36,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            scrollDirection: Axis.horizontal,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FilterChip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  label: const Text('Tất cả', style: TextStyle(fontSize: 12)),
                  selected: _selectedCategory == null,
                  onSelected: (_) => setState(() => _selectedCategory = null),
                ),
              ),
              ...ElementCategory.values.map((cat) {
                final selected = _selectedCategory == cat;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    avatar: CircleAvatar(
                      backgroundColor: cat.color,
                      radius: 5.5,
                    ),
                    label: Text(
                      cat.labelVi,
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: selected,
                    onSelected: (_) {
                      setState(() {
                        _selectedCategory = selected ? null : cat;
                      });
                    },
                  ),
                );
              }),
            ],
          ),
        ),

        // Khu vực Bảng tuần hoàn + Chi tiết nguyên tố tách biệt, TUYỆT ĐỐI KHÔNG CHE BẢNG
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final selected = _selectedElement;
              final bool isWide = constraints.maxWidth >= 860;

              if (isWide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: LayoutBuilder(
                        builder: (ctx, tableConstraints) {
                          return SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                            child: _buildResponsivePeriodicGrid(
                              context,
                              theme: theme,
                              colors: colors,
                              availW: tableConstraints.maxWidth,
                            ),
                          );
                        },
                      ),
                    ),
                    if (selected != null)
                      SizedBox(
                        width: 268,
                        child: _ElementDetailCard(
                          key: const ValueKey<String>('element_detail_card'),
                          element: selected,
                          isSidePanel: true,
                          onClose: () =>
                              setState(() => _selectedElement = null),
                          onCopy: () => _copySelectedElement(selected),
                          onInsert: widget.onInsertText != null
                              ? () => widget.onInsertText!(
                                    _formatElementForInsert(selected),
                                  )
                              : null,
                        ),
                      ),
                  ],
                );
              }

              // Màn hình dọc / trung bình: Bảng tuần hoàn 18 cột phía trên,
              // thẻ chi tiết nằm ở khung riêng PHÍA DƯỚI — không đè lên bảng!
              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildResponsivePeriodicGrid(
                      context,
                      theme: theme,
                      colors: colors,
                      availW: constraints.maxWidth,
                    ),
                    if (selected != null) ...[
                      const SizedBox(height: 10),
                      _ElementDetailCard(
                        key: const ValueKey<String>('element_detail_card'),
                        element: selected,
                        isSidePanel: false,
                        onClose: () => setState(() => _selectedElement = null),
                        onCopy: () => _copySelectedElement(selected),
                        onInsert: widget.onInsertText != null
                            ? () => widget.onInsertText!(
                                  _formatElementForInsert(selected),
                                )
                            : null,
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildResponsivePeriodicGrid(
    BuildContext context, {
    required ThemeData theme,
    required ColorScheme colors,
    required double availW,
  }) {
    const double periodLabelW = 20.0;
    const double gap = 2.0;
    const double hPad = 16.0;
    final double cellW =
        ((availW - periodLabelW - 17 * gap - hPad) / 18)
            .clamp(32.0, 62.0)
            .toDouble();
    final double cellH = (cellW * 1.12).clamp(38.0, 64.0).toDouble();
    final double fBlockIndent = periodLabelW + 2 * (cellW + gap);

    final Widget gridContent = Column(
      key: const ValueKey<String>('periodic_table_grid'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header nhóm 1..18
        Row(
          children: [
            const SizedBox(width: periodLabelW),
            for (int g = 1; g <= 18; g++) ...[
              SizedBox(
                width: cellW,
                child: Center(
                  child: Text(
                    '$g',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontSize: cellW < 40 ? 9.5 : 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (g < 18) const SizedBox(width: gap),
            ],
          ],
        ),
        const SizedBox(height: 3),

        // 7 chu kỳ chính
        for (int p = 1; p <= 7; p++) ...[
          Row(
            children: [
              SizedBox(
                width: periodLabelW,
                child: Text(
                  '$p',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontSize: cellW < 40 ? 9.5 : 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (int g = 1; g <= 18; g++) ...[
                _buildMainCell(p, g, cellW, cellH),
                if (g < 18) const SizedBox(width: gap),
              ],
            ],
          ),
          if (p < 7) const SizedBox(height: gap),
        ],

        const SizedBox(height: 8),

        // Hàng Họ Lantan (57–71)
        Row(
          children: [
            SizedBox(width: fBlockIndent),
            for (int i = 0; i < _lanthanides.length; i++) ...[
              _buildElementCell(_lanthanides[i], cellW, cellH),
              if (i < _lanthanides.length - 1) const SizedBox(width: gap),
            ],
          ],
        ),
        const SizedBox(height: gap),

        // Hàng Họ Actini (89–103)
        Row(
          children: [
            SizedBox(width: fBlockIndent),
            for (int i = 0; i < _actinides.length; i++) ...[
              _buildElementCell(_actinides[i], cellW, cellH),
              if (i < _actinides.length - 1) const SizedBox(width: gap),
            ],
          ],
        ),
      ],
    );

    // Cho phép cuộn ngang an toàn chỉ khi màn hình quá hẹp (< tổng chiều rộng 18 cột)
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: gridContent,
    );
  }

  Widget _buildMainCell(int period, int group, double cellW, double cellH) {
    if (period == 6 && group == 3) {
      return _buildSeriesPlaceholder(
        '57–71',
        'La–Lu',
        ElementCategory.lanthanide,
        cellW,
        cellH,
      );
    }
    if (period == 7 && group == 3) {
      return _buildSeriesPlaceholder(
        '89–103',
        'Ac–Lr',
        ElementCategory.actinide,
        cellW,
        cellH,
      );
    }
    final el = _gridLookup['${period}_$group'];
    if (el == null) {
      return SizedBox(width: cellW, height: cellH);
    }
    return _buildElementCell(el, cellW, cellH);
  }

  Widget _buildSeriesPlaceholder(
    String range,
    String label,
    ElementCategory category,
    double cellW,
    double cellH,
  ) {
    return Container(
      width: cellW,
      height: cellH,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: category.color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(cellW < 40 ? 5 : 7),
        border: Border.all(color: category.color.withValues(alpha: 0.5)),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              range,
              style: const TextStyle(fontSize: 8.5, fontWeight: FontWeight.w600),
            ),
            Text(
              label,
              style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildElementCell(ChemicalElement el, double cellW, double cellH) {
    final highlighted = _isHighlighted(el);
    final isSelected = _selectedElement?.atomicNumber == el.atomicNumber;
    final catColor = el.category.color;
    final bool compact = cellW < 40;
    final double zFont = compact ? 7.5 : (cellW < 48 ? 8.5 : 9.0);
    final double symFont = compact ? 12.0 : (cellW < 48 ? 13.5 : 15.0);
    final double massFont = compact ? 6.8 : (cellW < 48 ? 7.5 : 8.5);

    return GestureDetector(
      onTap: () => setState(() => _selectedElement = el),
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 160),
        opacity: highlighted ? 1.0 : 0.22,
        child: Container(
          width: cellW,
          height: cellH,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 1.5 : 3.0,
            vertical: compact ? 1.5 : 2.0,
          ),
          decoration: BoxDecoration(
            color: isSelected
                ? catColor.withValues(alpha: 0.36)
                : catColor.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(compact ? 5 : 7),
            border: Border.all(
              color: isSelected ? catColor : catColor.withValues(alpha: 0.55),
              width: isSelected ? 2.0 : 1.0,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  '${el.atomicNumber}',
                  style: TextStyle(
                    fontSize: zFont,
                    fontWeight: FontWeight.w600,
                    height: 1.0,
                  ),
                ),
              ),
              Expanded(
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      el.symbol,
                      style: TextStyle(
                        fontSize: symFont,
                        fontWeight: FontWeight.bold,
                        height: 1.0,
                      ),
                    ),
                  ),
                ),
              ),
              Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    el.atomicMass.toStringAsFixed(el.atomicMass >= 100 ? 1 : 2),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: massFont,
                      height: 1.0,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ElementDetailCard extends StatelessWidget {
  final ChemicalElement element;
  final bool isSidePanel;
  final VoidCallback onClose;
  final VoidCallback onCopy;
  final VoidCallback? onInsert;

  const _ElementDetailCard({
    super.key,
    required this.element,
    required this.isSidePanel,
    required this.onClose,
    required this.onCopy,
    this.onInsert,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final catColor = element.category.color;
    final potentials = element.standardReductionPotentials;

    final Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 46,
              height: 46,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: catColor.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: catColor, width: 1.5),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${element.atomicNumber}',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    element.symbol,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      height: 1.0,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${element.nameVi} (${element.nameEn})',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${element.category.labelVi} · Chu kỳ ${element.period}, Nhóm ${element.group} · ${element.phaseAtStp}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onClose,
              icon: const Icon(Icons.close, size: 19),
              tooltip: 'Đóng',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _PropChip(
              label: 'Nguyên tử khối',
              value: '${element.atomicMass} g/mol',
            ),
            _PropChip(
              label: 'Cấu hình e',
              value: element.electronConfig,
            ),
            _PropChip(
              label: 'Độ âm điện',
              value: element.electronegativity?.toStringAsFixed(2) ?? '—',
            ),
            _PropChip(
              label: 'Số oxi hóa',
              value: element.oxidationStates,
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Icon(
              Icons.bolt_rounded,
              size: 15,
              color: colors.primary,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                'Thế khử chuẩn E° (25°C, SHE)',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colors.primary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (potentials.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final couple in potentials) _RedoxPotentialChip(text: couple),
            ],
          )
        else
          Text(
            'Không có cặp phổ biến (khí hiếm / phóng xạ)',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
              fontStyle: FontStyle.italic,
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: onCopy,
              icon: const Icon(Icons.copy, size: 15),
              label: const Text('Sao chép'),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
            ),
            if (onInsert != null)
              FilledButton.icon(
                onPressed: onInsert,
                icon: const Icon(Icons.add_comment_outlined, size: 15),
                label: const Text('Chèn vào ghi chú'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
          ],
        ),
      ],
    );

    if (isSidePanel) {
      return Container(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHigh,
          border: Border(left: BorderSide(color: colors.outlineVariant)),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
          child: content,
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: content,
    );
  }
}

class _PropChip extends StatelessWidget {
  final String label;
  final String value;

  const _PropChip({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: RichText(
        text: TextSpan(
          style: theme.textTheme.bodySmall,
          children: [
            TextSpan(
              text: '$label: ',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            TextSpan(
              text: value,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

class _RedoxPotentialChip extends StatelessWidget {
  final String text;

  const _RedoxPotentialChip({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;
    final bool isPositive = text.contains(': +');
    final bool isNegative = text.contains(': -');

    final Color tintColor = isPositive
        ? (isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1))
        : (isNegative
            ? (isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309))
            : colors.onSurfaceVariant);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 4.5),
      decoration: BoxDecoration(
        color: tintColor.withValues(alpha: isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: tintColor.withValues(alpha: isDark ? 0.36 : 0.28),
        ),
      ),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: isDark ? colors.onSurface : tintColor,
          fontWeight: FontWeight.w600,
          fontSize: 11.5,
        ),
      ),
    );
  }
}
