import 'package:flutter/material.dart';

import '../data/repository.dart';
import '../models/app_settings.dart';
import '../models/course.dart';
import '../models/schedule.dart';
import '../services/holiday_service.dart';
import '../services/notification_service.dart';
import '../services/schedule_share_service.dart';
import '../utils/ids.dart';

/// 删除课程时留下的位置快照，用于撤销恢复原有顺序。
class DeletedCourseEntry {
  final int index;
  final Course course;

  const DeletedCourseEntry(this.index, this.course);
}

class DeletedCoursesSnapshot {
  final List<DeletedCourseEntry> entries;

  const DeletedCoursesSnapshot(this.entries);

  int get count => entries.length;
}

/// 删除课程表时留下的快照（含随表课程、原顺序与删除前的当前课程表）。
class DeletedScheduleEntry {
  final int index;
  final Schedule schedule;

  const DeletedScheduleEntry(this.index, this.schedule);
}

class DeletedSchedulesSnapshot {
  final List<DeletedScheduleEntry> schedules;
  final List<DeletedCourseEntry> courses;
  final String? previousActiveScheduleId;

  const DeletedSchedulesSnapshot({
    required this.schedules,
    required this.courses,
    required this.previousActiveScheduleId,
  });

  int get count => schedules.length;
}

/// 应用全局状态：课程表、课程、设置，以及所有增删改操作。
class AppState extends ChangeNotifier {
  List<Schedule> schedules = [];
  List<Course> courses = [];
  AppSettings settings = AppSettings();
  bool loaded = false;

  /// 国务院节假日调休缓存：date("YYYY-MM-DD") -> 是否放假。
  /// true 表示放假（自动停课），false 表示调休补班（照常上课）。
  Map<String, bool> holidays = {};

  /// 日期 -> 所属假期名（放假日与补班日归一到主名，如「国庆节」），
  /// 用于把每个补班日精确对应到它所属的假期。
  Map<String, String> holidayNames = {};

  Schedule? get activeSchedule {
    if (schedules.isEmpty) return null;
    final id = settings.activeScheduleId;
    if (id != null) {
      for (final s in schedules) {
        if (s.id == id) return s;
      }
    }
    return schedules.first;
  }

  List<Course> coursesOf(String scheduleId) =>
      courses.where((c) => c.scheduleId == scheduleId).toList();

  Future<void> load() async {
    final data = await Repository.load();
    schedules = data.schedules;
    courses = data.courses;
    settings = data.settings;
    loaded = true;
    notifyListeners();
    NotificationService.instance.syncReminders(schedules, courses, settings);
    // 后台拉取当前课程表覆盖年份的节假日，已有缓存则跳过。
    _refreshActiveScheduleHolidays();
  }

  /// 当前课程表覆盖的年份范围（第一周周一到最后一周日）。
  List<int> _yearsOf(Schedule s) {
    final lastDay =
        s.firstMonday.add(Duration(days: (s.totalWeeks - 1) * 7));
    return [for (var y = s.firstMonday.year; y <= lastDay.year; y++) y];
  }

  /// 拉取指定年份的节假日并刷新缓存（后台执行，网络失败静默降级）。
  Future<void> refreshHolidays(List<int> years) async {
    await HolidayService.ensureYears(years);
    holidays = HolidayService.cache;
    holidayNames = HolidayService.names;
    notifyListeners();
  }

  void _refreshActiveScheduleHolidays() {
    final s = activeSchedule;
    if (s == null) return;
    refreshHolidays(_yearsOf(s));
  }

  Future<void> _save() async =>
      Repository.save(schedules, courses, settings);

  void _sync() =>
      NotificationService.instance.syncReminders(schedules, courses, settings);

  // ---------- 课程表 ----------

  Future<void> addSchedule(Schedule s) async {
    schedules.add(s);
    // 新建后直接切到新表：刚建完就是要用它，省得再手动切一次。
    settings.activeScheduleId = s.id;
    await _save();
    notifyListeners();
    _sync();
  }

  Future<void> updateSchedule(Schedule s) async {
    final i = schedules.indexWhere((e) => e.id == s.id);
    if (i >= 0) {
      schedules[i] = s;
      await _save();
      notifyListeners();
      _sync();
    }
  }

  Future<void> deleteSchedule(String id) => deleteSchedules([id]);

  Future<DeletedSchedulesSnapshot> deleteScheduleWithUndo(String id) =>
      deleteSchedulesWithUndo([id]);

