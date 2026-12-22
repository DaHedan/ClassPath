import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/course.dart';
import '../models/schedule.dart';
import '../services/color_generator.dart';
import '../services/schedule_math.dart';
import '../services/timetable_ocr.dart';
import '../state/app_state.dart';
import '../widgets/search_select.dart';
import '../widgets/time_dial_picker.dart';
import 'timetable_image_import_page.dart';
import '../theme/app_form.dart';
import '../theme/app_typography.dart';

/// 楼宇选择器选项：值为楼宇下标，[includeUnset] 时 -1 表示不设置。
List<SearchSelectOption<int>> _buildingOptions(
  List<Building> buildings, {
  bool includeUnset = false,
}) =>
    [
      if (includeUnset) (value: -1, label: '不设置'),
      for (var i = 0; i < buildings.length; i++)
        (value: i, label: buildings[i].name),
    ];

/// 选项少于 5 个时平铺展示的单选标签，避免把少量选项藏进下拉。
class _FlatChoiceChips<T> extends StatelessWidget {
  final T selected;
  final List<SearchSelectOption<T>> options;
  final ValueChanged<T> onSelected;

  const _FlatChoiceChips({
    super.key,
    required this.selected,
    required this.options,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final option in options)
            ChoiceChip(
              label: Text(option.label),
              selected: option.value == selected,
              shape: const RoundedSuperellipseBorder(
                borderRadius: BorderRadius.all(Radius.circular(8)),
              ),
              selectedColor: scheme.primaryContainer,
              checkmarkColor: scheme.onPrimaryContainer,
              labelStyle: TextStyle(
                color: option.value == selected
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
              ),
              onSelected: (picked) {
                if (!picked) return;
                onSelected(option.value);
              },
            ),
        ],
      ),
    );
  }
}

/// 「添加课程」的统一入口：手机端先让用户选「手动添加 / 从图片导入」，
/// 桌面与网页端（图片导入不可用）直接进手动表单。
///
/// 主页的加号与课程表管理页课程面板的加号都走这里，保证两处行为一致。
Future<void> showAddCourseFlow(BuildContext context, Schedule schedule) async {
  if (!TimetableOcr.supported) {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CourseFormPage(schedule: schedule)),
    );
    return;
  }
  final choice = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('手动添加课程'),
            onTap: () => Navigator.pop(ctx, 'manual'),
          ),
          ListTile(
            leading: const Icon(Icons.image_outlined),
            title: const Text('从图片导入课程'),
            onTap: () => Navigator.pop(ctx, 'image'),
          ),
          const Divider(height: 1),
          ListTile(
            title: const Text('取消', textAlign: TextAlign.center),
            onTap: () => Navigator.pop(ctx),
          ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  if (choice == 'image') {
    // 直接弹系统选图，选完才进结果页，中间不多加一层页面。
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: '选择课程表图片',
      type: FileType.image,
    );
    final path = picked?.files.single.path;
    if (path == null || !context.mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TimetableImageImportPage(
          schedule: schedule,
          imagePath: path,
        ),
      ),
    );
    return;
  }
  await Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => CourseFormPage(schedule: schedule)),
  );
}

/// 课程表单页：编号、名称、教师、上课周、上课时间（可多组）、
/// 上课地点（总体 + 单节覆盖）、颜色、提醒、考试信息、备注。
class CourseFormPage extends StatefulWidget {
  final Schedule schedule;
  final Course? course; // null 表示新建

  const CourseFormPage({super.key, required this.schedule, this.course});

  @override
  State<CourseFormPage> createState() => _CourseFormPageState();
}

class _CourseFormPageState extends State<CourseFormPage> {
  final _idCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _teacherCtrl = TextEditingController();
  final _roomCtrl = TextEditingController();
  final _examLocationCtrl = TextEditingController();
  final _examSeatCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  late String _courseId;
  late List<ClassTime> _classTimes;
  late int _buildingIndex; // 总体地点楼宇下标，-1 表示不设置
  late int _colorValue;
  int? _remindMinutes;
  DateTime? _examDate;
  TimeOfDay? _examStart;
  TimeOfDay? _examEnd;

  /// 是否有未保存的修改：退出时（返回/手势/ESC）弹出确认。
  bool _dirty = false;

  /// 正在保存：锁定保存按钮，防止重复写入。
  bool _saving = false;

  /// 各字段的行内校验提示。
  String? _nameError;
  String? _idError;
  String? _classTimesError;
  bool _validateClassTimes = false;
  String? _examTimeError;

  Schedule get schedule => widget.schedule;

  @override
  void initState() {
    super.initState();
    final c = widget.course;
    _courseId = c?.id ?? _nextCourseId();
    _idCtrl.text = _courseId;
    _nameCtrl.text = c?.name ?? '';
    _teacherCtrl.text = c?.teacher ?? '';
    _classTimes = c == null
        ? <ClassTime>[]
        : c.classTimes.map((t) => t.copy()).toList();
    final overall = c?.location ?? CourseLocation();
    _buildingIndex = _buildingIndexOf(overall.building);
    _roomCtrl.text = overall.room;
    _colorValue = c?.colorValue ?? _generateColor();
    _remindMinutes = c?.remindMinutes;
    _examDate = c?.exam?.date;
    final examTime = _parseExamTime(c?.exam?.timeText);
    _examStart = examTime.$1;
    _examEnd = examTime.$2;
    _examLocationCtrl.text = c?.exam?.location ?? '';
    _examSeatCtrl.text = c?.exam?.seat ?? '';
    _noteCtrl.text = c?.note ?? '';
    // 任一文本字段被编辑即视为有未保存修改（初始值写入后才挂监听）。
    for (final c in [
      _idCtrl,
      _nameCtrl,
      _teacherCtrl,
      _roomCtrl,
      _examLocationCtrl,
      _examSeatCtrl,
      _noteCtrl,
    ]) {
      c.addListener(_markDirty);
    }
  }

