import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'data/formulas_data.dart';
import 'widgets/equation_balancer.dart';
import 'widgets/formulas_reference_sheet.dart';
import 'widgets/molar_mass_calculator.dart';
import 'widgets/periodic_table_sheet.dart';
import 'widgets/stencil_picker_sheet.dart';

/// Trung tâm Bộ công cụ Hóa học hợp nhất cho ChemNote.
///
/// Bao gồm dải **Ký hiệu Hóa học nhanh** thu gọn mặc định ở phía trên
/// và 5 thẻ chức năng (đặt dọc bên phải trên tablet để nhường tối đa chiều ngang
/// cho Bảng tuần hoàn 18 cột):
/// 0. Bảng tuần hoàn (118 nguyên tố + thế khử chuẩn E°)
/// 1. Tính M (Khối lượng mol phân tử)
/// 2. Công thức Hóa (& Hằng số hóa lý)
/// 3. Khuôn & Sticker (21 khuôn vector hóa học & dụng cụ thí nghiệm)
/// 4. Cân bằng PT (Cân bằng phương trình hóa học chính xác)
class ChemistryHubSheet extends StatefulWidget {
  final ValueChanged<String> onInsertStencil;
  final ValueChanged<String> onInsertText;

  /// Callback tùy chọn khi người dùng chạm vào ký hiệu hóa học nhanh.
  /// Nếu bỏ trống, mặc định sẽ gọi [onInsertText].
  final ValueChanged<String>? onInsertSymbol;
  final int initialTabIndex;

  const ChemistryHubSheet({
    super.key,
    required this.onInsertStencil,
    required this.onInsertText,
    this.onInsertSymbol,
    this.initialTabIndex = 0,
  });

  /// Mở [ChemistryHubSheet] dưới dạng Modal Bottom Sheet toàn chiều rộng trên tablet.
  static Future<void> show(
    BuildContext context, {
    required ValueChanged<String> onInsertStencil,
    required ValueChanged<String> onInsertText,
    ValueChanged<String>? onInsertSymbol,
    int initialTabIndex = 0,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final screenWidth = MediaQuery.sizeOf(context).width;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: BoxConstraints(maxWidth: screenWidth),
      backgroundColor: isDark ? const Color(0xFF16181D) : null,
      builder: (sheetContext) {
        return FractionallySizedBox(
          heightFactor: 0.92,
          child: ChemistryHubSheet(
            initialTabIndex: initialTabIndex,
            onInsertStencil: (stencilId) {
              Navigator.of(sheetContext).pop();
              onInsertStencil(stencilId);
            },
            onInsertText: (text) {
              Navigator.of(sheetContext).pop();
              onInsertText(text);
            },
            onInsertSymbol: (symbol) {
              if (onInsertSymbol != null) {
                onInsertSymbol(symbol);
              } else {
                Navigator.of(sheetContext).pop();
                onInsertText(symbol);
              }
            },
          ),
        );
      },
    );
  }

  @override
  State<ChemistryHubSheet> createState() => _ChemistryHubSheetState();
}

class _ChemToolTabMeta {
  final IconData icon;
  final String label;

  const _ChemToolTabMeta({
    required this.icon,
    required this.label,
  });
}

