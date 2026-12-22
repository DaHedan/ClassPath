import 'package:flutter/material.dart';
import '../theme/app_typography.dart';

/// 周次选择对话框：从 1..totalWeeks 中选择一周，点击哪个就切换哪个。
Future<int?> showWeekPicker(
  BuildContext context, {
  required int totalWeeks,

  /// 今天实际所在的周（用于高亮「本周」）。
  required int todayWeek,

  /// 当前正在查看的周（用于实心高亮「已选中」）。
  required int selectedWeek,
}) {
  return showDialog<int>(
    context: context,
    builder: (_) => _WeekPickerDialog(
      totalWeeks: totalWeeks,
      todayWeek: todayWeek,
      selectedWeek: selectedWeek,
    ),
  );
}

class _WeekPickerDialog extends StatelessWidget {
  final int totalWeeks;
  final int todayWeek;
  final int selectedWeek;

  const _WeekPickerDialog({
    required this.totalWeeks,
    required this.todayWeek,
    required this.selectedWeek,
  });

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('选择周次'),
      content: SizedBox(
        width: 320,
        height: 380,
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 5,
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
          ),
          itemCount: totalWeeks,
          // 自定义格子：撑满网格单元，所有格子统一为方形；
          // 点击哪个周就直接切换并关闭，没有确定/回到本周按钮，保留取消。
          itemBuilder: (context, index) {
            final week = index + 1;
            final isToday = week == todayWeek;
            final isSelected = week == selectedWeek;
            final scheme = Theme.of(context).colorScheme;
            final shape = RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(10),
              side: isToday && !isSelected
                  ? BorderSide(color: scheme.primary, width: 1.4)
                  : BorderSide.none,
            );
            final overlay = isSelected ? scheme.onPrimary : scheme.onSurface;
            void selectWeek() => Navigator.pop(context, week);
            return Semantics(
              button: true,
              selected: isSelected,
              label: '$week',
              onTap: selectWeek,
              excludeSemantics: true,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Container(
                    decoration: ShapeDecoration(
                      // 被选中的周用主色实心高亮；其余格子保持默认底色。
                      color: isSelected
                          ? scheme.primary
                          : scheme.surfaceContainerHighest,
                      // 本周在未被选中时保留主色描边。
                      shape: shape,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '$week',
                      style: TextStyle(
                        fontSize: AppTypography.body,
                        fontWeight:
                            isSelected ? FontWeight.w600 : null,
                        color:
                            isSelected ? scheme.onPrimary : scheme.onSurface,
                      ),
                    ),
                  ),
                  Material(
                    type: MaterialType.transparency,
                    shape: shape,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      customBorder: shape,
                      onTap: selectWeek,
                      hoverColor: overlay.withValues(alpha: 0.08),
                      focusColor: overlay.withValues(alpha: 0.20),
                      highlightColor: overlay.withValues(alpha: 0.12),
                      splashColor: overlay.withValues(alpha: 0.22),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