  @override
  void dispose() {
    _idCtrl.dispose();
    _nameCtrl.dispose();
    _teacherCtrl.dispose();
    _roomCtrl.dispose();
    _examLocationCtrl.dispose();
    _examSeatCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  /// 自动编号：从 1 递增，跳过已被使用（含自定义）的编号。
  String _nextCourseId() {
    final ids = context.read<AppState>().coursesOf(schedule.id).map((c) => c.id).toSet();
    var n = 1;
    while (ids.contains('$n')) {
      n++;
    }
    return '$n';
  }

  /// 自动生成区别于已有课程的颜色。
  int _generateColor() {
    final avoid = context
        .read<AppState>()
        .coursesOf(schedule.id)
        .map((c) => c.colorValue)
        .toList();
    return ColorGenerator.generate(avoid: avoid).toARGB32();
  }

  int _buildingIndexOf(String name) {
    if (name.isEmpty) return -1;
    final i = schedule.buildings.indexWhere((b) => b.name == name);
    return i < 0 ? -1 : i;
  }

  void _markDirty() {
    if (!_dirty) setState(() => _dirty = true);
  }

  /// 返回确认：有未保存修改时弹出，确认后才真正退出。
  Future<bool> _confirmDiscard() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(widget.course == null ? '课程尚未保存' : '修改尚未保存'),
        content: const Text('确定要放弃并退出吗？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('继续编辑')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('放弃修改')),
        ],
      ),
    );
    return leave == true;
  }

  bool _weeksOverlap(List<int> a, List<int> b) {
    final set = b.toSet();
    for (final w in a) {
      if (set.contains(w)) return true;
    }
    return false;
  }

  /// 某个上课时间的上课周集合；null（全部周）展开为 1..totalWeeks。
  List<int> _weeksOf(ClassTime ct) => ct.weeks == null
      ? [for (var i = 1; i <= schedule.totalWeeks; i++) i]
      : ct.weeks!;

  /// 时间冲突检查：同课程表内，同一（星期,节次段）且上课周有交集即冲突。
  List<String> _findConflicts(AppState app) {
    final result = <String>{};
    final myUid = widget.course?.uid;
    final others =
        app.coursesOf(schedule.id).where((c) => c.uid != myUid).toList();
    bool overlaps(ClassTime a, ClassTime b) =>
        a.weekday == b.weekday &&
        a.startPeriod <= b.endPeriod &&
        b.startPeriod <= a.endPeriod;
    for (final ct in _classTimes) {
      for (final other in others) {
        for (final oct in other.classTimes) {
          if (overlaps(ct, oct) &&
              _weeksOverlap(_weeksOf(ct), _weeksOf(oct))) {
            result.add(
                '与「${other.name}」${ct.weekdayLabel}${ct.periodLabel}上课周重叠');
          }
        }
      }
    }
    for (var i = 0; i < _classTimes.length; i++) {
      for (var j = i + 1; j < _classTimes.length; j++) {
        final a = _classTimes[i];
        final b = _classTimes[j];
        if (overlaps(a, b) && _weeksOverlap(_weeksOf(a), _weeksOf(b))) {
          result.add(
              '「${a.weekdayLabel}${a.periodLabel}」与「${b.weekdayLabel}${b.periodLabel}」上课周重叠');
        }
      }
    }
    return result.toList();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _nameError = null;
      _idError = null;
      _classTimesError = null;
      _validateClassTimes = false;
      _examTimeError = null;
    });
    try {
      final name = _nameCtrl.text.trim();
      if (name.isEmpty) {
        setState(() => _nameError = '请输入课程名称');
        return;
      }
      final idText = _courseId.trim();
      if (idText.isEmpty) {
        setState(() => _idError = '请输入编号');
        return;
      }
      final app = context.read<AppState>();
      final dup = app.coursesOf(schedule.id).any(
          (c) => c.uid != widget.course?.uid && c.id == idText);
      if (dup) {
        setState(() => _idError = '编号已被使用');
        return;
      }
      if (_classTimes.isEmpty) {
        setState(() => _classTimesError = '请至少添加一组上课时间');
        return;
      }
      final hasEmptyWeeks = _classTimes.any(
          (ct) => ct.weeks != null && ct.weeks!.isEmpty);
      if (hasEmptyWeeks) {
        setState(() => _validateClassTimes = true);
        return;
      }

      if ((_examStart == null) != (_examEnd == null)) {
        setState(() => _examTimeError = '请同时设置考试的开始与结束时间');
        return;
      }
      if (_examStart != null &&
          _examEnd != null &&
          _examEnd!.hour * 60 + _examEnd!.minute <=
              _examStart!.hour * 60 + _examStart!.minute) {
        setState(() => _examTimeError = '考试结束时间需晚于开始时间');
        return;
      }

      final conflicts = _findConflicts(app);
    if (conflicts.isNotEmpty) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('时间冲突'),
          content: Text(conflicts.map((e) => '• $e').join('\n'),
              style: const TextStyle(fontSize: AppTypography.body, height: 1.6)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('返回修改')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('仍然保存')),
          ],
        ),
      );
      if (proceed != true) return;
    }

    final location = CourseLocation(
      building: _buildingIndex >= 0 &&
              _buildingIndex < schedule.buildings.length
          ? schedule.buildings[_buildingIndex].name
          : '',
      room: _roomCtrl.text.trim(),
    );
    final exam = ExamInfo(
      date: _examDate,
      timeText: _examStart != null && _examEnd != null
          ? '${_fmtTime(_examStart!)}-${_fmtTime(_examEnd!)}'
          : null,
      location: _examLocationCtrl.text.trim().isEmpty
          ? null
          : _examLocationCtrl.text.trim(),
      seat:
          _examSeatCtrl.text.trim().isEmpty ? null : _examSeatCtrl.text.trim(),
    );
    final course = Course(
      uid: widget.course?.uid,
      scheduleId: schedule.id,
      id: idText,
      name: name,
      teacher:
          _teacherCtrl.text.trim().isEmpty ? null : _teacherCtrl.text.trim(),
      classTimes: _classTimes.map((t) => t.copy()).toList(),
      location: location,
      colorValue: _colorValue,
      remindMinutes: _remindMinutes,
      exam: exam.isEmpty ? null : exam,
      note: _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
    );

    if (widget.course == null) {
      await app.addCourse(course);
    } else {
      await app.updateCourse(course);
    }
      if (mounted) {
        // 先等主页网格完成重建与布局再退出，避免新课程格子
        // 在路由退出动画期间首次构建而触发桌面端 mouse_tracker 断言。
        // 同时清除未保存标记，让 PopScope 放行退出。
        setState(() {
          _dirty = false;
          _saving = false;
        });
        await WidgetsBinding.instance.endOfFrame;
        if (mounted) Navigator.pop(context);
      }
    } finally {
      if (mounted && _saving) setState(() => _saving = false);
    }
  }

  // ---------- 各字段的编辑交互 ----------

  Future<void> _pickColor() async {
    final result = await showDialog<int>(
      context: context,
      builder: (_) => _ColorPickerDialog(current: _colorValue),
    );
    if (result != null) {
      setState(() {
        _colorValue = result;
        _dirty = true;
      });
    }
  }

  Future<void> _addClassTime() async {
    final result = await showDialog<List<ClassTime>>(
      context: context,
      builder: (_) => _ClassTimeDialog(
        schedule: schedule,
        defaultBuildingIndex: _buildingIndex,
      ),
    );
    if (result != null && result.isNotEmpty) {
      // 上课周在对话框内设置：新建默认未选择，需手动勾选。
      // 节次可多选，一次可添加多段上课时间。
      setState(() {
        _classTimes.addAll(result);
        _classTimesError = null;
        _dirty = true;
      });
    }
  }

  Future<void> _editClassTime(int index) async {
    final result = await showDialog<List<ClassTime>>(
      context: context,
      builder: (_) => _ClassTimeDialog(
        schedule: schedule,
        initial: _classTimes[index],
        defaultBuildingIndex: _buildingIndex,
      ),
    );
    if (result != null && result.isNotEmpty) {
      setState(() {
        // 编辑时可改为多选，原地替换并补入新增的节次段。
        _classTimes
          ..removeAt(index)
          ..insertAll(index, result);
        _dirty = true;
      });
    }
  }

  /// 调整上课时间的先后顺序（ReorderableListView 传入的 oldIndex/newIndex）。
  void _reorderClassTimes(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex--;
    if (oldIndex < 0 || oldIndex >= _classTimes.length) return;
    if (newIndex < 0 || newIndex >= _classTimes.length) return;
    setState(() {
      final t = _classTimes.removeAt(oldIndex);
      _classTimes.insert(newIndex, t);
      _dirty = true;
    });
  }

  static const _remindPresets = <int?>[5, 10, 15, 30, 60, 120, 1440];

  static String _remindLabel(int m) {
    if (m >= 1440) return '提前1天';
    if (m >= 60) {
      final h = m ~/ 60;
      final rest = m % 60;
      return rest == 0 ? '提前$h小时' : '提前$h小时$rest分';
    }
    return '提前$m分钟';
  }

  /// 提醒选择器选项：0 表示不提醒，其余为提前分钟数。
  /// 当前值为预设之外的分钟数时，动态补入一项。
  List<SearchSelectOption<int>> _remindOptions() {
    final options = <SearchSelectOption<int>>[
      (value: 0, label: '不提醒'),
      for (final v in _remindPresets) (value: v!, label: _remindLabel(v)),
    ];
    final custom = _remindMinutes;
    if (custom != null && !_remindPresets.contains(custom)) {
      options.add((value: custom, label: _remindLabel(custom)));
    }
    return options;
  }

  /// 打开自定义提醒时间输入框；它是独立动作，不混在选择器选项里。
  Future<void> _pickCustomRemind() async {
    final m = await _customRemind();
    if (m != null && mounted) {
      setState(() {
        _remindMinutes = m;
        _dirty = true;
      });
    }
  }

  Future<int?> _customRemind() async {
    return showDialog<int>(
      context: context,
      builder: (ctx) => _CustomRemindDialog(initial: _remindMinutes),
    );
  }

  Future<void> _pickExamDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _examDate ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d != null) {
      setState(() {
        _examDate = ScheduleMath.dateOnly(d);
        _dirty = true;
      });
    }
  }

  /// 解析已有考试时间文本（"HH:mm-HH:mm"），失败则视为未设置。
  (TimeOfDay?, TimeOfDay?) _parseExamTime(String? text) {
    if (text == null) return (null, null);
    final parts = text.split('-');
    if (parts.length != 2) return (null, null);
    TimeOfDay? parse(String s) {
      final p = s.trim().split(':');
      if (p.length != 2) return null;
      final h = int.tryParse(p[0]);
      final m = int.tryParse(p[1]);
      if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
        return null;
      }
      return TimeOfDay(hour: h, minute: m);
    }

    final a = parse(parts[0]);
    final b = parse(parts[1]);
    if (a == null || b == null) return (null, null);
    return (a, b);
  }

  String _fmtTime(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _pickExamStart() async {
    final t = await showClassPathTimePicker(
      context: context,
      initialTime: _examStart ?? const TimeOfDay(hour: 9, minute: 0),
    );
    if (t != null) {
      setState(() {
        _examStart = t;
        _examTimeError = null;
        _dirty = true;
      });
    }
  }

  Future<void> _pickExamEnd() async {
    final t = await showClassPathTimePicker(
      context: context,
      initialTime: _examEnd ?? const TimeOfDay(hour: 11, minute: 0),
    );
    if (t != null) {
      setState(() {
        _examEnd = t;
        _examTimeError = null;
        _dirty = true;
      });
    }
  }

  // ---------- 构建 ----------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final buildings = schedule.buildings;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final leave = await _confirmDiscard();
        if (leave && mounted) {
          setState(() => _dirty = false);
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.course == null ? '添加课程' : '编辑课程'),
        ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 编号 + 名称
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 88,
                child: AppFormField(
                  label: '编号',
                  child: TextField(
                    controller: _idCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (v) {
                      _courseId = v.trim();
                      if (_idError != null) {
                        setState(() => _idError = null);
                      }
                    },
                    decoration: appFieldDecoration(
                      context,
                      errorText: _idError,
                      errorMaxLines: 2,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AppFormField(
                  label: '课程名称 *',
                  child: TextField(
                    controller: _nameCtrl,
                    onChanged: (v) {
                      if (_nameError != null && v.trim().isNotEmpty) {
                        setState(() => _nameError = null);
                      }
                    },
                    decoration: appFieldDecoration(
                      context,
                      hintText: '如：高等数学',
                      errorText: _nameError,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          AppFormField(
            label: '教师（选填）',
            child: TextField(
              controller: _teacherCtrl,
              decoration: appFieldDecoration(
                context,
                hintText: '如：张老师',
              ),
            ),
          ),
          const SizedBox(height: 16),
          // 颜色
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('课程颜色'),
            subtitle: const Text('点击自定义颜色'),
            leading: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: Color(_colorValue),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.black26),
              ),
            ),
            onTap: _pickColor,
          ),
          const Divider(height: 32),
          // 上课地点（总体）
          Text('上课地点（总体）',
              style: const TextStyle(fontSize: AppTypography.body, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          if (buildings.isEmpty)
            Text('课程表未设置楼宇，请先编辑课程表',
                style: TextStyle(fontSize: AppTypography.caption, color: theme.colorScheme.error))
          else ...[
            if (buildings.length + 1 < 5)
              _FlatChoiceChips<int>(
                selected: _buildingIndex,
                options: _buildingOptions(buildings, includeUnset: true),
                onSelected: (v) => setState(() {
                  _buildingIndex = v;
                  _dirty = true;
                }),
              )
            else
              SearchSelectField<int>(
                value: _buildingIndex,
                label: '楼宇',
                options: _buildingOptions(buildings, includeUnset: true),
                onChanged: (v) => setState(() {
                  _buildingIndex = v;
                  _dirty = true;
                }),
              ),
            const SizedBox(height: 12),
            AppFormField(
              label: '房号 / 教室（选填）',
              child: TextField(
                controller: _roomCtrl,
                decoration: appFieldDecoration(
                  context,
                  hintText: '如：A101',
                ),
              ),
            ),
          ],
          const Divider(height: 32),
          // 上课时间
          Row(
            children: [
              Text('上课时间 *',
                  style: const TextStyle(
                      fontSize: AppTypography.body, fontWeight: FontWeight.w600)),
              const Spacer(),
              TextButton.icon(
                onPressed: _addClassTime,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('添加'),
              ),
            ],
          ),
          if (_classTimes.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _classTimesError ?? '至少添加一组上课时间',
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  color: _classTimesError != null
                      ? theme.colorScheme.error
                      : theme.colorScheme.outline,
                ),
              ),
            )
          else
            // 拖动拇指可调整上课时间的先后顺序。
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              // 默认的拖动代理会套一层带高程底色的 Material，把条目范围
              // （含卡片下方的外边距）铺成一片背景；这里只补一个透明 Material，
              // 既不带底色，也满足行内 InkWell 对 Material 祖先的依赖。
              proxyDecorator: (child, index, animation) =>
                  Material(type: MaterialType.transparency, child: child),
              itemCount: _classTimes.length,
              onReorder: _reorderClassTimes,
              itemBuilder: (context, index) => _classTimeCard(
                theme,
                _classTimes[index],
                index,
                // 每个条目必须有稳定的 key，排序动画才跟得住。
                key: ObjectKey(_classTimes[index]),
              ),
            ),
          const SizedBox(height: 16),
          // 提醒：选择器只列提醒时间，自定义输入作为独立动作按钮。
          Text('提前提醒',
              style: const TextStyle(fontSize: AppTypography.body, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: SearchSelectField<int>(
                  value: _remindMinutes ?? 0,
                  label: '提醒时间',
                  options: _remindOptions(),
                  onChanged: (v) => setState(() {
                    _remindMinutes = v == 0 ? null : v;
                    _dirty = true;
                  }),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Tooltip(
                  message: '自定义提醒时间',
                  child: TextButton.icon(
                    onPressed: _pickCustomRemind,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('自定义'),
                  ),
                ),
              ),
            ],
          ),
          const Divider(height: 32),
          // 考试信息
          Text('考试信息（选填）',
              style: const TextStyle(fontSize: AppTypography.body, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('考试日期'),
            subtitle: Text(_examDate == null
                ? '未设置'
                : ScheduleMath.formatFull(_examDate!)),
            trailing: const Icon(Icons.calendar_month_outlined),
            onTap: _pickExamDate,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('考试开始时间'),
                  subtitle: Text(
                    _examStart == null ? '未设置' : _fmtTime(_examStart!),
                    style: TextStyle(
                      fontSize: AppTypography.body,
                      color: _examStart == null
                          ? theme.colorScheme.outline
                          : null,
                    ),
                  ),
                  onTap: _pickExamStart,
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text('-'),
              ),
              Expanded(
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('考试结束时间'),
                  subtitle: Text(
                    _examEnd == null ? '未设置' : _fmtTime(_examEnd!),
                    style: TextStyle(
                      fontSize: AppTypography.body,
                      color: _examEnd == null ? theme.colorScheme.outline : null,
                    ),
                  ),
                  onTap: _pickExamEnd,
                ),
              ),
            ],
          ),
          if (_examTimeError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _examTimeError!,
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 12),
          AppFormField(
            label: '考试地点（选填）',
            child: TextField(
              controller: _examLocationCtrl,
              decoration: appFieldDecoration(context),
            ),
          ),
          const SizedBox(height: 12),
          AppFormField(
            label: '座位号（选填）',
            child: TextField(
              controller: _examSeatCtrl,
              decoration: appFieldDecoration(context),
            ),
          ),
          if (_examDate != null ||
              _examStart != null ||
              _examEnd != null ||
              _examLocationCtrl.text.isNotEmpty ||
              _examSeatCtrl.text.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => setState(() {
                  _examDate = null;
                  _examStart = null;
                  _examEnd = null;
                  _examTimeError = null;
                  _examLocationCtrl.clear();
                  _examSeatCtrl.clear();
                  _dirty = true;
                }),
                child: const Text('清除考试信息'),
              ),
            ),
          const Divider(height: 32),
          // 备注
          AppFormField(
            label: '备注（选填）',
            child: TextField(
              controller: _noteCtrl,
              maxLines: 3,
              decoration: appFieldDecoration(context),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(
            onPressed: _saving ? null : _save,
            style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48)),
            child: _saving
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Text('保存中…'),
                    ],
                  )
                : const Text('保存'),
          ),
        ),
      ),
      ),
    );
  }

  Widget _classTimeCard(ThemeData theme, ClassTime ct, int index, {Key? key}) {
    final loc = ct.location;
    final weekText = ct.weeks == null
        ? '全部周'
        : ct.weeks!.isEmpty
            ? '未选择'
            : ScheduleMath.weeksToText(ct.weeks!);
    final missingWeeks =
        _validateClassTimes && ct.weeks != null && ct.weeks!.isEmpty;
    return Card(
      key: key,
      margin: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: [
          ListTile(
            // 拖动拇指放在卡片内（贴近标题），不额外挤占横向空间。
            leading: ReorderableDragStartListener(
              index: index,
              child: Icon(
                // drag_indicator 是竖排圆点，比横排的 drag_handle 窄。
                Icons.drag_indicator,
                size: 20,
                color: theme.colorScheme.outline,
              ),
            ),
            title: Text(
              '${ct.weekdayLabel} ${ct.periodLabel}  ${ct.start}-${ct.end}',
              style: const TextStyle(fontSize: AppTypography.body),
            ),
            subtitle: Text(
              loc == null || loc.isEmpty ? '使用总体地点' : '地点：${loc.display}',
              style: const TextStyle(fontSize: AppTypography.caption),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '编辑',
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: () => _editClassTime(index),
                ),
                IconButton(
                  tooltip: '删除',
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: () => setState(() {
                    _classTimes.removeAt(index);
                    _dirty = true;
                  }),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                Icon(Icons.event_repeat_outlined,
                    size: 14, color: theme.colorScheme.outline),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '上课周：$weekText',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: AppTypography.caption),
                  ),
                ),
              ],
            ),
          ),
          if (missingWeeks)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '请选择上课周',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ================= 上课时间编辑对话框 =================

