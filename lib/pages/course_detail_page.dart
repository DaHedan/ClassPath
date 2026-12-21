import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import '../services/schedule_math.dart';
import '../state/app_state.dart';
import '../widgets/undo_snack_bar.dart';
import 'course_form_page.dart';
import '../theme/app_typography.dart';

/// 课程详情页：展示某门课程的全部信息，并可编辑/删除。
///
/// 编辑保存后通过 AppState 监听实时刷新（按 uid 重新解析最新课程对象）。
class CourseDetailPage extends StatefulWidget {
  final Course course;

  const CourseDetailPage({super.key, required this.course});

  @override
  State<CourseDetailPage> createState() => _CourseDetailPageState();
}

class _CourseDetailPageState extends State<CourseDetailPage> {
  /// 正在删除：锁定编辑/删除按钮，防止重复删除。
  bool _deleting = false;

  Future<void> _delete(Course c) async {
    if (_deleting) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('删除课程'),
          content: Text(
            '确定删除课程「${c.name}」吗？删除后仍可撤销。',
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('删除',
                    style:
                        TextStyle(color: Theme.of(ctx).colorScheme.error))),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final app = context.read<AppState>();
    setState(() => _deleting = true);
    try {
      final snapshot = await app.deleteCourseWithUndo(c.uid);
      if (!mounted) return;
      setState(() => _deleting = false);
      showUndoSnackBar(
        context,
        message: '已删除课程「${c.name}」',
        onUndo: () {
          app.restoreCourses(snapshot);
        },
      );
      Navigator.pop(context);
    } finally {
      if (mounted && _deleting) setState(() => _deleting = false);
    }
  }

  void _openEdit(Course c, Schedule? schedule) {
    if (schedule == null || _deleting) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CourseFormPage(schedule: schedule, course: c),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    // 从全局状态按 uid 重新解析，保证编辑保存后立即显示最新内容。
    final c = app.courses.where((e) => e.uid == widget.course.uid).firstOrNull ??
        widget.course;

    final schedule = app.schedules
            .where((s) => s.id == c.scheduleId)
            .firstOrNull ??
        app.activeSchedule;

    return Scaffold(
      appBar: AppBar(
        title: Text(c.name),
        actions: [
          IconButton(
            tooltip: '编辑',
            icon: const Icon(Icons.edit_outlined),
            onPressed: _deleting ? null : () => _openEdit(c, schedule),
          ),
          IconButton(
            tooltip: '删除',
            icon: _deleting
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.delete_outline),
            onPressed: _deleting ? null : () => _delete(c),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 头部：颜色 + 名称 + 编号 + 教师
          Container(
            padding: const EdgeInsets.all(16),
            decoration: ShapeDecoration(
              color: Color(c.colorValue),
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.black26),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.name,
                          style: TextStyle(
                              fontSize: AppTypography.title,
                              fontWeight: FontWeight.w600,
                              color: Color(c.colorValue)
                                      .computeLuminance() >
                                  0.5
                              ? Colors.black87
                              : Colors.white)),
                      Text(
                        '编号 ${c.id}'
                        '${c.teacher == null || c.teacher!.isEmpty ? '' : ' · ${c.teacher}'}',
                        style: TextStyle(
                            fontSize: AppTypography.caption,
                            color: Colors.black.withValues(alpha: 0.6)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _infoCard(theme, '上课时间', [
            for (final ct in c.classTimes)
              '${ct.weekdayLabel} ${ct.periodLabel}  ${ct.start}-${ct.end}',
          ]),
          const SizedBox(height: 8),
          _infoCard(theme, '上课地点', [
            '总体：${c.location.display.isEmpty ? '未设置' : c.location.display}',
            for (final ct in c.classTimes)
              if (ct.location != null && !ct.location!.isEmpty)
                '${ct.weekdayLabel}${ct.periodLabel}：${ct.location!.display}',
          ]),
          const SizedBox(height: 8),
          _infoCard(theme, '上课周', [
            for (final ct in c.classTimes)
              '${ct.weekdayLabel}${ct.periodLabel}：${ct.weeks == null ? '全部周' : ct.weeks!.isEmpty ? '未选择' : ScheduleMath.weeksToText(ct.weeks!)}',
          ]),
          const SizedBox(height: 8),
          _infoCard(theme, '提醒', [c.remindText]),
          if (c.exam != null && !c.exam!.isEmpty) ...[
            const SizedBox(height: 8),
            _infoCard(theme, '考试信息', [
              if (c.exam!.date != null)
                '日期：${ScheduleMath.formatFull(c.exam!.date!)}',
              if (c.exam!.timeText != null &&
                  c.exam!.timeText!.isNotEmpty)
                '时间：${c.exam!.timeText}',
              if (c.exam!.location != null &&
                  c.exam!.location!.isNotEmpty)
                '地点：${c.exam!.location}',
              if (c.exam!.seat != null && c.exam!.seat!.isNotEmpty)
                '座位号：${c.exam!.seat}',
            ]),
          ],
          const SizedBox(height: 8),
          if (c.note != null && c.note!.isNotEmpty) ...[
            const SizedBox(height: 8),
            _infoCard(theme, '备注', [c.note!]),
          ],
        ],
      ),
    );
  }

  Widget _infoCard(ThemeData theme, String title, List<String> lines) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: AppTypography.body,
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 6),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(line, style: const TextStyle(fontSize: AppTypography.body)),
            ),
        ],
      ),
    );
  }
}
