import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import '../services/schedule_math.dart';
import '../state/app_state.dart';
import '../widgets/undo_snack_bar.dart';
import 'course_detail_page.dart';
import 'course_form_page.dart';
import 'schedule_export_page.dart';
import 'schedule_form_page.dart';
import 'schedule_import_page.dart';
import 'settings_page.dart';
import '../theme/app_typography.dart';

/// 课程表管理页（主页右上角菜单进入）：
/// 添加 / 编辑 / 删除课程表，选择正在使用的课程表，进入设置。
///
/// 长按（桌面端右键）某张课程表进入多选，可批量删除。
class ScheduleListPage extends StatefulWidget {
  const ScheduleListPage({super.key});

  @override
  State<ScheduleListPage> createState() => _ScheduleListPageState();
}

class _ScheduleListPageState extends State<ScheduleListPage> {
  /// 多选删除模式：进入后每行左侧换成勾选框。
  bool _selecting = false;
  final Set<String> _selected = {};

  /// 正在删除课程表：锁定删除与列表操作，防止重复提交。
  bool _deleting = false;

  void _setSelecting(bool on) {
    if (_deleting) return;
    setState(() {
      _selecting = on;
      _selected.clear();
    });
  }

  /// 长按 / 右键某张课程表：进入多选并勾上它。
  void _enterSelecting(String id) {
    if (_deleting) return;
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(id);
    });
  }

  void _toggle(String id) {
    if (_deleting) return;
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  Future<void> _deleteSelected() async {
    if (_deleting) return;
    final ids = _selected.toList();
    if (ids.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('删除所选课程表'),
          content: Text(
            '确定删除所选的 ${ids.length} 张课程表吗？'
            '其中的课程将一并删除，删除后仍可撤销。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('删除',
                    style: TextStyle(
                        color: Theme.of(ctx).colorScheme.error)),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final app = context.read<AppState>();
    setState(() => _deleting = true);
    try {
      final snapshot = await app.deleteSchedulesWithUndo(ids);
      if (!mounted) return;
      setState(() {
        _deleting = false;
        _selecting = false;
        _selected.clear();
      });
      showUndoSnackBar(
        context,
        message: '已删除 ${ids.length} 张课程表',
        onUndo: () {
          app.restoreSchedules(snapshot);
        },
      );
    } finally {
      if (mounted && _deleting) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final activeId = app.activeSchedule?.id;
    final singleSchedule = app.schedules.length == 1;
    final allIds = app.schedules.map((s) => s.id).toList();
    final allSelected = allIds.isNotEmpty && _selected.length == allIds.length;

    Future<void> confirmDelete(String id, String name) async {
      if (_deleting) return;
      final ok = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: const Text('删除课程表'),
            content: Text(
              '确定删除「$name」吗？该课程表下的所有课程将一并删除，'
              '删除后仍可撤销。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('删除',
                    style: TextStyle(
                        color: Theme.of(ctx).colorScheme.error)),
              ),
            ],
          ),
        ),
      );
      if (ok != true || !mounted) return;
      setState(() => _deleting = true);
      try {
        final snapshot = await app.deleteScheduleWithUndo(id);
        if (!mounted || !context.mounted) return;
        setState(() => _deleting = false);
        showUndoSnackBar(
          context,
          message: '已删除课程表「$name」',
          onUndo: () {
            app.restoreSchedules(snapshot);
          },
        );
      } finally {
        if (mounted && _deleting) setState(() => _deleting = false);
      }
    }

    return Scaffold(
      appBar: AppBar(
        leading: _selecting
            ? IconButton(
                tooltip: '退出多选',
                icon: const Icon(Icons.close),
                onPressed: _deleting ? null : () => _setSelecting(false),
              )
            : null,
        title: _selecting
            ? Text('已选 ${_selected.length} 张')
            : const Text('课程表管理'),
        actions: _selecting
            ? [
                TextButton(
                  onPressed: _deleting
                      ? null
                      : (allSelected
                          ? () => setState(_selected.clear)
                          : () => setState(() {
                                _selected
                                  ..clear()
                                  ..addAll(allIds);
                              })),
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
                IconButton(
                  tooltip: '删除所选',
                  icon: _deleting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.delete_outline),
                  onPressed: (_deleting || _selected.isEmpty)
                      ? null
                      : _deleteSelected,
                ),
              ]
            : [
                IconButton(
                  tooltip: '设置',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SettingsPage()),
                  ),
                ),
              ],
        bottom: _deleting
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(minHeight: 4),
              )
            : null,
      ),
      body: app.schedules.isEmpty
          ? Center(
              child: Text(
                '还没有课程表，点击下方按钮新建或导入',
                style: TextStyle(color: Theme.of(context).colorScheme.outline),
              ),
            )
          : ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
              itemCount: app.schedules.length,
              // 拖动拇指自绘在每行前，footer（课程面板）不参与排序。
              buildDefaultDragHandles: false,
              // 默认的拖动代理会套一层带高程底色的 Material，把条目矩形
              // （含卡片下方的外边距）铺成一片背景；这里只保留一个透明的
              // Material 供行内的 InkWell / Checkbox 使用，不带任何底色。
              proxyDecorator: (child, index, animation) =>
                  Material(type: MaterialType.transparency, child: child),
              onReorder: (oldIndex, newIndex) =>
                  app.reorderSchedules(oldIndex, newIndex),
              footer: _selecting
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _ActiveCoursesPanel(
                        schedule: app.activeSchedule!,
                        courses: app.coursesOf(app.activeSchedule!.id),
                      ),
                    ),
              itemBuilder: (context, index) {
                final s = app.schedules[index];
                return Card(
                  key: ValueKey(s.id),
                  margin: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      // 拖动拇指：按住即可调整课程表顺序；多选时收起，避免与勾选冲突。
                      if (!_selecting)
                        ReorderableDragStartListener(
                          index: index,
                          enabled: !_deleting,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: Icon(
                              // drag_indicator 是竖排圆点，比横排的 drag_handle 窄。
                              Icons.drag_indicator,
                              size: 20,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ),
                      Expanded(
                        // 桌面端用右键等同长按，进入多选。
                        child: GestureDetector(
                          onSecondaryTap: (_selecting || _deleting)
                              ? null
                              : () => _enterSelecting(s.id),
                          child: ListTile(
                            // 去掉左侧默认内边距，让选中圆点紧贴拖动拇指；
                            // 保留右侧内边距，菜单按钮不贴卡片边缘。
                            contentPadding: const EdgeInsets.only(right: 16),
                            leading: _selecting
                                ? Checkbox(
                                    value: _selected.contains(s.id),
                                    onChanged: _deleting
                                        ? null
                                        : (_) => _toggle(s.id),
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  )
                                : singleSchedule
                                    ? Tooltip(
                                        message: '当前课程表',
                                        child: SizedBox(
                                          width: 40,
                                          height: 40,
                                          child: Icon(
                                            Icons.check_circle,
                                            size: 22,
                                            color: theme.colorScheme.primary,
                                            semanticLabel: '当前课程表',
                                          ),
                                        ),
                                      )
                                    : Radio<String>(
                                        value: s.id,
                                        groupValue: activeId,
                                        onChanged: _deleting
                                            ? null
                                            : (_) {
                                                if (activeId != s.id) {
                                                  app.setActiveSchedule(s.id);
                                                }
                                              },
                                      ),
                            title: Text(
                              s.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${s.info} · ${app.coursesOf(s.id).length}门课${singleSchedule ? ' · 当前' : ''}',
                              style: const TextStyle(fontSize: AppTypography.caption),
                            ),
                            isThreeLine: false,
                            onTap: _deleting
                                ? null
                                : () {
                                    if (_selecting) {
                                      _toggle(s.id);
                                      return;
                                    }
                                    // 整行点击切换当前课程表；编辑收进右侧「更多」菜单。
                                    if (activeId != s.id) {
                                      app.setActiveSchedule(s.id);
                                    }
                                  },
                            // 长按即进入多选，省掉一个「多选」按钮。
                            onLongPress: (_selecting || _deleting)
                                ? null
                                : () => _enterSelecting(s.id),
                            // 分享/编辑/删除收进「更多」菜单，避免三个按钮挤占
                            // 课程表名的横向空间（手机端基本看不到名字）。
                            trailing: _selecting
                                ? null
                                : PopupMenuButton<String>(
                                    tooltip: '更多操作',
                                    enabled: !_deleting,
                                    onSelected: (v) {
                                      if (v == 'share') {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => ScheduleExportPage(
                                              schedule: s,
                                              courses: app.coursesOf(s.id),
                                            ),
                                          ),
                                        );
                                      } else if (v == 'edit') {
                                        Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                ScheduleFormPage(schedule: s),
                                          ),
                                        );
                                      } else if (v == 'delete') {
                                        confirmDelete(s.id, s.name);
                                      }
                                    },
                                    itemBuilder: (ctx) => [
                                      PopupMenuItem(
                                        value: 'share',
                                        child: Row(
                                          children: const [
                                            Icon(Icons.share_outlined, size: 18),
                                            SizedBox(width: 10),
                                            Text('分享'),
                                          ],
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'edit',
                                        child: Row(
                                          children: const [
                                            Icon(Icons.edit_outlined, size: 18),
                                            SizedBox(width: 10),
                                            Text('编辑'),
                                          ],
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'delete',
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.delete_outline,
                                              size: 18,
                                              color: theme.colorScheme.error,
                                            ),
                                            const SizedBox(width: 10),
                                            Text(
                                              '删除',
                                              style: TextStyle(
                                                color: theme.colorScheme.error,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
      // 两个按钮放在底部栏（不浮动），列表区域结束于按钮上方，
      // 课程面板滚动到底时下边缘不会进入按钮区域。
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FloatingActionButton.extended(
                heroTag: 'fab_new_schedule',
                onPressed: _deleting
                    ? null
                    : () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const ScheduleFormPage()),
                        ),
                icon: const Icon(Icons.add),
                label: const Text('新建课程表'),
              ),
              const SizedBox(width: 12),
              FloatingActionButton.extended(
                heroTag: 'fab_import_schedule',
                onPressed: _deleting
                    ? null
                    : () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const ScheduleImportPage()),
                        ),
                icon: const Icon(Icons.file_download_outlined),
                label: const Text('导入课程表'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 课程表列表底部的卡片：展示选中（主页正在使用）课程表的课程列表，
/// 每门课一行详细信息（编号、教师、上课时间、地点、上课周）。
///
/// 支持拖动排序；长按课程进入多选，可批量删除。
class _ActiveCoursesPanel extends StatefulWidget {
  final Schedule schedule;
  final List<Course> courses;

  const _ActiveCoursesPanel({required this.schedule, required this.courses});

  @override
  State<_ActiveCoursesPanel> createState() => _ActiveCoursesPanelState();
}

class _ActiveCoursesPanelState extends State<_ActiveCoursesPanel> {
  /// 多选删除模式：进入后左侧显示勾选框，可批量删除。
  bool _selecting = false;
  final Set<String> _selected = {};

  /// 正在删除课程：锁定删除与列表操作，防止重复提交。
  bool _deleting = false;

  void _setSelecting(bool on) {
    if (_deleting) return;
    setState(() {
      _selecting = on;
      _selected.clear();
    });
  }

  /// 长按某门课：进入多选模式并勾上它。
  void _enterSelecting(Course c) {
    if (_deleting) return;
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(c.uid);
    });
  }

  void _toggle(Course c) {
    if (_deleting) return;
    setState(() {
      if (!_selected.remove(c.uid)) _selected.add(c.uid);
    });
  }

  void _selectAll() {
    if (_deleting) return;
    setState(() {
      _selected
        ..clear()
        ..addAll(widget.courses.map((c) => c.uid));
    });
  }

  Future<void> _deleteSelected() async {
    if (_deleting) return;
    final uids = _selected.toList();
    if (uids.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('删除所选课程'),
          content: Text(
            '确定删除所选的 ${uids.length} 门课程吗？'
            '删除后仍可撤销。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('删除',
                    style: TextStyle(
                        color: Theme.of(ctx).colorScheme.error)),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final app = context.read<AppState>();
    setState(() => _deleting = true);
    try {
      final snapshot = await app.deleteCoursesWithUndo(uids);
      if (!mounted) return;
      setState(() {
        _deleting = false;
        _selecting = false;
        _selected.clear();
      });
      showUndoSnackBar(
        context,
        message: '已删除 ${uids.length} 门课程',
        onUndo: () {
          app.restoreCourses(snapshot);
        },
      );
    } finally {
      if (mounted && _deleting) setState(() => _deleting = false);
    }
  }

  /// 地点紧凑文本：楼宇与房号之间不加空格（如「第一教学楼A101」）。
  static String _locText(CourseLocation loc) {
    final b = loc.building.trim();
    final r = loc.room.trim();
    if (b.isEmpty) return r;
    if (r.isEmpty) return b;
    return '$b$r';
  }

  /// 一门课的详细信息（不含课程名）。
  String _detailOf(Course c) {
    final parts = <String>[];
    if (c.id.isNotEmpty) parts.add('编号${c.id}');
    final teacher = (c.teacher ?? '').trim();
    if (teacher.isNotEmpty) parts.add(teacher);
    for (final ct in c.classTimes) {
      final loc = ct.location != null && !ct.location!.isEmpty
          ? ct.location!
          : c.location;
      final l = _locText(loc);
      var t = '${ct.weekdayLabel}${ct.periodLabel} ${ct.start}-${ct.end}';
      if (l.isNotEmpty) t = '$t $l';
      if (ct.weeks != null) t = '$t ${ScheduleMath.weeksToText(ct.weeks!)}';
      parts.add(t);
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final courses = widget.courses;
    final allSelected = courses.isNotEmpty && _selected.length == courses.length;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.school_outlined,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '当前课程表「${widget.schedule.name}」的课程',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTypography.body,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
                if (_selecting)
                  TextButton(
                    onPressed: _deleting ? null : () => _setSelecting(false),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      '取消',
                      style: TextStyle(fontSize: AppTypography.body),
                    ),
                  )
                else
                  IconButton(
                    onPressed: _deleting
                        ? null
                        : () => showAddCourseFlow(context, widget.schedule),
                    tooltip: '添加课程',
                    icon: const Icon(Icons.add),
                    iconSize: 20,
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                  ),
                Text(
                  '${courses.length}门',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: theme.colorScheme.outline,
                  ),
                ),
              ],
            ),
            if (_deleting)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: LinearProgressIndicator(minHeight: 3),
              ),
            if (_selecting) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  TextButton(
                    onPressed: _deleting
                        ? null
                        : (allSelected
                            ? () => setState(_selected.clear)
                            : _selectAll),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      allSelected ? '取消全选' : '全选',
                      style: const TextStyle(fontSize: AppTypography.body),
                    ),
                  ),
                  const Spacer(),
                  FilledButton.tonal(
                    onPressed: (_deleting || _selected.isEmpty)
                        ? null
                        : _deleteSelected,
                    style: FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.errorContainer,
                      foregroundColor: theme.colorScheme.onErrorContainer,
                      disabledBackgroundColor:
                          theme.colorScheme.onSurface.withValues(alpha: 0.12),
                      disabledForegroundColor:
                          theme.colorScheme.onSurface.withValues(alpha: 0.38),
                      minimumSize: const Size(0, 34),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: _deleting
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: theme.colorScheme.onErrorContainer,
                                ),
                              ),
                              const SizedBox(width: 6),
                              const Text('删除中…'),
                            ],
                          )
                        : Text('删除所选（${_selected.length}）'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 4),
            if (courses.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '该课程表暂无课程',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: theme.colorScheme.outline,
                  ),
                ),
              )
            else
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                // 拖动拇指自绘在每行前。
                buildDefaultDragHandles: false,
                // 同外层列表：不要代理层的底色，只补一个透明 Material。
                proxyDecorator: (child, index, animation) =>
                    Material(type: MaterialType.transparency, child: child),
                itemCount: courses.length,
                onReorder: (oldIndex, newIndex) => context
                    .read<AppState>()
                    .reorderCourses(widget.schedule.id, oldIndex, newIndex),
                itemBuilder: (context, index) {
                  final c = courses[index];
                  return Row(
                    key: ValueKey(c.uid),
                    children: [
                      // 多选模式下换成勾选框，拖动排序暂时收起（避免与勾选冲突）。
                      if (_selecting)
                        Checkbox(
                          value: _selected.contains(c.uid),
                          onChanged:
                              _deleting ? null : (_) => _toggle(c),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        )
                      else
                        // 拖动拇指：按住即可调整课程顺序。
                        ReorderableDragStartListener(
                          index: index,
                          enabled: !_deleting,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(
                              // drag_indicator 是竖排圆点，比横排的 drag_handle 窄。
                              Icons.drag_indicator,
                              size: 18,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ),
                      Expanded(child: _courseRow(context, c)),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  /// 每门课一行：色点 + 名称 + 详细信息，点击进入课程详情（多选模式下改为勾选）。
  Widget _courseRow(BuildContext context, Course c) {
    final theme = Theme.of(context);
    final detail = _detailOf(c);
    return InkWell(
      onTap: _deleting
          ? null
          : () {
              if (_selecting) {
                _toggle(c);
                return;
              }
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => CourseDetailPage(course: c)),
              );
            },
      // 长按任意一门课即进入多选，省掉一个「多选」按钮；
      // 桌面端长按鼠标别扭，右键等同长按（触屏不会触发二次点击，手机端无影响）。
      onLongPress:
          (_selecting || _deleting) ? null : () => _enterSelecting(c),
      onSecondaryTap:
          (_selecting || _deleting) ? null : () => _enterSelecting(c),
      customBorder: const RoundedSuperellipseBorder(
        borderRadius: BorderRadius.all(Radius.circular(6)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: Color(c.colorValue),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: c.name),
                    if (detail.isNotEmpty)
                      TextSpan(
                        text: ' · $detail',
                        style: TextStyle(
                          fontSize: AppTypography.caption,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: AppTypography.body),
              ),
            ),
            if (!_selecting)
              Icon(
                Icons.chevron_right,
                size: 18,
                color: theme.colorScheme.outline,
              ),
          ],
        ),
      ),
    );
  }
}