class _ClassTimeDialog extends StatefulWidget {
  final Schedule schedule;
  final ClassTime? initial;

  /// 课程总体楼宇下标（-1 表示未设置），作为新上课时间的默认楼宇。
  final int defaultBuildingIndex;

  const _ClassTimeDialog({
    required this.schedule,
    this.initial,
    this.defaultBuildingIndex = -1,
  });

  @override
  State<_ClassTimeDialog> createState() => _ClassTimeDialogState();
}

class _ClassTimeDialogState extends State<_ClassTimeDialog> {
  late int _weekday;
  late TimeOfDay _start;
  late TimeOfDay _end;
  late int _buildingIndex;
  bool _customLocation = false; // 为本节单独设置地点
  final _roomCtrl = TextEditingController();

  /// 已选节次段（可多选），key 为 "起节-止节"。
  /// 保存时每个节次段各生成一条上课时间。
  late Set<String> _selectedRanges;

  /// 上课周（null = 全部周）。
  List<int>? _weeks;

  /// 校验提示。对话框内部显示，不能用 SnackBar——它会被对话框自己挡住。
  String? _error;

  static const _weekdayNames = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

  /// 节次段的唯一标识。
  String _rangeKey(int startPeriod, int endPeriod) => '$startPeriod-$endPeriod';

