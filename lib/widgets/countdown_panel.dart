import 'dart:async';

import 'package:flutter/material.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import '../services/countdown_math.dart';
import '../theme/app_typography.dart';

/// 倒计时面板展示数据。
class CountdownData {
  const CountdownData({
    required this.label,
    required this.value,
    this.muted = false,
  });

  final String label;
  final String value;
  final bool muted;
}

/// 课程倒计时展示数据。
CountdownData buildCourseCountdownData(
  Course course,
  Schedule schedule,
  Map<String, bool> holidays,
  DateTime now,
) {
  final info = CountdownMath.forCourse(
    course: course,
    schedule: schedule,
    holidays: holidays,
    now: now,
  );
  switch (info.status) {
    case CountdownStatus.upcoming:
      return CountdownData(
        label: '距下次上课',
        value: CountdownMath.formatDuration(info.remaining ?? Duration.zero),
      );
    case CountdownStatus.ongoing:
      return CountdownData(
        label: '距下课',
        value: CountdownMath.formatDuration(info.remaining ?? Duration.zero),
      );
    case CountdownStatus.ended:
      return const CountdownData(
        label: '课程状态',
        value: '已结课',
        muted: true,
      );
    case CountdownStatus.unavailable:
      return CountdownData(
        label: '倒计时',
        value: '暂无',
        muted: true,
      );
  }
}

/// 考试倒计时展示数据。
CountdownData? buildExamCountdownData(ExamInfo exam, DateTime now) {
  final info = CountdownMath.forExam(exam, now: now);
  if (info == null) return null;
  switch (info.status) {
    case CountdownStatus.upcoming:
      if (info.dateOnly) {
        return CountdownData(
          label: '距考试还有',
          value: '${info.remaining?.inDays ?? 0} 天',
        );
      }
      return CountdownData(
        label: '距考试还有',
        value: CountdownMath.formatDuration(info.remaining ?? Duration.zero),
      );
    case CountdownStatus.ongoing:
      if (info.dateOnly) {
        return const CountdownData(
          label: '考试状态',
          value: '今天考试',
        );
      }
      return CountdownData(
        label: '距考试结束',
        value: CountdownMath.formatDuration(info.remaining ?? Duration.zero),
      );
    case CountdownStatus.ended:
      return const CountdownData(
        label: '考试状态',
        value: '考试已结束',
        muted: true,
      );
    case CountdownStatus.unavailable:
      return const CountdownData(
        label: '倒计时',
        value: '暂无',
        muted: true,
      );
  }
}

/// 每秒刷新一次的倒计时卡片。
///
/// [compute] 每次刷新会用当前时间重新计算展示内容；返回 null 时不显示面板。
class LiveCountdownPanel extends StatefulWidget {
  final CountdownData? Function(DateTime now) compute;

  const LiveCountdownPanel({super.key, required this.compute});

  @override
  State<LiveCountdownPanel> createState() => _LiveCountdownPanelState();
}

class _LiveCountdownPanelState extends State<LiveCountdownPanel> {
  Timer? _timer;
  late DateTime _now;

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.compute(_now);
    if (data == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final background = data.muted
        ? theme.colorScheme.surfaceContainerHighest
        : theme.colorScheme.primaryContainer;
    final foreground = data.muted
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.onPrimaryContainer;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: ShapeDecoration(
        color: background,
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            data.muted ? Icons.hourglass_empty : Icons.timer_outlined,
            size: 18,
            color: foreground,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  data.label,
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: foreground.withValues(alpha: 0.8),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  data.value,
                  style: TextStyle(
                    fontSize:
                        data.muted ? AppTypography.title : AppTypography.display,
                    fontWeight: FontWeight.w600,
                    color: foreground,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
