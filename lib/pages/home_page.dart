import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:provider/provider.dart';

import '../models/app_settings.dart';
import '../models/course.dart';
import '../models/schedule.dart';
import '../services/schedule_math.dart';
import '../state/app_state.dart';
import '../widgets/countdown_panel.dart';
import '../widgets/timetable_grid.dart';
import '../widgets/week_picker_dialog.dart';
import 'course_detail_page.dart';
import 'course_form_page.dart';
import 'schedule_export_page.dart';
import 'schedule_form_page.dart';
import 'schedule_import_page.dart';
import 'schedule_list_page.dart';
import 'settings_page.dart';
import '../theme/app_typography.dart';

/// 主页：课程表网格。
///
/// - 无课程表时显示「添加课程表」按钮；
/// - 标题为课程表名称（点击切换课程表）；
/// - 网格上方为单日 / 单周 / 本学期模式切换，单日与单周模式下可选择周次
///   （默认当前周）；
/// - 网格下方为考试安排卡片区；
/// - 右上角菜单进入导出课程表、课程表管理与设置，另有添加快捷入口。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late int _week;
  final _gridController = TimetableGridController();

  TimetableMode get _mode => context.read<AppState>().settings.mode;

  @override
  void initState() {
    super.initState();
    final s = context.read<AppState>().activeSchedule;
    _week = s == null ? 1 : ScheduleMath.currentWeekOfNow(s);
  }

  @override
  void dispose() {
    _gridController.hScroll.dispose();
    super.dispose();
  }

  // ---------- 交互 ----------

  Future<void> _switchSchedule() async {
    final app = context.read<AppState>();
    if (app.schedules.isEmpty) return;
    final active = app.activeSchedule!;
    final picked = await showDialog<Schedule>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('切换课程表'),
        children: [
          for (final s in app.schedules)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, s),
              child: Row(
                children: [
                  Icon(
                    s.id == active.id
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    size: 18,
                    color: s.id == active.id
                        ? Theme.of(ctx).colorScheme.primary
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          const Divider(height: 1),
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(ctx);
              _createSchedule();
            },
            child: Row(
              children: [
                Icon(
                  Icons.add,
                  size: 18,
                  color: Theme.of(ctx).colorScheme.primary,
                ),
                const SizedBox(width: 10),
                const Text('新建课程表'),
              ],
            ),
          ),
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(ctx);
              _importSchedule();
            },
            child: Row(
              children: [
                Icon(
                  Icons.file_download_outlined,
                  size: 18,
                  color: Theme.of(ctx).colorScheme.primary,
                ),
                const SizedBox(width: 10),
                const Text('导入课程表'),
              ],
            ),
          ),
        ],
      ),
    );
    if (picked != null && picked.id != active.id) {
      await app.setActiveSchedule(picked.id);
      if (mounted) {
        setState(() => _week = ScheduleMath.currentWeekOfNow(picked));
      }
    }
  }

  Future<void> _createSchedule() async {
    final app = context.read<AppState>();
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ScheduleFormPage()),
    );
    if (mounted) {
      final s = app.activeSchedule;
      setState(() => _week = s == null ? 1 : ScheduleMath.currentWeekOfNow(s));
    }
  }

  /// 从主页弹窗进入导入页，导入后刷新当前周。
  Future<void> _importSchedule() async {
    final app = context.read<AppState>();
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ScheduleImportPage()),
    );
    if (mounted) {
      final s = app.activeSchedule;
      setState(() => _week = s == null ? 1 : ScheduleMath.currentWeekOfNow(s));
    }
  }

  Future<void> _switchWeek() async {
    final app = context.read<AppState>();
    final s = app.activeSchedule;
    if (s == null) return;
    final w = await showWeekPicker(
      context,
      totalWeeks: s.totalWeeks,
      todayWeek: ScheduleMath.currentWeekOfNow(s),
      selectedWeek: _week,
    );
    if (w != null && mounted) setState(() => _week = w);
  }

  Future<void> _addCourse() async {
    final app = context.read<AppState>();
    final s = app.activeSchedule;
    if (s == null) return;
    // 手机端会先让用户选「手动添加 / 从图片导入」，桌面端直接进表单。
    await showAddCourseFlow(context, s);
  }

  Future<void> _openCourse(Course course, ClassTime time) async {
    final app = context.read<AppState>();
    final schedule = app.schedules
            .where((s) => s.id == course.scheduleId)
            .firstOrNull ??
        app.activeSchedule;
    final action = await showDialog<_CourseDialogAction>(
      context: context,
      builder: (_) => _CourseInfoDialog(
        course: course,
        time: time,
        schedule: schedule,
        holidays: app.holidays,
      ),
    );
    if (!mounted || action == null) return;
    if (action == _CourseDialogAction.detail) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => CourseDetailPage(course: course)),
      );
      return;
    }
    if (schedule == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CourseFormPage(schedule: schedule, course: course),
      ),
    );
  }

  void _openList() => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => const ScheduleListPage()),
  );

  void _openSettings() => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => const SettingsPage()),
  );

  void _openExport(Schedule schedule, List<Course> courses) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => ScheduleExportPage(schedule: schedule, courses: courses),
    ),
  );

  // ---------- 构建 ----------

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final schedule = app.activeSchedule;
    if (schedule == null) return _buildEmpty(context);
    return _buildTimetable(context, app, schedule);
  }

  /// 空状态：还没有课程表。
  Widget _buildEmpty(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('课途'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (v) {
              if (v == 'manage') _openList();
              if (v == 'settings') _openSettings();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'manage', child: Text('课程表管理')),
              PopupMenuItem(value: 'settings', child: Text('设置')),
            ],
          ),
        ],
      ),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.calendar_view_week_outlined,
              size: 64,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text(
              '还没有课程表',
              style: TextStyle(
                fontSize: AppTypography.title,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '创建课程表后即可开始排课',
              style: TextStyle(fontSize: AppTypography.body, color: theme.colorScheme.outline),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ScheduleFormPage()),
              ),
              icon: const Icon(Icons.add),
              label: const Text('添加课程表'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: _importSchedule,
              icon: const Icon(Icons.file_download_outlined),
              label: const Text('导入课程表'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTimetable(
    BuildContext context,
    AppState app,
    Schedule schedule,
  ) {
    final theme = Theme.of(context);
    final courses = app.coursesOf(schedule.id);

    // 考试列表：单日 / 单周模式只显示所选周的考试，本学期模式显示全部，按日期排序。
    final examCourses =
        courses.where((c) {
            final e = c.exam;
            if (e == null || e.isEmpty || e.date == null) return false;
            if (_mode == TimetableMode.semester) return true;
            return ScheduleMath.weekNumberOf(schedule, e.date!) == _week;
          }).toList()
          // 考试安排按时间排序：先日期，同一天的再按考试开始时间，早的在上。
          ..sort((a, b) {
            final c = a.exam!.date!.compareTo(b.exam!.date!);
            if (c != 0) return c;
            return _examStartMinutes(
              a.exam!,
            ).compareTo(_examStartMinutes(b.exam!));
          });

    return Scaffold(
      appBar: AppBar(
        // 彻底关闭 M3 的“滚动到标题栏下方”变色效果：
        // 固定背景色 + 禁止表面色调叠加 + 无滚动抬升，滚动时颜色恒定。
        scrolledUnderElevation: 0,
        backgroundColor: theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        title: _buildTitle(schedule),
        actions: [
          IconButton(
            tooltip: '添加课程',
            icon: const Icon(Icons.add),
            onPressed: _addCourse,
          ),
          PopupMenuButton<String>(
            tooltip: '菜单',
            icon: const Icon(Icons.more_vert),
            onSelected: (v) {
              if (v == 'export') _openExport(schedule, courses);
              if (v == 'manage') _openList();
              if (v == 'settings') _openSettings();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'export', child: Text('导出课程表')),
              PopupMenuItem(value: 'manage', child: Text('课程表管理')),
              PopupMenuItem(value: 'settings', child: Text('设置')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          _buildModeBar(theme, schedule),
          Expanded(
            child: TimetableGrid(
              schedule: schedule,
              courses: courses,
              week: _week,
              mode: _mode,
              controller: _gridController,
              onCourseTap: _openCourse,
              holidays: app.holidays,
              // 单日模式在周一/周日边界继续滑动、单周模式左右滑动时切换周次。
              onWeekChange: (w) {
                if (!mounted) return;
                final s = context.read<AppState>().activeSchedule;
                if (s == null) return;
                setState(() => _week = w.clamp(1, s.totalWeeks));
              },
            ),
          ),
          _ExamSection(courses: examCourses),
        ],
      ),
    );
  }

  /// 标题：课程表名称（点击切换）。
  Widget _buildTitle(Schedule schedule) {
    return InkWell(
      onTap: _switchSchedule,
      customBorder: const RoundedSuperellipseBorder(
        borderRadius: BorderRadius.all(Radius.circular(6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              schedule.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: AppTypography.title, fontWeight: FontWeight.w600),
            ),
          ),
          const Icon(Icons.arrow_drop_down, size: 20),
        ],
      ),
    );
  }

  /// 网格上方的模式切换条：单日 / 单周 / 本学期切换按钮靠左，
  /// 单日与单周模式下「第几周」选择器在同一行、按钮右侧。
  Widget _buildModeBar(ThemeData theme, Schedule schedule) {
    final app = context.read<AppState>();
    final mode = app.settings.mode;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Row(
        children: [
          _ModeToggle(
            value: mode,
            onChanged: (v) =>
                app.updateSettings(app.settings.copyWith(mode: v)),
          ),
          if (mode != TimetableMode.semester) ...[
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                onTap: _switchWeek,
                customBorder: const RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.all(Radius.circular(8)),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.today_outlined,
                        size: 15,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          '第$_week周 · ${ScheduleMath.weekRangeText(schedule, _week)}',
                          style: TextStyle(
                            fontSize: AppTypography.caption,
                            color: theme.colorScheme.primary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Icon(
                        Icons.expand_more,
                        size: 18,
                        color: theme.colorScheme.outline,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 模式切换：单日 / 单周 / 本学期。
///
/// 不用 [SegmentedButton] 是因为它会把所有段拉成同一宽度（取最宽的那段），
/// 「单日」「单周」两边就会空出很多；这里每段按自己的文字宽度排布，
/// 选中高亮是一块在段之间滑动的小圆角块（各段宽度不等，所以位置实测得到）。
class _ModeToggle extends StatefulWidget {
  const _ModeToggle({required this.value, required this.onChanged});

  final TimetableMode value;
  final ValueChanged<TimetableMode> onChanged;

  @override
  State<_ModeToggle> createState() => _ModeToggleState();
}

class _ModeToggleState extends State<_ModeToggle>
    with SingleTickerProviderStateMixin {
  static const Map<TimetableMode, String> _labels = {
    TimetableMode.day: '单日',
    TimetableMode.week: '单周',
    TimetableMode.semester: '本学期',
  };
  static const Duration _duration = Duration(milliseconds: 200);
  static const BorderRadius _radius = BorderRadius.all(Radius.circular(14));
  static const RoundedSuperellipseBorder _shape =
      RoundedSuperellipseBorder(borderRadius: _radius);

  /// 点击型切换块用临界阻尼弹簧：带一点惯性、不来回晃，阻尼比 1.0。
  static final SpringDescription _indicatorSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 500, ratio: 1.0);

  final GlobalKey _stackKey = GlobalKey();
  final Map<TimetableMode, GlobalKey> _segmentKeys = {
    for (final mode in _labels.keys) mode: GlobalKey(),
  };

  /// 选中块相对切换条的目标位置；首次布局完成前为空。
  Rect? _indicator;
  late final AnimationController _indicatorController;
  Rect _fromRect = Rect.zero;
  Rect _toRect = Rect.zero;

  @override
  void initState() {
    super.initState();
    _indicatorController =
        AnimationController.unbounded(vsync: this, value: 1.0);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncIndicator());
  }

  @override
  void didUpdateWidget(covariant _ModeToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncIndicator());
  }

  @override
  void dispose() {
    _indicatorController.dispose();
    super.dispose();
  }

  Rect _indicatorAt(double t) {
    return Rect.lerp(_fromRect, _toRect, t.clamp(0.0, 1.0))!;
  }

  void _syncIndicator() {
    if (!mounted) return;
    final stack = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    final segment =
        _segmentKeys[widget.value]?.currentContext?.findRenderObject()
            as RenderBox?;
    if (stack == null || segment == null) return;
    final rect = (segment.localToGlobal(Offset.zero, ancestor: stack)) &
        segment.size;
    if (_indicator == rect) return;
    final hadIndicator = _indicator != null;
    final current = hadIndicator
        ? _indicatorAt(_indicatorController.value)
        : rect;
    setState(() {
      _fromRect = current;
      _toRect = rect;
      _indicator = rect;
    });
    if (hadIndicator) {
      _indicatorController.value = 0.0;
      _indicatorController.animateWith(
        SpringSimulation(_indicatorSpring, 0.0, 1.0, 0.0),
      );
    } else {
      _indicatorController.value = 1.0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final indicator = _indicator;
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outline),
        ),
      ),
      // 选中块内缩一圈，不贴外框，避免和外框拼出被切断的直角。
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Stack(
          key: _stackKey,
          children: [
            if (indicator != null)
              AnimatedBuilder(
                animation: _indicatorController,
                builder: (context, child) {
                  final rect = _indicatorAt(_indicatorController.value);
                  return Positioned(
                    left: rect.left,
                    top: rect.top,
                    width: rect.width,
                    height: rect.height,
                    child: child!,
                  );
                },
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: scheme.primaryContainer,
                    shape: _shape,
                  ),
                ),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in _labels.keys)
                  _segment(scheme, mode, measured: indicator != null),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _segment(
    ColorScheme scheme,
    TimetableMode mode, {
    required bool measured,
  }) {
    final selected = mode == widget.value;
    final overlay =
        selected ? scheme.onPrimaryContainer : scheme.onSurface;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: _labels[mode]!,
      onTap: () => widget.onChanged(mode),
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        shape: _shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: _segmentKeys[mode],
          onTap: () => widget.onChanged(mode),
          customBorder: _shape,
          hoverColor: overlay.withValues(alpha: 0.08),
          focusColor: overlay.withValues(alpha: 0.20),
          highlightColor: overlay.withValues(alpha: 0.12),
          splashColor: overlay.withValues(alpha: 0.20),
          child: DecoratedBox(
            // 尚未测量出选中块位置时先由本段自己填色，避免首帧没有高亮。
            decoration: ShapeDecoration(
              color: !measured && selected
                  ? scheme.primaryContainer
                  : Colors.transparent,
              shape: _shape,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              // 字重不随选中变化：否则切换时文字宽度跳变，整条会跟着抖一下。
              child: AnimatedDefaultTextStyle(
                duration: _duration,
                curve: Curves.easeOut,
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurface,
                ),
                child: Text(_labels[mode]!),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 解析考试时间文本（"HH:mm-HH:mm"）的开始分钟数；无法解析返回 0，
/// 用于同日考试再按开始时间排序。
int _examStartMinutes(ExamInfo e) {
  final t = e.timeText;
  if (t == null || t.isEmpty) return 0;
  final parts = t.split('-').first.trim().split(':');
  if (parts.length != 2) return 0;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null) return 0;
  return h * 60 + m;
}

/// 主页底部的考试安排面板：单周模式下已按所选周过滤。
/// 点击标题行可收起为一行；收起后考试科目以气泡形式显示在「考试安排」右侧。
class _ExamSection extends StatefulWidget {
  final List<Course> courses;

  const _ExamSection({required this.courses});

  @override
  State<_ExamSection> createState() => _ExamSectionState();
}

class _ExamSectionState extends State<_ExamSection> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final courses = widget.courses;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.5)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 标题行：点击切换展开/收起；收起时科目以气泡显示在右侧。
          Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              customBorder: const RoundedSuperellipseBorder(
                borderRadius: BorderRadius.all(Radius.circular(8)),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Icon(
                      Icons.assignment_outlined,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '考试安排',
                      style: TextStyle(
                        fontSize: AppTypography.body,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _expanded
                          ? const SizedBox.shrink()
                          : SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final c in courses) _examChip(theme, c),
                                ],
                              ),
                            ),
                    ),
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 18,
                      color: theme.colorScheme.outline,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_expanded) ...[
            const SizedBox(height: 4),
            if (courses.isEmpty)
              Text(
                '暂无考试安排',
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  color: theme.colorScheme.outline,
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 150),
                child: SingleChildScrollView(
                  child: Column(
                    children: [for (final c in courses) _examCard(theme, c)],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// 打开考试信息弹窗（不进入课程详情页）。
  void _showExamInfo(Course c) {
    showDialog<void>(
      context: context,
      builder: (_) => _ExamInfoDialog(course: c),
    );
  }

  /// 收起状态下的科目气泡：课程色浅底 + 色点 + 名称，点击查看考试信息。
  Widget _examChip(ThemeData theme, Course c) {
    final color = Color(c.colorValue);
    const shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.all(Radius.circular(10)),
    );
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Material(
        color: color.withValues(alpha: 0.14),
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: shape,
          onTap: () => _showExamInfo(c),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration:
                      BoxDecoration(color: color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 4),
                Text(
                  c.name,
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _examCard(ThemeData theme, Course c) {
    final e = c.exam!;
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        customBorder: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
        onTap: () => _showExamInfo(c),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            c.name,
                            style: const TextStyle(
                              fontSize: AppTypography.body,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (c.id.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: Text(
                              '编号 ${c.id}',
                              style: TextStyle(
                                fontSize: AppTypography.caption,
                                color: theme.colorScheme.outline,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (e.date != null) ScheduleMath.formatFull(e.date!),
                        if (e.timeText != null && e.timeText!.isNotEmpty)
                          e.timeText!,
                        if (e.location != null && e.location!.isNotEmpty)
                          e.location!,
                        if (e.seat != null && e.seat!.isNotEmpty)
                          '座位号 ${e.seat!}',
                      ].join(' · '),
                      style: TextStyle(
                        fontSize: AppTypography.caption,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: theme.colorScheme.outline,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 考试信息弹窗：只展示该门课程的考试安排，不进入课程详情页。
class _ExamInfoDialog extends StatelessWidget {
  final Course course;

  const _ExamInfoDialog({required this.course});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final exam = course.exam!;
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            Icons.assignment_outlined,
            size: 20,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          const Expanded(child: Text('考试信息')),
        ],
      ),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: Color(course.colorValue),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      course.name,
                      style: const TextStyle(
                        fontSize: AppTypography.title,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (exam.date != null) ...[
                LiveCountdownPanel(
                  compute: (now) => buildExamCountdownData(exam, now),
                ),
                const SizedBox(height: 8),
              ],
              if (exam.date != null)
                _InfoRow(
                  icon: Icons.calendar_today_outlined,
                  label: '日期',
                  value: ScheduleMath.formatFull(exam.date!),
                ),
              if (exam.timeText != null && exam.timeText!.trim().isNotEmpty)
                _InfoRow(
                  icon: Icons.schedule_outlined,
                  label: '时间',
                  value: exam.timeText!.trim(),
                ),
              if (exam.location != null && exam.location!.trim().isNotEmpty)
                _InfoRow(
                  icon: Icons.location_on_outlined,
                  label: '地点',
                  value: exam.location!.trim(),
                ),
              if (exam.seat != null && exam.seat!.trim().isNotEmpty)
                _InfoRow(
                  icon: Icons.event_seat_outlined,
                  label: '座位号',
                  value: exam.seat!.trim(),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// 课程格子点击后的操作：详情 / 编辑。
enum _CourseDialogAction { detail, edit }

/// 课程格子弹窗：展示当前节次的课程摘要，可进入详情页或编辑页。
class _CourseInfoDialog extends StatelessWidget {
  final Course course;
  final ClassTime time;
  final Schedule? schedule;
  final Map<String, bool> holidays;

  const _CourseInfoDialog({
    required this.course,
    required this.time,
    this.schedule,
    this.holidays = const {},
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final teacher = course.teacher?.trim() ?? '';
    final overrideLocation = time.location?.display.trim() ?? '';
    final overallLocation = course.location.display.trim();
    final location =
        overrideLocation.isNotEmpty ? overrideLocation : overallLocation;
    final weeksText = time.weeks == null
        ? '全部周'
        : time.weeks!.isEmpty
            ? '未选择'
            : ScheduleMath.weeksToText(time.weeks!);
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            Icons.menu_book_outlined,
            size: 20,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          const Expanded(child: Text('课程信息')),
        ],
      ),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: Color(course.colorValue),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      course.name,
                      style: const TextStyle(
                        fontSize: AppTypography.title,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (course.id.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        '编号 ${course.id}',
                        style: TextStyle(
                          fontSize: AppTypography.caption,
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (schedule != null) ...[
                LiveCountdownPanel(
                  compute: (now) => buildCourseCountdownData(
                    course,
                    schedule!,
                    holidays,
                    now,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              if (teacher.isNotEmpty)
                _InfoRow(
                  icon: Icons.person_outline,
                  label: '教师',
                  value: teacher,
                ),
              _InfoRow(
                icon: Icons.schedule_outlined,
                label: '时间',
                value:
                    '${time.weekdayLabel} ${time.periodLabel}  ${time.start}-${time.end}',
              ),
              _InfoRow(
                icon: Icons.location_on_outlined,
                label: '地点',
                value: location.isEmpty ? '未设置' : location,
              ),
              _InfoRow(
                icon: Icons.date_range_outlined,
                label: '上课周',
                value: weeksText,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, _CourseDialogAction.edit),
          child: const Text('编辑'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _CourseDialogAction.detail),
          child: const Text('详情'),
        ),
      ],
    );
  }
}

/// 弹窗内的一行「标签 + 值」信息。
class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              icon,
              size: 17,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 48,
            child: Text(
              label,
              style: TextStyle(fontSize: AppTypography.caption, color: theme.colorScheme.outline),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: AppTypography.body, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}