  @override
  void initState() {
    super.initState();
    final i = widget.initial;
    _weekday = i?.weekday ?? 1;
    _start = _parseTime(i?.start ?? '08:00');
    _end = _parseTime(i?.end ?? '09:40');
    // 上课周：编辑时保留原设置；新建默认未选择，由用户手动勾选。
    _weeks = i?.weeks ?? [];
    final loc = i?.location;
    final buildings = widget.schedule.buildings;
    // 楼宇默认顺序：该节课自带地点楼宇 → 课程总体楼宇 → 第一栋楼。
    int? idx;
    if (loc != null && loc.building.isNotEmpty) {
      idx = buildings.indexWhere((b) => b.name == loc.building);
    }
    _buildingIndex = idx ?? widget.defaultBuildingIndex;
    if (_buildingIndex < 0 || _buildingIndex >= buildings.length) {
      _buildingIndex = buildings.isNotEmpty ? 0 : -1;
    }
    _roomCtrl.text = loc?.room ?? '';
    _customLocation = loc != null && !loc.isEmpty;
    // 编辑时预选原有的节次：若该段由多段节次合并而来，拆回对应的各段，
    // 使界面与新建时一致；拆不开（楼宇配置已变更等）则保留整段。
    // 新建时不预选任何节次，由用户自己勾选（确定时会校验非空）。
    if (i == null) {
      _selectedRanges = <String>{};
    } else {
      final parts = _decompose(i.startPeriod, i.endPeriod);
      _selectedRanges = parts.isEmpty
          ? {_rangeKey(i.startPeriod, i.endPeriod)}
          : {
              for (final r in parts)
                _rangeKey(r.startPeriod, r.endPeriod),
            };
    }
  }