  /// 批量删除课程表：一并删掉它们的课程，只保存 / 通知一次。
  Future<void> deleteSchedules(Iterable<String> ids) async {
    await deleteSchedulesWithUndo(ids);
  }

  /// 批量删除课程表并返回快照，供界面上的「撤销」恢复。
  Future<DeletedSchedulesSnapshot> deleteSchedulesWithUndo(
      Iterable<String> ids) async {
    final set = ids.toSet();
    const empty = DeletedSchedulesSnapshot(
      schedules: [],
      courses: [],
      previousActiveScheduleId: null,
    );
    if (set.isEmpty) return empty;

    final removedSchedules = <DeletedScheduleEntry>[];
    for (var i = schedules.length - 1; i >= 0; i--) {
      if (set.contains(schedules[i].id)) {
        removedSchedules.add(DeletedScheduleEntry(i, schedules.removeAt(i)));
      }
    }
    if (removedSchedules.isEmpty) return empty;
    removedSchedules.sort((a, b) => a.index.compareTo(b.index));

    final removedCourses = <DeletedCourseEntry>[];
    for (var i = courses.length - 1; i >= 0; i--) {
      if (set.contains(courses[i].scheduleId)) {
        removedCourses.add(DeletedCourseEntry(i, courses.removeAt(i)));
      }
    }
    removedCourses.sort((a, b) => a.index.compareTo(b.index));

    final previousActive = settings.activeScheduleId;
    if (set.contains(settings.activeScheduleId)) {
      settings.activeScheduleId =
          schedules.isNotEmpty ? schedules.first.id : null;
    }
    await _save();
    notifyListeners();
    _sync();
    return DeletedSchedulesSnapshot(
      schedules: removedSchedules,
      courses: removedCourses,
      previousActiveScheduleId: previousActive,
    );
  }

  /// 撤销删除课程表：按原位置恢复课程表与随表课程，并恢复删除前的当前课程表。
  Future<void> restoreSchedules(DeletedSchedulesSnapshot snapshot) async {
    if (snapshot.schedules.isEmpty) return;
    final existingScheduleIds = schedules.map((s) => s.id).toSet();
    final restoredIds = <String>{};
    for (final e in snapshot.schedules) {
      if (!existingScheduleIds.add(e.schedule.id)) continue;
      var i = e.index;
      if (i < 0) i = 0;
      if (i > schedules.length) i = schedules.length;
      schedules.insert(i, e.schedule);
      restoredIds.add(e.schedule.id);
    }
    if (restoredIds.isEmpty) return;

    final existingCourseIds = courses.map((c) => c.uid).toSet();
    for (final e in snapshot.courses) {
      if (!restoredIds.contains(e.course.scheduleId)) continue;
      if (!existingCourseIds.add(e.course.uid)) continue;
      var i = e.index;
      if (i < 0) i = 0;
      if (i > courses.length) i = courses.length;
      courses.insert(i, e.course);
    }

    final previous = snapshot.previousActiveScheduleId;
    if (previous != null && schedules.any((s) => s.id == previous)) {
      settings.activeScheduleId = previous;
    }
    await _save();
    notifyListeners();
    _sync();
  }

  Future<void> setActiveSchedule(String id) async {
    settings.activeScheduleId = id;
    await _save();
    notifyListeners();
    _sync();
  }

