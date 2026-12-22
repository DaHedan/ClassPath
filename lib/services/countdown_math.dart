import '../models/course.dart';
import '../models/schedule.dart';
import 'holiday_service.dart';
import 'schedule_math.dart';

/// 倒计时状态。
enum CountdownStatus { upcoming, ongoing, ended, unavailable }

/// 一次倒计时计算的结果。
class CountdownInfo {
  const CountdownInfo({
    required this.status,
    this.remaining,
    this.start,
    this.end,
    this.dateOnly = false,
    this.unavailableReason,
  });

  final CountdownStatus status;

  /// 距离目标时刻（开始或结束）的剩余时间；[status] 为 ended/unavailable 时可能为空。
  final Duration? remaining;

  /// 目标事项（课程/考试）的开始与结束时间。
  final DateTime? start;
  final DateTime? end;

  /// 考试只设置了日期、未设置时间：此时按自然日显示倒计时。
  final bool dateOnly;

  /// [status] 为 unavailable 时的原因说明。
  final String? unavailableReason;
}

/// 课程与考试的倒计时计算。
class CountdownMath {
  CountdownMath._();

  /// 计算课程倒计时：优先返回正在上的课（距下课），否则返回最近一次课（距下次上课）。
  static CountdownInfo forCourse({
    required Course course,
    required Schedule schedule,
    Map<String, bool> holidays = const {},
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    if (course.classTimes.isEmpty) {
      return const CountdownInfo(
        status: CountdownStatus.unavailable,
        unavailableReason: '未设置上课时间',
      );
    }

    final occurrences = <_Occurrence>[];
    final seen = <String>{};
    var hasWeeks = false;

    void addOccurrence(DateTime date, ClassTime ct) {
      final startMinutes = _parseTime(ct.start);
      final endMinutes = _parseTime(ct.end);
      if (startMinutes == null || endMinutes == null) return;
      final start = DateTime(
        date.year,
        date.month,
        date.day,
        startMinutes ~/ 60,
        startMinutes % 60,
      );
      final end = DateTime(
        date.year,
        date.month,
        date.day,
        endMinutes ~/ 60,
        endMinutes % 60,
      );
      if (!end.isAfter(start)) return;
      final key =
          '${start.microsecondsSinceEpoch}_${end.microsecondsSinceEpoch}';
      if (!seen.add(key)) return;
      occurrences.add(_Occurrence(start, end));
    }

    for (final ct in course.classTimes) {
      final weeks = ct.weeks;
      final weekList =
          weeks ?? [for (var i = 1; i <= schedule.totalWeeks; i++) i];
      final validWeeks =
          weekList.where((w) => w >= 1 && w <= schedule.totalWeeks);
      var addedForCt = false;
      for (final week in validWeeks) {
        addedForCt = true;
        final date = ScheduleMath.dateOf(week, ct.weekday, schedule);
        if (HolidayService.isRest(holidays, ScheduleMath.dateStr(date))) {
          continue;
        }
        addOccurrence(date, ct);
      }
      if (addedForCt) hasWeeks = true;
    }

    for (final r in schedule.reschedules) {
      final target = DateTime.tryParse(r.date);
      final source = DateTime.tryParse(r.source);
      if (target == null || source == null) continue;
      final sourceWeek = ScheduleMath.weekNumberOf(schedule, source);
      for (final ct in course.classTimes) {
        if (ct.weekday != source.weekday) continue;
        final weeks = ct.weeks;
        if (weeks != null && !weeks.contains(sourceWeek)) continue;
        addOccurrence(target, ct);
      }
    }

    if (!hasWeeks) {
      return const CountdownInfo(
        status: CountdownStatus.unavailable,
        unavailableReason: '未设置上课周',
      );
    }
    if (occurrences.isEmpty) {
      return const CountdownInfo(
        status: CountdownStatus.unavailable,
        unavailableReason: '暂无上课安排',
      );
    }

    _Occurrence? ongoing;
    _Occurrence? next;
    for (final o in occurrences) {
      if (!current.isBefore(o.start) && current.isBefore(o.end)) {
        if (ongoing == null || o.end.isBefore(ongoing.end)) ongoing = o;
      } else if (o.start.isAfter(current)) {
        if (next == null || o.start.isBefore(next.start)) next = o;
      }
    }
    if (ongoing != null) {
      return CountdownInfo(
        status: CountdownStatus.ongoing,
        remaining: ongoing.end.difference(current),
        start: ongoing.start,
        end: ongoing.end,
      );
    }
    if (next != null) {
      return CountdownInfo(
        status: CountdownStatus.upcoming,
        remaining: next.start.difference(current),
        start: next.start,
        end: next.end,
      );
    }
    return const CountdownInfo(status: CountdownStatus.ended);
  }

  /// 计算考试倒计时。未设置日期时返回 null。
  static CountdownInfo? forExam(ExamInfo exam, {DateTime? now}) {
    final date = exam.date;
    if (date == null) return null;
    final current = now ?? DateTime.now();
    final day = DateTime(date.year, date.month, date.day);
    final range = _parseTimeRange(exam.timeText);
    if (range == null) {
      final today = ScheduleMath.dateOnly(current);
      final days = day.difference(today).inDays;
      if (days > 0) {
        return CountdownInfo(
          status: CountdownStatus.upcoming,
          remaining: Duration(days: days),
          start: day,
          dateOnly: true,
        );
      }
      if (days == 0) {
        return CountdownInfo(
          status: CountdownStatus.ongoing,
          start: day,
          dateOnly: true,
        );
      }
      return CountdownInfo(
        status: CountdownStatus.ended,
        start: day,
        end: day,
        dateOnly: true,
      );
    }
    final start =
        DateTime(day.year, day.month, day.day, range.$1 ~/ 60, range.$1 % 60);
    final end =
        DateTime(day.year, day.month, day.day, range.$2 ~/ 60, range.$2 % 60);
    if (!current.isBefore(end)) {
      return CountdownInfo(status: CountdownStatus.ended, start: start, end: end);
    }
    if (!current.isBefore(start)) {
      return CountdownInfo(
        status: CountdownStatus.ongoing,
        remaining: end.difference(current),
        start: start,
        end: end,
      );
    }
    return CountdownInfo(
      status: CountdownStatus.upcoming,
      remaining: start.difference(current),
      start: start,
      end: end,
    );
  }

  /// 倒计时文本：有天数时为「1天 02:03:04」，否则「02:03:04」。
  static String formatDuration(Duration duration) {
    var totalSeconds = duration.isNegative
        ? 0
        : (duration.inMilliseconds + 999) ~/ 1000;
    final days = totalSeconds ~/ 86400;
    totalSeconds %= 86400;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    final clock = '${two(hours)}:${two(minutes)}:${two(seconds)}';
    return days > 0 ? '$days天 $clock' : clock;
  }

  static int? _parseTime(String text) {
    final parts = text.trim().split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return h * 60 + m;
  }

  static (int, int)? _parseTimeRange(String? text) {
    if (text == null) return null;
    final parts = text.split('-');
    if (parts.length != 2) return null;
    final start = _parseTime(parts[0]);
    final end = _parseTime(parts[1]);
    if (start == null || end == null || end <= start) return null;
    return (start, end);
  }
}

class _Occurrence {
  const _Occurrence(this.start, this.end);

  final DateTime start;
  final DateTime end;
}