  /// 把一段节次 [startPeriod]..[endPeriod] 拆成楼宇配置里对应的若干节次段
  /// （连续、无午/晚饭分隔，且能原样合并回同一段）；拆不开返回空。
  List<PeriodTime> _decompose(int startPeriod, int endPeriod) {
    final options = _periodOptions();
    final parts = <PeriodTime>[];
    var p = startPeriod;
    while (p <= endPeriod) {
      final idx = options.indexWhere((r) => r.startPeriod == p);
      if (idx < 0) return const [];
      final r = options[idx];
      if (r.endPeriod > endPeriod) return const [];
      parts.add(r);
      p = r.endPeriod + 1;
    }
    // 必须能由 _mergeRuns 原样合并回同一段，否则原数据非标准形态。
    final runs = _mergeRuns(parts);
    if (runs.length == 1 &&
        runs.first.first.startPeriod == startPeriod &&
        runs.last.last.endPeriod == endPeriod) {
      return parts;
    }
    return const [];
  }

  /// 该节节次段的来源楼宇：单独设置地点时用所选楼宇，否则用课程总体楼宇。
  Building? get _sourceBuilding {
    final buildings = widget.schedule.buildings;
    if (_customLocation) {
      if (_buildingIndex >= 0 && _buildingIndex < buildings.length) {
        return buildings[_buildingIndex];
      }
      return null;
    }
    if (widget.defaultBuildingIndex >= 0 &&
        widget.defaultBuildingIndex < buildings.length) {
      return buildings[widget.defaultBuildingIndex];
    }
    return null;
  }

  /// 节次段选项：优先取楼宇配置的时间段；未被覆盖的节次补单节。
  List<PeriodTime> _periodOptions() {
    final b = _sourceBuilding;
    final covered = <int>{};
    final ranges = <PeriodTime>[];
    if (b != null) {
      for (final r in b.periodTimes) {
        ranges.add(r);
        for (var p = r.startPeriod; p <= r.endPeriod; p++) {
          covered.add(p);
        }
      }
    }
    for (var p = 1; p <= widget.schedule.periodsPerDay; p++) {
      if (!covered.contains(p)) {
        ranges.add(PeriodTime(
            startPeriod: p, endPeriod: p, start: '08:00', end: '09:40'));
      }
    }
    ranges.sort((a, b) => a.startPeriod.compareTo(b.startPeriod));
    return ranges;
  }

  /// 节次段选项：楼宇配置的时间段 + 未被覆盖的节次补单节；
  /// 编辑时若原节次段拆不开、需保留整段（如楼宇配置已变更），补一条以免丢失。
  List<PeriodTime> _options() {
    final options = _periodOptions();
    final i = widget.initial;
    if (i != null) {
      final key = _rangeKey(i.startPeriod, i.endPeriod);
      final covered =
          options.any((r) => _rangeKey(r.startPeriod, r.endPeriod) == key);
      if (!covered && _selectedRanges.contains(key)) {
        options.add(PeriodTime(
          startPeriod: i.startPeriod,
          endPeriod: i.endPeriod,
          start: i.start,
          end: i.end,
        ));
        options.sort((a, b) => a.startPeriod.compareTo(b.startPeriod));
      }
    }
    return options;
  }

  /// 当前选中的节次段（按节次排序）。
  List<PeriodTime> _selectedOptions() => [
        for (final r in _options())
          if (_selectedRanges.contains(_rangeKey(r.startPeriod, r.endPeriod)))
            r,
      ];

  /// 选择变化后：若合并结果恰为一段，就把上课/下课时间同步为该段
  /// 拼接后的首尾时间，以便像单选一样查看并手动编辑。
  void _syncTimes() {
    final runs = _mergeRuns(_selectedOptions());
    if (runs.length != 1) return;
    _start = _parseTime(runs.first.first.start);
    _end = _parseTime(runs.last.last.end);
  }

  /// 依据楼宇的时间段约束当前选择：剔除新楼宇中不存在的节次段。
  /// 不预选任何节次，交给用户自己勾选。
  void _applyBuildingRange({bool notify = true}) {
    void apply() {
      final options = _options();
      if (options.isEmpty) return;
      final valid = {
        for (final r in options) _rangeKey(r.startPeriod, r.endPeriod),
      };
      _selectedRanges = _selectedRanges.where(valid.contains).toSet();
      _syncTimes();
    }

    if (notify) {
      setState(apply);
    } else {
      apply();
    }
  }