  /// 调整课程表顺序（ReorderableListView 传入的 oldIndex/newIndex）。
  Future<void> reorderSchedules(int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) newIndex--;
    if (oldIndex < 0 || oldIndex >= schedules.length) return;
    if (newIndex < 0 || newIndex >= schedules.length) return;
    final s = schedules.removeAt(oldIndex);
    schedules.insert(newIndex, s);
    // 先通知重建再落盘：否则松手后界面会先按旧顺序结束拖动动画，
    // 等异步写入完成才跳到新顺序，看着像闪一下。
    notifyListeners();
    await _save();
  }

  /// 导入分享的课程表（每张课程表作为新课程表导入）。
  ///
  /// 所有 id 刷新为本地新 id，课程的 scheduleId 指向导入后的新 id；
  /// 与已有课程表同名时自动追加「（副本N）」后缀，避免覆盖。
  Future<ScheduleImportResult> importSchedules(
      List<ScheduleSharePackage> packages) async {
    final names = <String>[];
    var renamed = 0;
    final existing = schedules.map((s) => s.name).toSet();
    for (final p in packages) {
      final newId = genId();
      var name = p.schedule.name;
      var candidate = name;
      var n = 1;
      while (existing.contains(candidate)) {
        candidate = '$name（副本${n++}）';
      }
      if (candidate != name) {
        renamed++;
        name = candidate;
      }
      existing.add(name);

      final s = p.schedule.copy()
        ..id = newId
        ..name = name;
      schedules.add(s);
      for (final c in p.courses) {
        courses.add(c.copy()
          ..uid = genId()
          ..scheduleId = newId);
      }
      names.add(name);
    }
    if (settings.activeScheduleId == null && schedules.isNotEmpty) {
      settings.activeScheduleId = schedules.first.id;
    }
    await _save();
    notifyListeners();
    _sync();
    return ScheduleImportResult(names: names, renamed: renamed);
  }

  // ---------- 课程 ----------

  Future<void> addCourse(Course c) async {
    courses.add(c);
    await _save();
    notifyListeners();
    _sync();
  }

  Future<void> updateCourse(Course c) async {
    final i = courses.indexWhere((e) => e.uid == c.uid);
    if (i >= 0) {
      courses[i] = c;
      await _save();
      notifyListeners();
      _sync();
    }
  }

  Future<void> deleteCourse(String uid) => deleteCourses([uid]);

  Future<DeletedCoursesSnapshot> deleteCourseWithUndo(String uid) =>
      deleteCoursesWithUndo([uid]);

  /// 批量删除课程（多选删除用）：只保存、同步一次。
  Future<void> deleteCourses(Iterable<String> uids) async {
    await deleteCoursesWithUndo(uids);
  }

  /// 批量删除课程并返回快照，供界面上的「撤销」恢复。
  Future<DeletedCoursesSnapshot> deleteCoursesWithUndo(
      Iterable<String> uids) async {
    final set = uids.toSet();
    if (set.isEmpty) return const DeletedCoursesSnapshot([]);
    final removed = <DeletedCourseEntry>[];
    for (var i = courses.length - 1; i >= 0; i--) {
      if (set.contains(courses[i].uid)) {
        removed.add(DeletedCourseEntry(i, courses.removeAt(i)));
      }
    }
    if (removed.isEmpty) return const DeletedCoursesSnapshot([]);
    removed.sort((a, b) => a.index.compareTo(b.index));
    await _save();
    notifyListeners();
    _sync();
    return DeletedCoursesSnapshot(removed);
  }

  /// 撤销删除课程：按原位置恢复。
  Future<void> restoreCourses(DeletedCoursesSnapshot snapshot) async {
    if (snapshot.entries.isEmpty) return;
    final existing = courses.map((c) => c.uid).toSet();
    var restored = false;
    for (final e in snapshot.entries) {
      if (!existing.add(e.course.uid)) continue;
      var i = e.index;
      if (i < 0) i = 0;
      if (i > courses.length) i = courses.length;
      courses.insert(i, e.course);
      restored = true;
    }
    if (!restored) return;
    await _save();
    notifyListeners();
    _sync();
  }

  /// 调整某课程表下课程的顺序（在全局课程列表中原地移动，保持结构）。
  Future<void> reorderCourses(
      String scheduleId, int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) newIndex--;
    final items = coursesOf(scheduleId);
    if (oldIndex < 0 || oldIndex >= items.length) return;
    if (newIndex < 0 || newIndex >= items.length) return;
    // 这门课在全局列表里占用的槽位：只在这些槽位里重排，
    // 其它课程表课程的位置不受影响。
    final slots = <int>[
      for (var i = 0; i < courses.length; i++)
        if (courses[i].scheduleId == scheduleId) i,
    ];
    final moving = items.removeAt(oldIndex);
    items.insert(newIndex, moving);
    for (var i = 0; i < slots.length; i++) {
      courses[slots[i]] = items[i];
    }
    // 同 reorderSchedules：先通知重建，再异步落盘，避免松手瞬间闪回旧顺序。
    notifyListeners();
    await _save();
  }

  // ---------- 设置 ----------

  Future<void> updateSettings(AppSettings s) async {
    settings = s;
    await _save();
    notifyListeners();
    _sync();
  }
}

/// 导入结果：导入的课程表名称列表与因重名而改名的数量。
class ScheduleImportResult {
  final List<String> names;
  final int renamed;

  ScheduleImportResult({required this.names, required this.renamed});
}