class _ChemistryHubSheetState extends State<ChemistryHubSheet>
    with SingleTickerProviderStateMixin {
  static const List<_ChemToolTabMeta> _toolTabs = <_ChemToolTabMeta>[
    _ChemToolTabMeta(icon: Icons.grid_on, label: 'Bảng tuần hoàn'),
    _ChemToolTabMeta(icon: Icons.calculate_outlined, label: 'Tính M'),
    _ChemToolTabMeta(icon: Icons.menu_book_outlined, label: 'Công thức Hóa'),
    _ChemToolTabMeta(icon: Icons.hexagon_outlined, label: 'Khuôn & Sticker'),
    _ChemToolTabMeta(icon: Icons.balance_outlined, label: 'Cân bằng PT'),
  ];

  late final TabController _tabController;
  late int _activeTabIndex;
  bool _symbolsExpanded = false;

  @override
  void initState() {
    super.initState();
    final int clampedIndex = widget.initialTabIndex.clamp(0, 4).toInt();
    _activeTabIndex = clampedIndex;
    _tabController = TabController(
      length: _toolTabs.length,
      vsync: this,
      initialIndex: clampedIndex,
    );
    _tabController.addListener(_onTabControllerChanged);
  }

  void _onTabControllerChanged() {
    if (!mounted) return;
    if (_activeTabIndex != _tabController.index) {
      setState(() {
        _activeTabIndex = _tabController.index;
      });
    }
  }

  void _selectTab(int index) {
    final int clamped = index.clamp(0, _toolTabs.length - 1).toInt();
    if (_tabController.index != clamped) {
      _tabController.index = clamped;
    }
    if (_activeTabIndex != clamped) {
      setState(() {
        _activeTabIndex = clamped;
      });
    }
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabControllerChanged);
    _tabController.dispose();
    super.dispose();
  }

  void _handleSymbolTap(String symbol) {
    final handler = widget.onInsertSymbol ?? widget.onInsertText;
    handler(symbol);
  }

  List<Widget> _buildToolViews() {
    return <Widget>[
      PeriodicTableSheet(onInsertText: widget.onInsertText),
      MolarMassCalculatorWidget(onInsertText: widget.onInsertText),
      FormulasReferenceSheet(onInsertText: widget.onInsertText),
      StencilPickerSheet(onSelectStencil: widget.onInsertStencil),
      EquationBalancerWidget(onInsertText: widget.onInsertText),
    ];
  }

  Widget _buildQuickSymbolsStrip({
    required ThemeData theme,
    required ColorScheme colors,
    required bool isDark,
    required Color pillBg,
    required Color borderColor,
  }) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: SizedBox(
        height: 36,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: kChemSymbols.length,
          separatorBuilder: (_, __) => const SizedBox(width: 6),
          itemBuilder: (context, index) {
            final sym = kChemSymbols[index];
            return Material(
              color: isDark ? const Color(0xFF16181D) : colors.surface,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                onTap: () => _handleSymbolTap(sym),
                onLongPress: () {
                  Clipboard.setData(ClipboardData(text: sym));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Đã sao chép ký hiệu "$sym"'),
                      duration: const Duration(seconds: 1),
                    ),
                  );
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  constraints: const BoxConstraints(minWidth: 34),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: borderColor),
                  ),
                  child: Text(
                    sym,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildRightToolRail({
    required ThemeData theme,
    required ColorScheme colors,
    required bool isDark,
    required Color accentColor,
    required Color borderColor,
  }) {
    final railBg = isDark ? const Color(0xFF12141A) : colors.surfaceContainerLow;
    return Container(
      width: 116,
      decoration: BoxDecoration(
        color: railBg,
        border: Border(left: BorderSide(color: borderColor)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (int i = 0; i < _toolTabs.length; i++) ...[
              _RightToolRailButton(
                icon: _toolTabs[i].icon,
                label: _toolTabs[i].label,
                selected: _activeTabIndex == i,
                accentColor: accentColor,
                isDark: isDark,
                onTap: () => _selectTab(i),
              ),
              if (i < _toolTabs.length - 1) const SizedBox(height: 6),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final sheetBg = isDark ? const Color(0xFF16181D) : colors.surface;
    final pillBg = isDark ? const Color(0xFF22252E) : colors.surfaceContainerHigh;
    const accentBlue = Color(0xFF3B82F6);
    final activeColor = isDark ? accentBlue : colors.primary;
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : colors.outlineVariant;

    return ColoredBox(
      color: sheetBg,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
            child: Row(
              children: [
                Icon(
                  Icons.science_outlined,
                  color: activeColor,
                  size: 21,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Công cụ Hóa học',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () =>
                      setState(() => _symbolsExpanded = !_symbolsExpanded),
                  icon: Icon(
                    _symbolsExpanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 18,
                  ),
                  label: const Text('Ký hiệu nhanh'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.close, size: 20),
                  tooltip: 'Đóng',
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),

          // Dải Ký hiệu Hóa học nhanh (thu gọn mặc định để không chiếm không gian)
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            child: _symbolsExpanded
                ? _buildQuickSymbolsStrip(
                    theme: theme,
                    colors: colors,
                    isDark: isDark,
                    pillBg: pillBg,
                    borderColor: borderColor,
                  )
                : const SizedBox.shrink(),
          ),

          Divider(height: 1, thickness: 1, color: borderColor),

          // Nội dung chính: trên tablet (>= 680px) đẩy 5 thẻ công cụ sang thanh dọc BÊN PHẢI;
          // trên màn hình hẹp (< 680px) giữ TabBar ngang gọn ở trên.
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final toolViews = _buildToolViews();
                if (constraints.maxWidth >= 680) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: IndexedStack(
                          index: _activeTabIndex,
                          children: toolViews,
                        ),
                      ),
                      _buildRightToolRail(
                        theme: theme,
                        colors: colors,
                        isDark: isDark,
                        accentColor: activeColor,
                        borderColor: borderColor,
                      ),
                    ],
                  );
                }

                return Column(
                  children: [
                    TabBar(
                      controller: _tabController,
                      isScrollable: true,
                      tabAlignment: TabAlignment.start,
                      indicatorColor: activeColor,
                      labelColor: activeColor,
                      tabs: [
                        for (final t in _toolTabs)
                          Tab(
                            icon: Icon(t.icon, size: 18),
                            text: t.label,
                          ),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabController,
                        children: toolViews,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RightToolRailButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final Color accentColor;
  final bool isDark;
  final VoidCallback onTap;

  const _RightToolRailButton({
    required this.icon,
    required this.label,
    required this.selected,
    required this.accentColor,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bgColor = selected
        ? accentColor.withValues(alpha: isDark ? 0.22 : 0.14)
        : Colors.transparent;
    final fgColor = selected ? accentColor : colors.onSurfaceVariant;

    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? accentColor.withValues(alpha: isDark ? 0.55 : 0.45)
                  : Colors.transparent,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 21, color: fgColor),
              const SizedBox(height: 5),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: fgColor,
                  fontSize: 11,
                  height: 1.15,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