  /// 勾选 / 取消某个节次段。
  void _toggleRange(PeriodTime r, bool selected) {
    setState(() {
      final key = _rangeKey(r.startPeriod, r.endPeriod);
      if (selected) {
        _selectedRanges.add(key);
      } else {
        _selectedRanges.remove(key);
      }
      _error = null;
      _syncTimes();
    });
  }

  @override
  void dispose() {
    _roomCtrl.dispose();
    super.dispose();
  }

  TimeOfDay _parseTime(String s) {
    final p = s.split(':');
    return TimeOfDay(
      hour: int.tryParse(p[0]) ?? 8,
      minute: int.tryParse(p[1]) ?? 0,
    );
  }

  String _fmt(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  int _min(TimeOfDay t) => t.hour * 60 + t.minute;

  Future<void> _pickTime(bool isStart) async {
    final t = await showClassPathTimePicker(
      context: context,
      initialTime: isStart ? _start : _end,
    );
    if (t != null) {
      setState(() {
        if (isStart) {
          _start = t;
        } else {
          _end = t;
        }
        _error = null;
      });
    }
  }

  void _save() {
    // 连续且其间无午/晚饭分隔的节次段合并为一条上课时间，其余各自成条。
    final runs = _mergeRuns(_selectedOptions());
    if (runs.isEmpty) {
      setState(() => _error = '请选择节次');
      return;
    }
    // 合并结果恰为一段时采用手动微调的时间。
    final useManualTime = runs.length == 1;
    if (useManualTime && _min(_end) <= _min(_start)) {
      setState(() => _error = '下课时间必须晚于上课时间');
      return;
    }
    if (_weeks == null || _weeks!.isEmpty) {
      setState(() => _error = '请选择上课周');
      return;
    }
    final room = _roomCtrl.text.trim();
    final building = _sourceBuilding?.name ?? '';
    // 仅当勾选「本节单独设置地点」时保存本节地点。
    CourseLocation? buildLocation() =>
        _customLocation && (building.isNotEmpty || room.isNotEmpty)
            ? CourseLocation(building: building, room: room)
            : null;
    Navigator.pop(context, <ClassTime>[
      for (final run in runs)
        ClassTime(
          weekday: _weekday,
          startPeriod: run.first.startPeriod,
          endPeriod: run.last.endPeriod,
          start: useManualTime ? _fmt(_start) : run.first.start,
          end: useManualTime ? _fmt(_end) : run.last.end,
          location: buildLocation(),
          weeks: _weeks == null ? null : List<int>.of(_weeks!),
        ),
    ]);
  }

  /// 把（已按节次排序的）节次段合并成若干「连续块」：
  /// 相邻两段首尾相接（前段止节 + 1 = 后段起节）且其间无午/晚饭分隔时合并，
  /// 否则断开。合并后的块起止时间取首段的上课时间与末段的下课时间。
  List<List<PeriodTime>> _mergeRuns(List<PeriodTime> selected) {
    final runs = <List<PeriodTime>>[];
    for (final r in selected) {
      if (runs.isNotEmpty) {
        final last = runs.last.last;
        if (r.startPeriod == last.endPeriod + 1 &&
            !_mealBetween(last.endPeriod, r.endPeriod)) {
          runs.last.add(r);
          continue;
        }
      }
      runs.add([r]);
    }
    return runs;
  }

  /// [fromPeriod, toPeriod) 之间是否有午/晚饭分隔。
  /// 第 X 节后的餐点位于第 X 与第 X+1 节之间。
  bool _mealBetween(int fromPeriod, int toPeriod) {
    final s = widget.schedule;
    for (var p = fromPeriod; p < toPeriod; p++) {
      if ((s.lunch.enabled && s.lunch.afterPeriod == p) ||
          (s.dinner.enabled && s.dinner.afterPeriod == p)) {
        return true;
      }
    }
    return false;
  }

  Future<void> _pickWeeks() async {
    // null（全部周）在对话框里展开为全选。
    final result = await showDialog<List<int>>(
      context: context,
      builder: (_) => _WeeksMultiDialog(
        totalWeeks: widget.schedule.totalWeeks,
        current: _weeks ??
            [for (var i = 1; i <= widget.schedule.totalWeeks; i++) i],
      ),
    );
    if (result != null) {
      setState(() {
        // 选满全部周时归一化为 null（全部周），避免冗余数据。
        _weeks = result.length >= widget.schedule.totalWeeks ? null : result;
        _error = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final buildings = widget.schedule.buildings;
    if (buildings.isEmpty) {
      return AlertDialog(
        title: const Text('上课时间'),
        content: const Text('请先在课程表设置中添加楼宇，再设置上课时间。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('知道了')),
        ],
      );
    }
    final options = _options();
    return AlertDialog(
      title: const Text('上课时间'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
              // 本节单独设置地点（勾选框：随对话框确定、课程表单保存生效）
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('本节单独设置地点'),
                subtitle: Text(
                  _customLocation
                      ? '此节的楼宇与房号将单独保存'
                      : '使用课程总体上课地点',
                  style: const TextStyle(fontSize: AppTypography.caption),
                ),
                value: _customLocation,
                onChanged: (v) {
                  final on = v ?? false;
                  setState(() {
                    _customLocation = on;
                    // 勾选时若尚无有效楼宇，回退到课程总体楼宇。
                    if (on) {
                      final buildings = widget.schedule.buildings;
                      if (_buildingIndex < 0 ||
                          _buildingIndex >= buildings.length) {
                        _buildingIndex = widget.defaultBuildingIndex;
                        if (_buildingIndex < 0 ||
                            _buildingIndex >= buildings.length) {
                          _buildingIndex = buildings.isNotEmpty ? 0 : -1;
                        }
                      }
                    }
                    // 楼宇来源变化后，按新楼宇的节次段时间重新校准选择。
                    _applyBuildingRange(notify: false);
                  });
                },
              ),
              const SizedBox(height: 8),
              // 仅当单独设置地点时才选择楼宇与房号。
              if (_customLocation) ...[
                if (buildings.length < 5)
                  _FlatChoiceChips<int>(
                    selected: _buildingIndex,
                    options: _buildingOptions(buildings),
                    onSelected: (v) {
                      _buildingIndex = v;
                      _applyBuildingRange();
                    },
                  )
                else
                  SearchSelectField<int>(
                    value: _buildingIndex >= 0 &&
                            _buildingIndex < buildings.length
                        ? _buildingIndex
                        : null,
                    label: '楼宇',
                    hintText: '请选择楼宇',
                    options: _buildingOptions(buildings),
                    onChanged: (v) {
                      _buildingIndex = v;
                      _applyBuildingRange();
                    },
                  ),
                const SizedBox(height: 12),
                AppFormField(
                  label: '房号 / 教室（选填）',
                  child: TextField(
                    controller: _roomCtrl,
                    decoration: appFieldDecoration(context),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              AppFormField(
                label: '星期几',
                child: DropdownButtonFormField<int>(
                  initialValue: _weekday,
                  isExpanded: true,
                  decoration: appFieldDecoration(
                    context,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                  ),
                  items: [
                    for (var w = 1; w <= 7; w++)
                      DropdownMenuItem(
                        value: w,
                        child: Text(_weekdayNames[w - 1]),
                      ),
                  ],
                  onChanged: (v) => setState(() => _weekday = v ?? 1),
                ),
              ),
              const SizedBox(height: 12),
              // 节次段：按所选楼宇的时间段提供，可多选（如同时选第1-2节、第5-6节）。
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '节次',
                  style: TextStyle(fontSize: AppTypography.caption, color: theme.colorScheme.outline),
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final r in options)
                      FilterChip(
                        label: Text(
                          '${r.label}  ${r.start}-${r.end}',
                          style: const TextStyle(fontSize: AppTypography.caption),
                        ),
                        shape: const RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.all(Radius.circular(8)),
                        ),
                        selectedColor: theme.colorScheme.primaryContainer,
                        checkmarkColor: theme.colorScheme.onPrimaryContainer,
                        labelStyle: TextStyle(
                          color: _selectedRanges.contains(
                                  _rangeKey(r.startPeriod, r.endPeriod))
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                        selected: _selectedRanges
                            .contains(_rangeKey(r.startPeriod, r.endPeriod)),
                        onSelected: (v) => _toggleRange(r, v),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // 合并结果恰为一段时，时间与单选一样可查看、手动编辑。
              if (_mergeRuns(_selectedOptions()).length == 1)
                Row(
                  children: [
                    Expanded(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('上课时间'),
                        subtitle: Text(_fmt(_start),
                            style: const TextStyle(fontSize: AppTypography.body)),
                        onTap: () => _pickTime(true),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text('-'),
                    ),
                    Expanded(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('下课时间'),
                        subtitle: Text(_fmt(_end),
                            style: const TextStyle(fontSize: AppTypography.body)),
                        onTap: () => _pickTime(false),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 8),
              // 上课周：null 表示全部周。
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('上课周'),
                subtitle: Text(
                  _weeks == null
                      ? '全部周'
                      : _weeks!.isEmpty
                          ? '未选择'
                          : ScheduleMath.weeksToText(_weeks!),
                  style: const TextStyle(fontSize: AppTypography.caption),
                ),
                trailing: TextButton(
                  onPressed: _pickWeeks,
                  child: const Text('选择'),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '时间已按楼宇时段填入，可手动调整',
                style: TextStyle(fontSize: AppTypography.caption, color: theme.colorScheme.outline),
              ),
                  ],
                ),
              ),
            ),
            // 校验提示固定在按钮上方，不会被内容滚动藏起来。
            if (_error != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _save, child: const Text('确定')),
      ],
    );
  }
}

// ================= 上课周多选对话框 =================

class _WeeksMultiDialog extends StatefulWidget {
  final int totalWeeks;
  final List<int> current;

  const _WeeksMultiDialog({required this.totalWeeks, required this.current});

  @override
  State<_WeeksMultiDialog> createState() => _WeeksMultiDialogState();
}

class _WeeksMultiDialogState extends State<_WeeksMultiDialog> {
  late final Set<int> _selected = Set.of(widget.current);
  final ScrollController _scroll = ScrollController();

  static const int _cols = 5;
  static const double _spacing = 6;

  // 拖动多选状态：按下时记录起点格子与统一状态（选/取消），
  // 移动超过点击容差后视为拖动，滑过的格子都应用该状态；点按由 onTap 切换。
  int? _downWeek;
  bool? _dragValue;
  Offset? _downPos;
  bool _dragging = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _setAll(Iterable<int> weeks) => setState(() {
        _selected
          ..clear()
          ..addAll(weeks);
      });

  /// 把 Listener 局部坐标换算为周次；无效位置返回 -1。
  int _weekAt(Offset local) {
    // 格子尺寸：5 列撑满 320 宽，每格约 59.2（间距 6）。
    final cell = (320 - _spacing * (_cols - 1)) / _cols;
    final x = local.dx;
    final y = local.dy + _scroll.offset; // 滚动后内容上移，补回偏移量
    if (x < 0 || y < 0) return -1;
    final col = (x / (cell + _spacing)).floor();
    final row = (y / (cell + _spacing)).floor();
    final index = row * _cols + col;
    return (index >= 0 && index < widget.totalWeeks) ? index + 1 : -1;
  }

  void _applyDrag(Offset local) {
    final week = _weekAt(local);
    if (week < 0) return;
    setState(() {
      if (_dragValue == true) {
        _selected.add(week);
      } else {
        _selected.remove(week);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('选择上课周'),
      content: SizedBox(
        width: 320,
        height: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 快捷操作：全选 / 清空 / 单周 / 双周
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                TextButton(
                  onPressed: () => _setAll(
                      [for (var i = 1; i <= widget.totalWeeks; i++) i]),
                  child: const Text('全选'),
                ),
                TextButton(
                  onPressed: () => setState(_selected.clear),
                  child: const Text('清空'),
                ),
                TextButton(
                  onPressed: () => _setAll(
                      [for (var i = 1; i <= widget.totalWeeks; i += 2) i]),
                  child: const Text('单周'),
                ),
                TextButton(
                  onPressed: () => _setAll(
                      [for (var i = 2; i <= widget.totalWeeks; i += 2) i]),
                  child: const Text('双周'),
                ),
              ],
            ),
            const Divider(height: 8),
            Expanded(
              // 拖动滑过格子即可连续多选（配合点选使用）。
              child: Listener(
                onPointerDown: (e) {
                  final w = _weekAt(e.localPosition);
                  _downWeek = w < 0 ? null : w;
                  _downPos = e.localPosition;
                  _dragValue = w < 0 ? null : !_selected.contains(w);
                  _dragging = false;
                },
                onPointerMove: (e) {
                  if (_downWeek == null) return;
                  // 未超过点击容差前仍是点按，交给 InkWell 的 onTap。
                  if (!_dragging) {
                    if ((e.localPosition - _downPos!).distance < 18) return;
                    _dragging = true;
                  }
                  _applyDrag(e.localPosition);
                },
                onPointerUp: (_) {
                  _downWeek = null;
                  _dragValue = null;
                  _downPos = null;
                  _dragging = false;
                },
                onPointerCancel: (_) {
                  _downWeek = null;
                  _dragValue = null;
                  _downPos = null;
                  _dragging = false;
                },
                child: SingleChildScrollView(
                  controller: _scroll,
                  child: GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: _cols,
                      mainAxisSpacing: _spacing,
                      crossAxisSpacing: _spacing,
                    ),
                    itemCount: widget.totalWeeks,
                    itemBuilder: (context, index) => _cell(index),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, List.of(_selected)..sort()),
          child: const Text('确定'),
        ),
      ],
    );
  }

  Widget _cell(int index) {
    final w = index + 1;
    final selected = _selected.contains(w);
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(8);
    final shape = RoundedSuperellipseBorder(borderRadius: radius);
    final overlay = selected ? scheme.onPrimary : scheme.onSurface;
    void toggle() => setState(() {
          if (selected) {
            _selected.remove(w);
          } else {
            _selected.add(w);
          }
        });
    return Semantics(
      button: true,
      selected: selected,
      label: '$w',
      onTap: toggle,
      excludeSemantics: true,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: ShapeDecoration(
              color: selected
                  ? scheme.primary
                  : scheme.surfaceContainerHighest,
              shape: RoundedSuperellipseBorder(
                borderRadius: radius,
                side: BorderSide(
                  color: selected ? scheme.primary : scheme.outlineVariant,
                  width: selected ? 1.5 : 1,
                ),
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              '$w',
              style: TextStyle(
                fontSize: AppTypography.body,
                fontWeight: selected ? FontWeight.w600 : null,
                color: selected ? scheme.onPrimary : scheme.onSurface,
              ),
            ),
          ),
          Material(
            type: MaterialType.transparency,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              customBorder: shape,
              onTap: toggle,
              hoverColor: overlay.withValues(alpha: 0.08),
              focusColor: overlay.withValues(alpha: 0.20),
              highlightColor: overlay.withValues(alpha: 0.12),
              splashColor: overlay.withValues(alpha: 0.22),
            ),
          ),
        ],
      ),
    );
  }
}

// ================= 颜色选择对话框 =================

class _ColorPickerDialog extends StatefulWidget {
  final int current;

  const _ColorPickerDialog({required this.current});
  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late HSLColor _hsl = HSLColor.fromColor(Color(widget.current));

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('选择颜色'),
      content: SizedBox(
        width: 340,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: 52,
                width: double.infinity,
                decoration: ShapeDecoration(
                  color: _hsl.toColor(),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: const BorderSide(color: Colors.black26),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              // 预设柔和色板
              SizedBox(
                height: 96,
                child: GridView.builder(
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 5,
                    mainAxisSpacing: 6,
                    crossAxisSpacing: 6,
                  ),
                  itemCount: ColorGenerator.palette.length,
                  itemBuilder: (context, index) {
                    final v = ColorGenerator.palette[index];
                    final swatch = Color(v);
                    final isCurrent = _hsl.toColor().toARGB32() == v;
                    final overlay = swatch.computeLuminance() > 0.5
                        ? Colors.black
                        : Colors.white;
                    final radius = BorderRadius.circular(8);
                    final shape = RoundedSuperellipseBorder(borderRadius: radius);
                    void selectColor() => setState(
                        () => _hsl = HSLColor.fromColor(swatch));
                    return Semantics(
                      button: true,
                      selected: isCurrent,
                      label: '预设颜色 ${index + 1}',
                      onTap: selectColor,
                      excludeSemantics: true,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Container(
                            decoration: ShapeDecoration(
                              color: swatch,
                              shape: RoundedSuperellipseBorder(
                                borderRadius: radius,
                                side: BorderSide(
                                  color: isCurrent
                                      ? Colors.black
                                      : Colors.black12,
                                  width: isCurrent ? 2 : 1,
                                ),
                              ),
                            ),
                          ),
                          Material(
                            type: MaterialType.transparency,
                            shape: shape,
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              customBorder: shape,
                              onTap: selectColor,
                              hoverColor: overlay.withValues(alpha: 0.10),
                              focusColor: overlay.withValues(alpha: 0.24),
                              highlightColor: overlay.withValues(alpha: 0.14),
                              splashColor: overlay.withValues(alpha: 0.24),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 4),
              _sliderRow('色相', _hsl.hue, 0, 360, (v) =>
                  setState(() => _hsl = _hsl.withHue(v)), (v) => '${v.round()}°'),
              _sliderRow('饱和', _hsl.saturation, 0, 1, (v) => setState(
                  () => _hsl = _hsl.withSaturation(v)), (v) => '${(v * 100).round()}%'),
              _sliderRow('亮度', _hsl.lightness, 0, 1, (v) => setState(
                  () => _hsl = _hsl.withLightness(v)), (v) => '${(v * 100).round()}%'),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _hsl.toColor().toARGB32()),
          child: const Text('确定'),
        ),
      ],
    );
  }

  Widget _sliderRow(String label, double value, double min, double max,
      ValueChanged<double> onChanged, String Function(double) labelOf) {
    return Row(
      children: [
        SizedBox(width: 36, child: Text(label, style: const TextStyle(fontSize: AppTypography.body))),
        Expanded(
          child: Slider(value: value, min: min, max: max, onChanged: onChanged),
        ),
        SizedBox(
          width: 44,
          child: Text(labelOf(value),
              textAlign: TextAlign.right, style: const TextStyle(fontSize: AppTypography.caption)),
        ),
      ],
    );
  }
}

// ================= 自定义提醒时间对话框 =================

/// 自定义提醒时间输入框。独立 State 管理 TextEditingController，
/// 在 dispose 中释放，避免对话框退出动画期间释放控制器导致框架异常。
class _CustomRemindDialog extends StatefulWidget {
  final int? initial;

  const _CustomRemindDialog({this.initial});

  @override
  State<_CustomRemindDialog> createState() => _CustomRemindDialogState();
}

class _CustomRemindDialogState extends State<_CustomRemindDialog> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initial?.toString() ?? '30');

  /// 分钟数的行内校验提示。
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('自定义提醒时间'),
      content: AppFormField(
        label: '分钟数',
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _ctrl,
                keyboardType: TextInputType.number,
                autofocus: true,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                decoration: appFieldDecoration(
                  context,
                  hintText: '如 30',
                  errorText: _error,
                ),
              ),
            ),
            const SizedBox(width: 8),
            const Padding(
              padding: EdgeInsets.only(top: 14),
              child: Text('分钟'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () {
            final v = int.tryParse(_ctrl.text.trim());
            if (v == null || v < 1 || v > 10080) {
              setState(() => _error = '请输入 1-10080 之间的分钟数');
              return;
            }
            Navigator.pop(context, v);
          },
          child: const Text('确定'),
        ),
      ],
    );
  }
}

