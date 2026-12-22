import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../models/app_settings.dart';
import '../models/course.dart';
import '../models/schedule.dart';
import '../services/holiday_service.dart';
import '../services/schedule_math.dart';
import 'course_block.dart';
import '../theme/app_typography.dart';

/// 课程表网格的横向滚动控制：用于把某一天的列滚动到屏幕中央。
class TimetableGridController {
  final ScrollController hScroll = ScrollController();

  /// 7 个星期的列宽（网格模式下含并排课的列更宽）。
  List<double> dayWidths = const [];

  /// 把某一天的列滚动到日期列区中央。滚动视图未就绪时返回 false。
  bool scrollToDay(int day, {bool animate = true}) {
    if (!hScroll.hasClients || dayWidths.length != 7) return false;
    final viewport = hScroll.position.viewportDimension;
    var x = 0.0;
    for (var d = 1; d < day; d++) {
      x += dayWidths[d - 1];
    }
    final offset = x + dayWidths[day - 1] / 2 - viewport / 2;
    final clamped = offset.clamp(0.0, hScroll.position.maxScrollExtent);
    if (animate) {
      hScroll.animateTo(
        clamped,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    } else {
      hScroll.jumpTo(clamped);
    }
    return true;
  }
}

class _CellEntry {
  final Course course;
  final ClassTime time;

  _CellEntry(this.course, this.time);
}

/// 课程表网格。
///
/// 三种显示模式（[TimetableMode]）：
/// - 单日模式：聚焦一天，左右滑动切换星期；默认当天居中；
/// - 单周模式：把所选周的一周并排显示（与整学期网格同布局），可选周次，左右滑动切换周次；
/// - 本学期模式：不分周，同一格子内多门课程左右分列。
///
/// 单日 / 单周模式按日期应用节假日调休：放假停课；调休补班日按课程表的
/// 调休安排（RescheduleDay）搬入「原本日期」那天的课。
class TimetableGrid extends StatefulWidget {
  final Schedule schedule;
  final List<Course> courses;
  final int week;
  final TimetableMode mode;
  final TimetableGridController controller;
  final void Function(Course course, ClassTime time) onCourseTap;

  /// 单日模式在周一/周日边界继续滑动、单周模式左右滑动时切换周次
  /// （上一周/下一周）。
  final ValueChanged<int>? onWeekChange;

  /// 国务院节假日调休缓存：date("YYYY-MM-DD") -> 是否放假。
  final Map<String, bool> holidays;

  const TimetableGrid({
    super.key,
    required this.schedule,
    required this.courses,
    required this.week,
    required this.mode,
    required this.controller,
    required this.onCourseTap,
    required this.holidays,
    this.onWeekChange,
  });

  @override
  State<TimetableGrid> createState() => _TimetableGridState();
}

class _TimetableGridState extends State<TimetableGrid>
    with TickerProviderStateMixin {
  // 基础尺寸：随缩放倍率 _scale 整体放大（列宽、行高、字号）。
  static const double baseLabelW = 54;
  static const double baseColW = 100; // 每列（星期）宽度，内容较多时横向滚动
  static const double baseRowH = 72;
  static const double baseHeaderH = 46;

  /// 运行时缩放倍率：Ctrl/Cmd+滚轮、触控板双指捏合调节。
  /// 不持久化，每次启动都是默认 1.0。
  double _scale = 1.0;
  static const double _minScale = 0.6;
  static const double _maxScale = 2.5;

  /// 网格模式：同一格内并排多门课时，该列加宽的比例。
  static const double _sharedColFactor = 1.5;

  /// 触控板双指缩放基准（PointerPanZoom 的 scale 是相对手势起点的累计值）。
  double _panZoomBase = 1.0;

  /// 移动端触摸捏合：当前按下的指针位置（pointer -> 位置）。
  final Map<int, Offset> _touchPointers = {};

  /// 触摸捏合起点：两指初始间距与当时的缩放倍率。
  double? _pinchBaseDist;
  double? _pinchBaseScale;

  /// 最近一次 build 计算的各列宽度（供滚动居中与缩放锚定使用）。
  List<double> _dayWidths = const [];

  /// 单日模式「聚焦当天」：当前居中显示第几天（0 基，0=周一 … 6=周日）。
  /// 用拖动手势 + 动画驱动，而非 PageView —— 自定义 Stack 才能控制
  /// 「当天遮挡邻天」的图层叠放顺序（中心最后画、盖在最上层）。
  double _pageValue = DateTime.now().weekday - 1;

  /// 翻页动画：以弹簧物理把 _pageValue 从 _pageFrom 滑到 _pageAnimTarget，
  /// 初速度来自松手时的拖动速度（单位：页/秒）。
  /// 在 initState 里初始化而不是懒加载：否则从未翻过页时，dispose()
  /// 里才首次访问并创建 Ticker，会在已停用节点上查 TickerMode 报错。
  late final AnimationController _pageAnim;
  double _pageFrom = 0;
  double _pageAnimTarget = 0;
  int _pageAnimToken = 0;

  /// 翻页弹簧：阻尼比 1.0，松手后不来回晃动，稳稳停在目标页。
  static final SpringDescription _pageSnapSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 500, ratio: 1.0);
  static const Tolerance _pageSnapTolerance =
      Tolerance(distance: 0.001, velocity: 0.05);

  /// 相邻卡片中心的间距（由布局阶段确定，拖动回调复用）。
  double _cardSpacing = 300;

  /// 单日模式聚焦视图共用的纵向滚动控制器：上下滑动时 7 张卡片一起动，
  /// 左右翻页时纵向位置保持一致、不会突然跳变。
  final ScrollController _dayVScroll = ScrollController();

  /// 网格模式（单周 / 本学期）的纵向滚动控制器：日期列区上下滚动。
  final ScrollController _gridVScroll = ScrollController();

  /// 当天卡片是否已按当前时间定位过纵向位置（切换课程表/周次/进入聚焦视图后重置）。
  bool _focusPositionsApplied = false;

  /// 是否跳过本周次切换后的自动居中：在周一/周日边界滑动（或单周模式
  /// 左右滑动）切换周次时，视图应停在当前页/位置而不是跳回「今天」。
  bool _suppressAutoCenterOnce = false;

  /// 换周过渡动画（单周横滑换周 / 单日边界切周）：控制器值表示
  /// 当前内容的水平位移（像素），用弹簧物理驱动，旧周滑出后再把新周滑入。
  late final AnimationController _weekTransitionAnim;
  static final SpringDescription _weekTransitionSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 500, ratio: 1.0);
  static const Tolerance _weekTransitionTolerance =
      Tolerance(distance: 0.25, velocity: 4);
  double _weekTransitionDir = 0; // +1: 上一周（向右），-1: 下一周（向左）
  int _weekTransitionStage = 0; // 0 空闲，1 旧周滑出，2 新周滑入
  int? _pendingWeek;
  double? _pendingLandPage; // 单日边界切周后要落到的页（0..6）
  bool _weekSwitching = false;
  double _weekSlideDistance = 120; // 换周时滑出/滑入的最大位移
  double _weekTransitionDistance = 120; // 本次换周开始时冻结的位移
  double _weekTransitionVelocity = 0; // 松手速度（像素/秒，沿方向为正）
  int _weekTransitionToken = 0;

  /// 单周模式左右滑动换周：外层 Listener 的原始指针跟踪状态。
  /// 宽屏没有横向滚动余量时任意左右拖都能识别；窄屏要等日期列滚到
  /// 对应边界后，继续越界的部分才累计，避免抢掉日期列本身的横向滚动。
  int? _weekSwipePointer;
  Offset _weekSwipeStart = Offset.zero;
  Duration _weekSwipeLastTime = Duration.zero;
  double _weekSwipeVelocityX = 0;
  double _weekSwipeOverscroll = 0;
  int _weekSwipeDir = 0; // +1: 向右（上一周），-1: 向左（下一周）
  bool _weekSwipeAxisDecided = false;
  bool _weekSwipeHorizontal = false;
  static const double _weekSwipeThreshold = 56;
  static const double _weekSwipeVelocityThreshold = 700;

  /// 触控板双指横滑（PointerPanZoom 且未缩放）的越界累计。
  bool _weekPanEnabled = false;
  double _weekPanOverscroll = 0;
  int _weekPanDir = 0;
  Duration _weekPanLastTime = Duration.zero;
  double _weekPanVelocityX = 0;

  double get _labelW => baseLabelW * _scale;
  double get _colW => baseColW * _scale;
  double get _rowH => baseRowH * _scale;
  double get _headerH => baseHeaderH * _scale;

  /// 单日模式聚焦视图：卡片顶部日期标题的高度。
  double get _focusHeaderH => 44 * _scale;

  /// 聚焦视图左侧节次标签列宽度：只显示节次编号，比学期视图的标签列更窄。
  double get _focusLabelW => 34 * _scale;

  /// 聚焦视图单日卡片内容的总高度：各节次行 + 餐条高度之和。
  /// 日期标题行不在此列——它固定在纵向滚动之外（见 _buildFocusView）。
  double _focusContentHeight() {
    var h = 0.0;
    for (var p = 1; p <= widget.schedule.periodsPerDay; p++) {
      h += _rowH + _mealHeight(p);
    }
    return h;
  }

  /// 卡片区底部给向下投影预留的溢出空间，避免阴影被 ClipRect 裁掉。
  /// 双层投影最大向下延伸约 8 + 18 = 26（乘 _scale），取 28 留余量。
  double get _focusShadowInset => 28 * _scale;

  @override
  void initState() {
    super.initState();
    _pageAnim = AnimationController.unbounded(vsync: this)
      ..value = _pageValue
      ..addListener(_onPageAnimTick);
    _weekTransitionAnim = AnimationController.unbounded(vsync: this);
    _centerTodayAfterFrame();
  }

  @override
  void didUpdateWidget(TimetableGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切换课程表、切换显示模式或切换周次后，都重新把视图定位到当天。
    // 注意：不要按“所选周课程最集中的列”定位——课程集中在周一时居中偏移为负，
    // 被 clamp 到 0 会导致视图贴左（用户反馈的“跑左边”问题）。
    final modeChanged = oldWidget.mode != widget.mode;
    final weekChanged = oldWidget.week != widget.week;
    if (modeChanged || oldWidget.schedule.id != widget.schedule.id) {
      _weekSwipePointer = null;
      _weekSwipeDir = 0;
      _weekSwipeOverscroll = 0;
      _weekSwipeAxisDecided = false;
      _weekSwipeHorizontal = false;
      _weekPanEnabled = false;
      _weekPanOverscroll = 0;
      _weekPanDir = 0;
      _weekPanLastTime = Duration.zero;
      _weekPanVelocityX = 0;
      _pageAnim.stop();
      _pageAnimToken++;
      _weekTransitionToken++;
      _weekTransitionAnim.stop();
      _weekTransitionAnim.value = 0;
      _weekTransitionStage = 0;
      _pendingWeek = null;
      _pendingLandPage = null;
      _weekSwitching = false;
      _weekTransitionDir = 0;
      _weekTransitionVelocity = 0;
    }
    if (oldWidget.schedule.id != widget.schedule.id ||
        modeChanged ||
        (weekChanged && widget.mode != TimetableMode.semester)) {
      if (_suppressAutoCenterOnce) {
        // 边界滑动切换周次：保持当前横向页（边界日）与纵向位置不变，
        // 既不跳回「今天」，也不重新定位纵向滚动。
        _suppressAutoCenterOnce = false;
      } else {
        _focusPositionsApplied = false;
        _centerTodayAfterFrame();
      }
    }
  }

  /// 首帧布局完成后把当天列滚动到屏幕中央。
  void _centerTodayAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _centerToday(remaining: 2),
    );
  }

  /// 居中到当天：单日模式切到「今天」那一页，网格模式滚动到当天那列。
  /// 连续几帧重复确认，兜底滚动位置被后续布局（如底部考试面板高度变化）
  /// 重置、或首帧尚未就绪的情况。
  void _centerToday({required int remaining}) {
    if (!mounted) return;
    if (widget.mode == TimetableMode.day) {
      // 聚焦视图：直接切到「今天」那一页。
      final today = DateTime.now().weekday - 1;
      if (_pageValue != today) {
        setState(() => _pageValue = today.toDouble());
      }
    } else {
      widget.controller.dayWidths = _dayWidths;
      widget.controller.scrollToDay(DateTime.now().weekday, animate: false);
    }
    if (remaining > 0) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _centerToday(remaining: remaining - 1),
      );
    }
  }

  /// 缩放一档（Ctrl/Cmd+滚轮）：delta 为正放大、负缩小。
  void _zoomBy(double delta) => _applyScale(_scale + delta);

  /// 应用新缩放倍率，并保持视口中央的内容位置不变。
  void _applyScale(double v) {
    final next = v.clamp(_minScale, _maxScale);
    if (next == _scale) return;
    final ctrl = widget.controller;
    // 记录缩放前视口中央在日期列内容中的相对位置（横向滚动只包含日期列）。
    final oldTotal = _dayWidths.fold(0.0, (a, b) => a + b);
    double? centerFrac;
    if (ctrl.hScroll.hasClients) {
      final viewport = ctrl.hScroll.position.viewportDimension;
      centerFrac = (ctrl.hScroll.offset + viewport / 2) / oldTotal;
    }
    setState(() => _scale = next);
    if (centerFrac != null) {
      // 闭包内捕获的非空副本：避免可空提升问题。
      final double frac = centerFrac;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !ctrl.hScroll.hasClients) return;
        final viewport = ctrl.hScroll.position.viewportDimension;
        final newTotal = _dayWidths.fold(0.0, (a, b) => a + b);
        final newCenter = newTotal * frac;
        ctrl.hScroll.jumpTo(
          (newCenter - viewport / 2).clamp(
            0.0,
            ctrl.hScroll.position.maxScrollExtent,
          ),
        );
      });
    }
  }

  /// 指针滚轮信号：按住 Ctrl/Cmd 时缩放，否则交给默认滚动。
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent &&
        (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed)) {
      _zoomBy(event.scrollDelta.dy < 0 ? 0.12 : -0.12);
    }
  }

  /// 触控板双指手势开始：记录缩放基准，并准备识别单周横滑换周。
  void _onPanZoomStart(PointerPanZoomStartEvent event) {
    _panZoomBase = _scale;
    _weekPanEnabled = widget.mode == TimetableMode.week;
    _weekPanOverscroll = 0;
    _weekPanDir = 0;
    _weekPanLastTime = event.timeStamp;
    _weekPanVelocityX = 0;
  }

  /// 触控板双指捏合：scale 是相对手势起点的累计倍率。
  /// 未缩放时若处于单周模式，则把横向平移当作左右滑动累计。
  void _onPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    _applyScale(_panZoomBase * event.scale);
    if (!_weekPanEnabled) return;
    if ((event.scale - 1).abs() > 0.02) {
      // 本次是缩放而不是横滑：取消横滑识别，避免捏合时误切周。
      _weekPanEnabled = false;
      _weekPanOverscroll = 0;
      _weekPanDir = 0;
      return;
    }
    final dx = event.panDelta.dx;
    final dtUs = (event.timeStamp - _weekPanLastTime).inMicroseconds;
    if (dtUs > 0) {
      final instant = dx / (dtUs / 1e6);
      _weekPanVelocityX = _weekPanVelocityX == 0
          ? instant
          : _weekPanVelocityX * 0.35 + instant * 0.65;
    }
    _weekPanLastTime = event.timeStamp;
    if (dx.abs() < 0.01) return;
    final state = _applyWeekOverscroll(
      dir: _weekPanDir,
      overscroll: _weekPanOverscroll,
      dx: dx,
    );
    _weekPanDir = state.dir;
    _weekPanOverscroll = state.overscroll;
  }

  void _onPanZoomEnd(PointerPanZoomEndEvent event) {
    if (!_weekPanEnabled) {
      _weekPanEnabled = false;
      _weekPanOverscroll = 0;
      _weekPanDir = 0;
      _weekPanVelocityX = 0;
      return;
    }
    _weekPanEnabled = false;
    final dir = _weekPanDir;
    final overscroll = _weekPanOverscroll;
    final velocity = _weekPanVelocityX;
    _weekPanOverscroll = 0;
    _weekPanDir = 0;
    _weekPanVelocityX = 0;
    if (dir == 0) return;
    _finishWeekSwipeGesture(
      overscroll: overscroll,
      dir: dir,
      velocityX: velocity,
    );
  }

  /// 移动端触摸双指捏合：按两指间距相对起点的变化驱动缩放。
  /// 单指时不动（长度不足 2），因此不会与网格的拖动滚动抢手势。
  void _updatePinch() {
    if (_touchPointers.length != 2) return;
    final pts = _touchPointers.values.toList();
    final dist = (pts[0] - pts[1]).distance;
    if (_pinchBaseDist == null || _pinchBaseDist! <= 0) {
      _pinchBaseDist = dist;
      _pinchBaseScale = _scale;
      return;
    }
    _applyScale(_pinchBaseScale! * (dist / _pinchBaseDist!));
  }

  void _onTouchPointerDown(PointerDownEvent e) {
    final wasEmpty = _touchPointers.isEmpty;
    _touchPointers[e.pointer] = e.localPosition;
    if (widget.mode == TimetableMode.week) {
      if (wasEmpty) {
        _weekSwipePointer = e.pointer;
        _weekSwipeStart = e.localPosition;
        _weekSwipeLastTime = e.timeStamp;
        _weekSwipeVelocityX = 0;
        _weekSwipeOverscroll = 0;
        _weekSwipeDir = 0;
        _weekSwipeAxisDecided = false;
        _weekSwipeHorizontal = false;
      } else {
        // 第二根手指按下：进入双指缩放，不再识别横滑换周。
        _weekSwipePointer = null;
      }
    }
    _updatePinch();
  }

  void _onTouchPointerMove(PointerMoveEvent e) {
    if (_touchPointers.containsKey(e.pointer)) {
      _touchPointers[e.pointer] = e.localPosition;
      _updatePinch();
    }
    if (_weekSwipePointer == e.pointer && _touchPointers.length == 1) {
      _updateWeekSwipe(e);
    }
  }

  void _onTouchPointerEnd(PointerEvent e) {
    if (_weekSwipePointer == e.pointer) {
      _finishWeekSwipe(cancelled: e is PointerCancelEvent);
    }
    if (_touchPointers.remove(e.pointer) != null) {
      _pinchBaseDist = null;
      _pinchBaseScale = null;
    }
  }

  void _onTouchPointerCancel(PointerCancelEvent e) => _onTouchPointerEnd(e);

  /// 判断当前横向滚动位置：宽屏时 min == max，两个边界同时成立。
  ({int dir, double overscroll}) _applyWeekOverscroll({
    required int dir,
    required double overscroll,
    required double dx,
  }) {
    var atMin = true;
    var atMax = true;
    final ctrl = widget.controller.hScroll;
    if (ctrl.hasClients) {
      final position = ctrl.position;
      atMin = position.pixels <= position.minScrollExtent + 0.5;
      atMax = position.pixels >= position.maxScrollExtent - 0.5;
    }
    if (dx < 0 && atMax) {
      if (dir != -1) {
        dir = -1;
        overscroll = 0;
      }
      return (dir: dir, overscroll: overscroll + dx);
    }
    if (dx > 0 && atMin) {
      if (dir != 1) {
        dir = 1;
        overscroll = 0;
      }
      return (dir: dir, overscroll: overscroll + dx);
    }
    // 日期列还在内部滚动，清空此前累计的越界量。
    return (dir: 0, overscroll: 0);
  }

  void _updateWeekSwipe(PointerMoveEvent e) {
    if (widget.mode != TimetableMode.week) {
      _weekSwipePointer = null;
      return;
    }
    final fromStart = e.localPosition - _weekSwipeStart;
    if (!_weekSwipeAxisDecided) {
      if (fromStart.distance < 10) return;
      _weekSwipeAxisDecided = true;
      _weekSwipeHorizontal =
          fromStart.dx.abs() > fromStart.dy.abs() * 1.2;
      if (!_weekSwipeHorizontal) {
        // 纵向滚动：本次手势不参与换周识别。
        _weekSwipePointer = null;
        return;
      }
      _weekSwipeLastTime = e.timeStamp;
    }
    final dtUs = (e.timeStamp - _weekSwipeLastTime).inMicroseconds;
    if (dtUs > 0) {
      final instant = e.localDelta.dx / (dtUs / 1e6);
      _weekSwipeVelocityX = _weekSwipeVelocityX == 0
          ? instant
          : _weekSwipeVelocityX * 0.35 + instant * 0.65;
    }
    _weekSwipeLastTime = e.timeStamp;
    final dx = e.localDelta.dx;
    if (dx.abs() < 0.01) return;
    final state = _applyWeekOverscroll(
      dir: _weekSwipeDir,
      overscroll: _weekSwipeOverscroll,
      dx: dx,
    );
    _weekSwipeDir = state.dir;
    _weekSwipeOverscroll = state.overscroll;
  }

  void _finishWeekSwipe({required bool cancelled}) {
    _weekSwipePointer = null;
    final dir = _weekSwipeDir;
    final overscroll = _weekSwipeOverscroll;
    final velocity = _weekSwipeVelocityX;
    final horizontal = _weekSwipeHorizontal;
    _weekSwipeDir = 0;
    _weekSwipeOverscroll = 0;
    _weekSwipeVelocityX = 0;
    _weekSwipeHorizontal = false;
    _weekSwipeAxisDecided = false;
    if (cancelled || !horizontal || dir == 0) return;
    _finishWeekSwipeGesture(
      overscroll: overscroll,
      dir: dir,
      velocityX: velocity,
    );
  }

  void _finishWeekSwipeGesture({
    required double overscroll,
    required int dir,
    required double velocityX,
  }) {
    if (_weekSwitching || dir == 0 || overscroll * dir < 0) return;
    final byDistance = overscroll.abs() >= _weekSwipeThreshold;
    final byVelocity = velocityX.abs() >= _weekSwipeVelocityThreshold &&
        overscroll.abs() >= 12;
    if (!byDistance && !byVelocity) return;
    if (dir < 0) {
      if (widget.week < widget.schedule.totalWeeks) {
        _switchWeekBySwipe(widget.week + 1, dir, velocityX);
      }
    } else {
      if (widget.week > 1) {
        _switchWeekBySwipe(widget.week - 1, dir, velocityX);
      }
    }
  }

  /// 单周模式横滑切换周次：沿滑动方向把旧周滑出，再让新周从反方向滑入
  /// 并淡入；整个过渡期间保持日期列横向滚动位置不变。
  void _switchWeekBySwipe(int newWeek, int dir, double velocityX) {
    _startWeekSwitch(
      newWeek: newWeek,
      dir: dir,
      velocityX: velocityX,
      landPage: null,
    );
  }

  /// 各列宽度：网格模式（单周 / 本学期）下，含并排多门课的列按
  /// _sharedColFactor 加宽；单日模式各列等宽。
  List<double> _dayWidthsOf(Map<String, List<_CellEntry>> cellMap) {
    if (widget.mode == TimetableMode.day) {
      return [for (var i = 0; i < 7; i++) _colW];
    }
    final shared = <int>{};
    for (var w = 1; w <= 7; w++) {
      for (var p = 1; p <= widget.schedule.periodsPerDay; p++) {
        final entries = cellMap['${w}_$p'];
        if (entries == null ||
            entries.length < 2 ||
            entries.map((e) => e.course.uid).toSet().length < 2) {
          continue;
        }
        shared.add(w);
        break;
      }
    }
    return [
      for (var w = 1; w <= 7; w++)
        shared.contains(w) ? _colW * _sharedColFactor : _colW,
    ];
  }

  @override
  void dispose() {
    _pageAnim.dispose();
    _weekTransitionAnim.dispose();
    _dayVScroll.dispose();
    _gridVScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final headerWeek = widget.mode == TimetableMode.semester
        ? ScheduleMath.currentWeekOfNow(widget.schedule)
        : widget.week;

    // 统计每个「星期x + 第y节」格子里的课程（挂在节次段的起始节下）。
    final cellMap = <String, List<_CellEntry>>{};
    // 单日 / 单周模式下调休补班：补班日照搬其 source（指定日期）那天的课，
    // 因此需按指定日期匹配，而不能只按星期几匹配。
    // rescheduleSources: 补班日所在星期几 → source 日期。
    final rescheduleSources = <int, DateTime>{};
    if (widget.mode != TimetableMode.semester) {
      for (final r in widget.schedule.reschedules) {
        final target = DateTime.parse(r.date);
        if (ScheduleMath.weekNumberOf(widget.schedule, target) != widget.week) {
          continue;
        }
        rescheduleSources[target.weekday] = DateTime.parse(r.source);
      }
    }
    for (final course in widget.courses) {
      if (course.scheduleId != widget.schedule.id) continue;
      for (final ct in course.classTimes) {
        if (widget.mode != TimetableMode.semester) {
          final date = ScheduleMath.dateOf(
            widget.week,
            ct.weekday,
            widget.schedule,
          );
          final dateKey = ScheduleMath.dateStr(date);
          final isRest = HolidayService.isRest(widget.holidays, dateKey);
          // 每组上课时间独立控制上课周：null 表示全部周，否则仅所选周显示。
          final inThisWeek = ct.weeks == null || ct.weeks!.contains(widget.week);

          // 非休息日：正常放在自己的 weekday 列。
          if (inThisWeek && !isRest) {
            final key = '${ct.weekday}_${ct.startPeriod}';
            cellMap.putIfAbsent(key, () => []).add(_CellEntry(course, ct));
          }

          // 调休：补班日显示 source 指定日期那天的课——
          // 需与 source 的星期几相同，且在 source 所在周有课。
          for (final entry in rescheduleSources.entries) {
            final srcDt = entry.value;
            if (ct.weekday != srcDt.weekday) continue;
            final srcWeek = ScheduleMath.weekNumberOf(widget.schedule, srcDt);
            if (ct.weeks != null && !ct.weeks!.contains(srcWeek)) continue;
            final resKey = '${entry.key}_${ct.startPeriod}';
            cellMap.putIfAbsent(resKey, () => []).add(_CellEntry(course, ct));
          }

          continue;
        }
        // 本学期模式：直接放在自己的 weekday 列。
        final key = '${ct.weekday}_${ct.startPeriod}';
        cellMap.putIfAbsent(key, () => []).add(_CellEntry(course, ct));
      }
    }

    // 计算各列宽度（网格模式下含并排课的列加宽），供布局与滚动居中使用。
    _dayWidths = _dayWidthsOf(cellMap);
    // 同步到控制器，保证缩放后“跳转到某一天”仍用最新尺寸定位。
    widget.controller.dayWidths = _dayWidths;

    return LayoutBuilder(
      builder: (context, constraints) {
        // 外层 Listener 拦截 Ctrl/Cmd+滚轮与触控板双指手势做缩放；
        // 此时内层 Scrollable 通过 _ZoomWheelPhysics 拒绝消费指针信号，
        // 让事件冒泡到这里。普通滚轮与拖动滚动不受影响。
        final content = widget.mode == TimetableMode.day
            ? _buildFocusView(theme, headerWeek, cellMap)
            : _buildGridView(theme, headerWeek, cellMap);
        _weekSlideDistance = math.min(constraints.maxWidth * 0.16, 140.0);
        final Widget child = ClipRect(
          child: AnimatedBuilder(
            animation: _weekTransitionAnim,
            child: content,
            builder: (context, grid) {
              if (grid == null) return const SizedBox.shrink();
              if (_weekTransitionStage == 0) {
                // 空闲时也保持同样的包装层级，避免切换瞬间子树被重建
                // （否则单日视图的 ScrollController 会短暂挂到两个滚动视图上）。
                return Opacity(
                  opacity: 1,
                  child: Transform.translate(
                    offset: Offset.zero,
                    child: grid,
                  ),
                );
              }
              final dir = _weekTransitionDir;
              final dist = _weekTransitionDistance;
              final raw = _weekTransitionAnim.value;
              final double dx;
              final double opacity;
              if (_weekTransitionStage == 1) {
                // 旧周沿滑动方向滑出并淡出，位移由弹簧控制器直接给出。
                final t = (raw * dir / dist).clamp(0.0, 1.0);
                dx = dir * dist * t;
                opacity = 1 - t;
              } else {
                // 新周从滑动方向的反侧滑入并淡入。
                final t = (1 + raw * dir / dist).clamp(0.0, 1.0);
                dx = -dir * dist * (1 - t);
                opacity = t;
              }
              return Opacity(
                opacity: opacity.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(dx, 0),
                  child: grid,
                ),
              );
            },
          ),
        );
        return Listener(
          onPointerSignal: _onPointerSignal,
          onPointerPanZoomStart: _onPanZoomStart,
          onPointerPanZoomUpdate: _onPanZoomUpdate,
          onPointerPanZoomEnd: _onPanZoomEnd,
          // 移动端触摸双指捏合缩放（桌面触控板走上面的 PanZoom 事件）。
          onPointerDown: _onTouchPointerDown,
          onPointerMove: _onTouchPointerMove,
          onPointerUp: _onTouchPointerEnd,
          onPointerCancel: _onTouchPointerCancel,
          child: child,
        );
      },
    );
  }

  /// 网格模式（单周 / 本学期）的整张网格：左侧节次列 + 7 天列。
  /// 单周模式只显示所选周，本学期模式显示全部，区别仅在 [build] 中计算出的
  /// cellMap 与表头周次。
  ///
  /// 与单日模式一样把节次列和日期行固定在屏幕上：
  /// - 顶部日期行固定在顶部，不随课程内容纵向滚走，只随日期列左右同步滚动；
  /// - 左侧节次列固定在左侧，不随课程内容横向滚走，只随日期列区上下同步滚动。
  Widget _buildGridView(
    ThemeData theme,
    int headerWeek,
    Map<String, List<_CellEntry>> cellMap,
  ) {
    final hScroll = widget.controller.hScroll;
    return Column(
      children: [
        // 固定表头行：不参与纵向滚动；日期格被动跟随日期列区的横向偏移，
        // 包括越界回弹期间的偏移，避免表头与日期列错位。
        Row(
          children: [
            SizedBox(
              width: _labelW,
              height: _headerH,
              child: Center(
                child: Text(
                  '节次',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
            ),
            Expanded(
              child: SizedBox(
                height: _headerH,
                child: ClipRect(
                  child: _ScrollForwarder(
                    controller: hScroll,
                    axis: Axis.horizontal,
                    child: AnimatedBuilder(
                      animation: hScroll,
                      builder: (context, child) {
                        final offset =
                            hScroll.hasClients ? hScroll.offset : 0.0;
                        return Transform.translate(
                          offset: Offset(-offset, 0),
                          child: child,
                        );
                      },
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: 0,
                        maxWidth: double.infinity,
                        minHeight: _headerH,
                        maxHeight: _headerH,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var w = 1; w <= 7; w++)
                              SizedBox(
                                width: _dayWidths[w - 1],
                                height: _headerH,
                                child: _buildHeaderCell(w, headerWeek, theme),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 固定节次列：不参与横向滚动，被动跟随日期列区的纵向偏移，
              // 同样跟着越界回弹一起移动。
              SizedBox(
                width: _labelW,
                child: ClipRect(
                  child: _ScrollForwarder(
                    controller: _gridVScroll,
                    axis: Axis.vertical,
                    child: AnimatedBuilder(
                      animation: _gridVScroll,
                      builder: (context, child) {
                        final offset = _gridVScroll.hasClients
                            ? _gridVScroll.offset
                            : 0.0;
                        return Transform.translate(
                          offset: Offset(0, -offset),
                          child: child,
                        );
                      },
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: _labelW,
                        maxWidth: _labelW,
                        minHeight: 0,
                        maxHeight: double.infinity,
                        child: _buildLabelColumn(theme),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  controller: hScroll,
                  scrollDirection: Axis.horizontal,
                  physics: const _ZoomWheelPhysics(),
                  child: SingleChildScrollView(
                    controller: _gridVScroll,
                    physics: const _ZoomWheelPhysics(),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var w = 1; w <= 7; w++)
                          _buildDayColumn(w, cellMap, theme),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 单日模式「聚焦当天」视图：
  /// - 当天卡片居中、最宽、最清晰，左右两天缩小、虚化、被当天遮挡一点；
  /// - 左右滑动切换日期；
  /// - 外层共用一个纵向滚动，上下滑动时 7 张卡片整体一起动；
  /// - 首帧按当前时间定位当天纵向位置（正在上/下一节/当天最后一节）。
  Widget _buildFocusView(
    ThemeData theme,
    int headerWeek,
    Map<String, List<_CellEntry>> cellMap,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final vw = constraints.maxWidth;
        // 左侧节次标签列占 _focusLabelW，卡片区为剩余宽度。
        final labelW = _focusLabelW;
        final areaW = math.max(vw - labelW, 1.0);
        // 桌面端也保持手机般的居中比例：按最小宽度排版并居中显示。
        final effW = math.min(areaW, 520.0);
        _cardSpacing = effW * 0.74;
        final cardW = effW * 0.88;
        final contentH = _focusContentHeight();
        final cardAreaH = contentH + _focusShadowInset;
        // 卡片区的纵向视口高度（标题行在滚动区之外）。首帧布局前滚动
        // 位置还没测出 viewportDimension，这里直接用布局约束算，避免
        // 边界占位卡读取未初始化的 viewportDimension 触发空指针异常。
        final viewportH = math.max(constraints.maxHeight - _focusHeaderH, 0.0);
        final page = _pageValue;
        final cards = <(double, Widget)>[];
        final headers = <(double, Widget)>[];
        for (var w = 1; w <= 7; w++) {
          // 星期序号越大越靠右（周一在最左、周日在最右）。
          final d = (w - 1) - page;
          if (d.abs() > 1.15) continue; // 只构建可见的卡片
          final t = d.abs().clamp(0.0, 1.0);
          cards.add((
            d.abs(),
            _buildDayCard(w, d, t, areaW, cardW, theme, headerWeek, cellMap),
          ));
          // 标题行与卡片同一轨迹：一起左右平移、模糊、变淡。
          headers.add((
            d.abs(),
            _buildFocusHeaderCell(w, d, t, areaW, cardW, theme, headerWeek),
          ));
        }
        // 周一左侧、周日右侧的「上一周 / 下一周」占位卡：平时作为边界预览，
        // 越界拉出后继续滑动即可切换周次。
        const edgeWeeks = <int, String>{-1: '上一周', 7: '下一周'};
        for (final e in edgeWeeks.entries) {
          final d = e.key - page;
          if (d.abs() > 1.15) continue; // 只在边界附近可见
          final t = d.abs().clamp(0.0, 1.0);
          cards.add((
            d.abs(),
            _buildWeekEdgeCard(e.value, d, t, areaW, cardW, viewportH, theme),
          ));
        }
        // 距离中心越远越先画，最后画的「当天」盖在邻天之上形成遮挡。
        cards.sort((a, b) => b.$1.compareTo(a.$1));
        headers.sort((a, b) => b.$1.compareTo(a.$1));
        if (!_focusPositionsApplied) {
          _focusPositionsApplied = true;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _applyFocusPositions(cellMap),
          );
        }
        final weekKey = ValueKey('${widget.schedule.id}-week${widget.week}');
        // 横向翻页手势包住整个聚焦视图（固定标题行 + 纵向滚动区）：
        // 按住标题或卡片都能左右翻页，纵向滚动仍由内层滚动视图处理。
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: _onPageDragStart,
          onHorizontalDragUpdate: _onPageDragUpdate,
          onHorizontalDragEnd: _onPageDragEnd,
          onHorizontalDragCancel: _onPageDragCancel,
          child: Column(
            children: [
              // 固定的日期标题行：位于纵向滚动之外，上下滑动时始终停留在
              // 顶部；只随横向翻页左右移动（与下方卡片同一轨迹）。
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 与下方节次标签列对应的「节次」表头格：样式与右侧日期
                  // 标题格统一（背景、上圆角、底边线）。滚动时节次编号滚到
                  // 标题行下方被其背景自然衔接，不再是透明的空白占位。
                  Container(
                    width: labelW,
                    height: _focusHeaderH,
                    decoration: ShapeDecoration(
                      color: theme.colorScheme.surfaceContainerLowest,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(16 * _scale),
                        ),
                      ),
                    ),
                    foregroundDecoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: theme.dividerColor.withValues(alpha: 0.4),
                        ),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '节次',
                      style: TextStyle(
                        fontSize: AppTypography.caption,
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ),
                  Expanded(
                    child: ClipRect(
                      child: SizedBox(
                        height: _focusHeaderH,
                        // 切换周次由外层弹簧过渡统一处理；非滑动切周时
                        // （例如顶部周选择器）继续用淡入淡出过渡。
                        child: _weekSwitching
                            ? Stack(
                                key: weekKey,
                                clipBehavior: Clip.none,
                                children: [for (final h in headers) h.$2],
                              )
                            : AnimatedSwitcher(
                                duration: const Duration(milliseconds: 240),
                                switchInCurve: Curves.easeOut,
                                switchOutCurve: Curves.easeIn,
                                child: Stack(
                                  key: weekKey,
                                  clipBehavior: Clip.none,
                                  children: [for (final h in headers) h.$2],
                                ),
                              ),
                      ),
                    ),
                  ),
                ],
              ),
              // 下方卡片区：整个聚焦视图共用一条纵向滚动，上下滑动卡片与
              // 左侧标签列一起动；左右翻页时纵向位置保持一致、不会突然跳变。
              Expanded(
                child: ClipRect(
                  child: SingleChildScrollView(
                    controller: _dayVScroll,
                    physics: const _ZoomWheelPhysics(),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 左侧节次编号列：与各卡片的行对齐，并随卡片一起纵向
                        // 滚动；餐条位置留空不写字、不上色。
                        _buildLabelColumn(
                          theme,
                          width: _focusLabelW,
                          showMealText: false,
                        ),
                        Expanded(
                          child: ClipRect(
                            // 把卡片裁切在卡片区内：邻天卡片不会溢到左侧标签
                            // 列上（否则半透明的卡片会盖住节次编号，看起来像
                            // “透明的”）。
                            child: SizedBox(
                              width: areaW,
                              height: cardAreaH,
                              // 同上：滑动换周由外层弹簧过渡负责，避免双重动画。
                              child: _weekSwitching
                                  ? Stack(
                                      key: weekKey,
                                      clipBehavior: Clip.none,
                                      children: [for (final c in cards) c.$2],
                                    )
                                  : AnimatedSwitcher(
                                      duration: const Duration(milliseconds: 240),
                                      switchInCurve: Curves.easeOut,
                                      switchOutCurve: Curves.easeIn,
                                      child: Stack(
                                        key: weekKey,
                                        clipBehavior: Clip.none,
                                        children: [for (final c in cards) c.$2],
                                      ),
                                    ),
                            ),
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
    );
  }

  /// 一张「当天卡片」：按与中心页的偏移 [d] 平移，按距离 [t] 缩小、虚化、变暗。
  Widget _buildDayCard(
    int w,
    double d,
    double t,
    double vw,
    double cardW,
    ThemeData theme,
    int headerWeek,
    Map<String, List<_CellEntry>> cellMap,
  ) {
    final dx = d * _cardSpacing;
    final scale = 1 - 0.1 * t;
    final blur = 1.8 * t;
    final opacity = 1 - 0.3 * t;
    Widget body = _buildDayCardBody(w, cardW, theme, headerWeek, cellMap);
    if (blur > 0) {
      body = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: body,
      );
    }
    // 非当天（虚化的邻天）卡片：点击整张卡片直接翻到那一天；
    // 用 IgnorePointer 屏蔽卡内课程格子的点击，避免误打开课程详情。
    if (d.abs() > 0.001) {
      body = _TapSurface(
        borderRadius: BorderRadius.vertical(
          bottom: Radius.circular(16 * _scale),
        ),
        semanticLabel:
            '切换到${ScheduleMath.weekdayName(w)} ${ScheduleMath.formatMd(ScheduleMath.dateOf(headerWeek, w, widget.schedule))}',
        onTap: () => _animatePageTo((w - 1).toDouble()),
        child: IgnorePointer(child: body),
      );
    }
    body = Padding(
      padding: EdgeInsets.symmetric(horizontal: 5 * _scale),
      child: body,
    );
    return Positioned(
      left: vw / 2 + dx - cardW / 2,
      top: 0,
      bottom: _focusShadowInset,
      width: cardW,
      child: Transform.scale(
        scale: scale,
        alignment: Alignment.center,
        child: Opacity(opacity: opacity, child: body),
      ),
    );
  }

  /// 固定的日期标题单元：与下方卡片同一横向轨迹（dx、模糊、透明度），
  /// 但高度固定、不做纵向缩放；它位于纵向滚动之外，上下滑动时不动，
  /// 只随横向翻页左右移动。
  Widget _buildFocusHeaderCell(
    int w,
    double d,
    double t,
    double vw,
    double cardW,
    ThemeData theme,
    int headerWeek,
  ) {
    final dx = d * _cardSpacing;
    final blur = 1.8 * t;
    final opacity = 1 - 0.3 * t;
    Widget header = _buildFocusDayHeader(
      w,
      headerWeek,
      theme,
      _isToday(w, headerWeek),
    );
    if (blur > 0) {
      header = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: header,
      );
    }
    // 非当天（虚化的邻天）标题：点击直接翻到那一天，与卡片点击一致；
    // 居中的当天标题：点击打开日期选择窗口，选中后跳到对应日期。
    if (d.abs() > 0.001) {
      header = _TapSurface(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(16 * _scale),
        ),
        semanticLabel:
            '切换到${ScheduleMath.weekdayName(w)} ${ScheduleMath.formatMd(ScheduleMath.dateOf(headerWeek, w, widget.schedule))}',
        onTap: () => _animatePageTo((w - 1).toDouble()),
        child: IgnorePointer(child: header),
      );
    } else {
      header = _TapSurface(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(16 * _scale),
        ),
        semanticLabel:
            '选择日期，当前${ScheduleMath.weekdayName(w)} ${ScheduleMath.formatMd(ScheduleMath.dateOf(headerWeek, w, widget.schedule))}',
        onTap: _pickDate,
        child: header,
      );
    }
    header = Padding(
      padding: EdgeInsets.symmetric(horizontal: 5 * _scale),
      child: header,
    );
    return Positioned(
      left: vw / 2 + dx - cardW / 2,
      top: 0,
      width: cardW,
      height: _focusHeaderH,
      child: Opacity(opacity: opacity, child: header),
    );
  }

  /// 周一左侧 / 周日右侧的「上一周 / 下一周」占位卡：与普通卡片同尺寸、
  /// 同运动轨迹，内容只显示箭头与文字提示。
  Widget _buildWeekEdgeCard(
    String label,
    double d,
    double t,
    double vw,
    double cardW,
    double viewportH,
    ThemeData theme,
  ) {
    final dx = d * _cardSpacing;
    final scale = 1 - 0.1 * t;
    final opacity = 1 - 0.3 * t;
    return Positioned(
      left: vw / 2 + dx - cardW / 2,
      top: 0,
      bottom: _focusShadowInset,
      width: cardW,
      child: Transform.scale(
        scale: scale,
        alignment: Alignment.center,
        child: Opacity(
          opacity: opacity,
          // 点击占位卡直接切换周次，无需去点模式栏里的周次选择按钮。
          child: _TapSurface(
            borderRadius: BorderRadius.circular(16 * _scale),
            semanticLabel: label == '上一周' ? '切换到上一周' : '切换到下一周',
            onTap: () => _onEdgeCardTap(label),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 5 * _scale),
              child: Stack(
              children: [
                // 半透明底
                Positioned.fill(
                  child: Container(
                    decoration: ShapeDecoration(
                      color: theme.colorScheme.surfaceContainerLowest
                          .withValues(alpha: 0.7),
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(16 * _scale),
                        side: BorderSide(
                          color: theme.colorScheme.outlineVariant,
                          width: 1,
                        ),
                      ),
                    ),
                  ),
                ),
                // 提示文字放在「屏幕纵向中间」：卡片高度覆盖整周内容
                // （可能远超屏幕），卡片正中间通常在视野外。监听纵向滚动，
                // 让文字始终停留在屏幕可见区域的正中间。
                // 滚动视口已不含固定标题行（视口在标题之下），
                // 减掉 _focusHeaderH / 2 才是真正的屏幕中心。
                ListenableBuilder(
                  listenable: _dayVScroll,
                  builder: (_, __) {
                    final scroll = _dayVScroll.hasClients
                        ? _dayVScroll.offset
                        : 0.0;
                    final centerY = scroll + viewportH / 2 - _focusHeaderH / 2;
                    return Positioned(
                      top: centerY - 26 * _scale,
                      left: 0,
                      right: 0,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            label == '上一周'
                                ? Icons.chevron_left
                                : Icons.chevron_right,
                            size: 28,
                            color: theme.colorScheme.outline,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            label,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: AppTypography.caption,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
              ),
            ),
          ),
        ),
    );
  }

  /// 卡片主体：单日课程列。
  /// 日期标题已抽到固定标题行（[_buildFocusHeaderCell]），卡片本身不独立
  /// 滚动——整个聚焦视图共用一个外层纵向滚动（[_buildFocusView] 里的
  /// `_dayVScroll`），上下滑动时 7 张卡片一起动。
  Widget _buildDayCardBody(
    int w,
    double cardW,
    ThemeData theme,
    int headerWeek,
    Map<String, List<_CellEntry>> cellMap,
  ) {
    final isToday = _isToday(w, headerWeek);
    final radius = BorderRadius.vertical(
      bottom: Radius.circular(16 * _scale),
    );
    return Container(
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerLowest,
        // 顶部与固定标题行衔接，只保留下方圆角。
        shape: RoundedSuperellipseBorder(borderRadius: radius),
        shadows: _dayCardShadows(theme, isToday),
      ),
      // 暗色主题里深色阴影在近黑背景上几乎看不见，改为叠加细描边区分卡片。
      foregroundDecoration: theme.brightness == Brightness.dark
          ? ShapeDecoration(
              shape: RoundedSuperellipseBorder(
                borderRadius: radius,
                side: BorderSide(
                  color:
                      theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
                  width: 1,
                ),
              ),
            )
          : null,
      clipBehavior: Clip.antiAlias,
      child: _buildDayColumn(
        w,
        cellMap,
        theme,
        overriddenWidth: cardW - 10 * _scale,
        showMealText: true,
      ),
    );
  }

  /// 单日卡片的两层投影：远层柔和、近层清楚；两层都只向下投，
  /// 扩散收窄不往外撑，单层不透明度不超过 20%。浅色主题用页面背景色
  /// 调深得到带同色相的阴影色，而不是写死纯黑；暗色主题同样从背景派生，
  /// 并配合 [_buildDayCardBody] 的细描边保证边缘可辨。
  List<BoxShadow> _dayCardShadows(ThemeData theme, bool isToday) {
    final isDark = theme.brightness == Brightness.dark;
    final surfaceHsl = HSLColor.fromColor(theme.colorScheme.surface);
    final shadowColor = surfaceHsl
        .withLightness(
          (surfaceHsl.lightness * (isDark ? 0.4 : 0.22)).clamp(0.0, 1.0),
        )
        .toColor();
    return [
      BoxShadow(
        color: shadowColor.withValues(alpha: isToday ? 0.12 : 0.08),
        offset: Offset(0, 8 * _scale),
        blurRadius: 18 * _scale,
        spreadRadius: -2 * _scale,
      ),
      BoxShadow(
        color: shadowColor.withValues(alpha: isToday ? 0.16 : 0.11),
        offset: Offset(0, 2 * _scale),
        blurRadius: 6 * _scale,
        spreadRadius: -1 * _scale,
      ),
    ];
  }

  /// 第 [week] 周、星期 [w] 那天是否就是今天（按实际日期比较，
  /// 而不是只看周几——否则切到其它周后同周几会被误标为「今天」）。
  bool _isToday(int w, int week) {
    final now = DateTime.now();
    final day = ScheduleMath.dateOf(week, w, widget.schedule);
    return day.year == now.year && day.month == now.month && day.day == now.day;
  }

  /// 固定标题行上的日期标题单元：星期 + 日期 + 调休徽标；今天高亮。
  /// 高度与卡片同宽（含两侧 5px 边距），上圆角与下方卡片衔接。
  Widget _buildFocusDayHeader(
    int w,
    int headerWeek,
    ThemeData theme,
    bool isToday,
  ) {
    final primary = theme.colorScheme.primary;
    return Container(
      decoration: ShapeDecoration(
        // 脱离卡片后需要自带上背景；今天用主色浅底突出。
        color: isToday
            ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
            : theme.colorScheme.surfaceContainerLowest,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(16 * _scale),
          ),
        ),
      ),
      foregroundDecoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (isToday) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: ShapeDecoration(
                color: primary,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: Text(
                '今天',
                style: TextStyle(
                  fontSize: AppTypography.caption,
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onPrimary,
                ),
              ),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            ScheduleMath.weekdayName(w),
            style: TextStyle(
              fontSize: AppTypography.title * _scale,
              color: isToday ? primary : theme.colorScheme.onSurface,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            ScheduleMath.formatMd(
              ScheduleMath.dateOf(headerWeek, w, widget.schedule),
            ),
            style: TextStyle(
              fontSize: AppTypography.caption * _scale,
              color: theme.colorScheme.outline,
            ),
          ),
          _holidayBadge(theme, headerWeek, w),
        ],
      ),
    );
  }

  // ---- 聚焦视图：横向翻页（拖动 + 动画） ----

  /// 打开日期选择窗口：限定在当前课程表的日期范围内，选中后跳到对应周和星期。
  Future<void> _pickDate() async {
    if (_weekSwitching) return;
    final currentPage = _pageValue.round().clamp(0, 6);
    final initialDate = ScheduleMath.dateOf(
      widget.week,
      currentPage + 1,
      widget.schedule,
    );
    final firstDate = ScheduleMath.dateOf(1, 1, widget.schedule);
    final lastDate = ScheduleMath.dateOf(
      widget.schedule.totalWeeks,
      7,
      widget.schedule,
    );
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('选择日期'),
        content: SizedBox(
          width: 320,
          child: CalendarDatePicker(
            initialDate: initialDate,
            firstDate: firstDate,
            lastDate: lastDate,
            onDateChanged: (date) => Navigator.pop(dialogContext, date),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (!mounted || picked == null || _weekSwitching) return;
    final targetWeek = ScheduleMath.weekNumberOf(widget.schedule, picked);
    final targetPage = (picked.weekday - 1).toDouble();
    if (targetWeek == widget.week) {
      _animatePageTo(targetPage);
      return;
    }
    if (widget.onWeekChange == null) return;
    _startWeekSwitch(
      newWeek: targetWeek,
      dir: targetWeek < widget.week ? 1 : -1,
      velocityX: 0,
      landPage: targetPage,
    );
  }

  void _onPageDragStart(DragStartDetails d) {
    // 按住时立刻停掉上一段吸附动画，避免动画与拖拽互相拉扯。
    _pageAnim.stop();
    _pageAnimToken++;
  }

  void _onPageDragUpdate(DragUpdateDetails d) {
    // 累计每次移动增量：卡片严格跟随手指滑动距离（1:1 跟手）；
    // 允许越界到 [-1, 7]，把「上一周 / 下一周」占位卡拉出来。
    setState(() {
      _pageValue = (_pageValue - d.delta.dx / _cardSpacing).clamp(-1.0, 7.0);
    });
  }

  void _onPageDragEnd(DragEndDetails d) {
    final v = d.velocity.pixelsPerSecond.dx;
    // 手指速度换算成「页/秒」：向左甩（v < 0）时页值增大。
    final pageVelocity = -v / _cardSpacing;
    // 越过周一左侧：切上一周，落到上周的周日（page 6）。
    if (_pageValue < 0) {
      if (widget.onWeekChange != null &&
          widget.week > 1 &&
          (_pageValue <= -0.35 || v > 700)) {
        _switchWeek(widget.week - 1, 6, velocityX: v);
      } else {
        _animatePageTo(0, velocity: pageVelocity);
      }
      return;
    }
    // 越过周日右侧：切下一周，落到下周的周一（page 0）。
    if (_pageValue > 6) {
      if (widget.onWeekChange != null &&
          widget.week < widget.schedule.totalWeeks &&
          (_pageValue >= 6.35 || v < -700)) {
        _switchWeek(widget.week + 1, 0, velocityX: v);
      } else {
        _animatePageTo(6, velocity: pageVelocity);
      }
      return;
    }
    // 正常范围：按「拖动距离」吸附到最近一页，拖多远停多远；
    // 松手带明显速度时向滑动方向让半页再取整（轻甩即可翻一页）。
    var target = _pageValue.round();
    if (v.abs() > 250) {
      target = (v < 0 ? _pageValue + 0.5 : _pageValue - 0.5).round();
    }
    _animatePageTo(target.clamp(0, 6).toDouble(), velocity: pageVelocity);
  }

  /// 边界滑动/点击占位卡切换周次：切到 [newWeek]，并落到 [landPage] 页
  /// （上一周落在周日、下一周落在周一）。
  ///
  /// 不通过 `_animatePageTo` 从边界跨页滑过去——那会在周一/周日两端之间
  /// 快速掠过整周卡片；改为旧周沿松手方向弹簧滑出、新周从反方向弹簧
  /// 滑入，并继承松手速度。
  void _switchWeek(int newWeek, double landPage, {double velocityX = 0}) {
    if (widget.onWeekChange == null) {
      _animatePageTo(
        landPage > 3 ? 0 : 6,
        velocity: -velocityX / _cardSpacing,
      );
      return;
    }
    _startWeekSwitch(
      newWeek: newWeek,
      dir: newWeek < widget.week ? 1 : -1,
      velocityX: velocityX,
      landPage: landPage,
    );
  }

  void _onPageDragCancel() {
    _animatePageTo(_pageValue.round().clamp(0, 6).toDouble());
  }

  /// 点击「上一周 / 下一周」占位卡直接切换周次（带边界校验）。
  void _onEdgeCardTap(String label) {
    if (label == '上一周') {
      if (widget.week > 1) {
        _switchWeek(widget.week - 1, 6, velocityX: 0);
      }
    } else {
      if (widget.week < widget.schedule.totalWeeks) {
        _switchWeek(widget.week + 1, 0, velocityX: 0);
      }
    }
  }

  /// 弹簧翻页：按松手速度把 [_pageValue] 从当前位置吸附到 [target]。
  /// [velocity] 单位是页/秒（页面坐标变化速度）。
  void _animatePageTo(double target, {double velocity = 0}) {
    if (_weekSwitching) return;
    if (target == _pageValue && velocity.abs() < 0.001) {
      _pageAnim.stop();
      _pageAnimToken++;
      setState(() => _pageValue = target);
      return;
    }
    _pageFrom = _pageValue;
    _pageAnimTarget = target;
    _pageAnim.stop();
    final token = ++_pageAnimToken;
    final simulation = SpringSimulation(
      _pageSnapSpring,
      _pageFrom,
      _pageAnimTarget,
      velocity,
      tolerance: _pageSnapTolerance,
    );
    _pageAnim.animateWith(simulation).then((_) {
      if (!mounted || token != _pageAnimToken) return;
      if (_pageValue == _pageAnimTarget) return;
      setState(() => _pageValue = _pageAnimTarget);
    });
  }

  void _onPageAnimTick() {
    if (!mounted) return;
    final raw = _pageAnim.value;
    final lo = math.min(_pageFrom, _pageAnimTarget);
    final hi = math.max(_pageFrom, _pageAnimTarget);
    setState(() {
      _pageValue = raw.clamp(lo, hi);
    });
  }

  /// 启动换周过渡：旧周沿 [dir] 方向以弹簧滑出，随后新周从反方向滑入。
  /// [velocityX] 是松手时的水平速度（像素/秒），[landPage] 非空时在舞台 2
  /// 瞬间把单日页落到该页（单日边界切周）。
  void _startWeekSwitch({
    required int newWeek,
    required int dir,
    required double velocityX,
    double? landPage,
  }) {
    if (widget.onWeekChange == null || _weekSwitching) return;
    _pageAnim.stop();
    _pageAnimToken++;
    final speed = math.max(0.0, velocityX * dir);
    _weekSwitching = true;
    _pendingWeek = newWeek;
    _pendingLandPage = landPage;
    _weekTransitionDir = dir.toDouble();
    _weekTransitionDistance = math.max(_weekSlideDistance, 1.0);
    _weekTransitionVelocity = speed;
    _weekTransitionStage = 1;
    setState(() {});
    _runWeekTransitionStage(
      from: 0,
      to: dir * _weekTransitionDistance,
      velocity: dir * speed,
      onDone: _beginWeekStage2,
    );
  }

  void _runWeekTransitionStage({
    required double from,
    required double to,
    required double velocity,
    required VoidCallback onDone,
  }) {
    final token = ++_weekTransitionToken;
    _weekTransitionAnim.stop();
    _weekTransitionAnim.value = from;
    final simulation = SpringSimulation(
      _weekTransitionSpring,
      from,
      to,
      velocity,
      tolerance: _weekTransitionTolerance,
    );
    _weekTransitionAnim.animateWith(simulation).then((_) {
      if (!mounted || token != _weekTransitionToken || !_weekSwitching) return;
      if (_weekTransitionAnim.value != to) {
        _weekTransitionAnim.value = to;
      }
      onDone();
    });
  }

  void _beginWeekStage2() {
    if (!mounted || !_weekSwitching) return;
    final target = _pendingWeek;
    final landPage = _pendingLandPage;
    _pendingWeek = null;
    _pendingLandPage = null;
    if (target == null) {
      _finishWeekSwitch();
      return;
    }
    _suppressAutoCenterOnce = true;
    final dir = _weekTransitionDir;
    final dist = _weekTransitionDistance;
    final speed = _weekTransitionVelocity;
    setState(() {
      _weekTransitionStage = 2;
      if (landPage != null) _pageValue = landPage;
    });
    widget.onWeekChange?.call(target);
    _runWeekTransitionStage(
      from: -dir * dist,
      to: 0,
      velocity: dir * speed,
      onDone: _finishWeekSwitch,
    );
  }

  void _finishWeekSwitch() {
    if (!mounted) return;
    _weekTransitionAnim.value = 0;
    setState(() {
      _weekTransitionStage = 0;
      _weekTransitionDir = 0;
      _weekTransitionVelocity = 0;
      _weekSwitching = false;
    });
  }

  // ---- 聚焦视图：按时间的纵向定位 ----

  /// 首帧后把所有卡片共用的纵向滚动定位好：按当前时间定位到当天
  /// 「正在上的课 / 下一节 / 当天最后一节」。7 张卡片同用一个滚动，
  /// 翻页时纵向位置保持一致、不会突然跳变。
  void _applyFocusPositions(Map<String, List<_CellEntry>> cellMap) {
    if (!mounted || !_dayVScroll.hasClients) return;
    final now = DateTime.now();
    final nowMin = now.hour * 60 + now.minute;
    final target = _targetPeriodForNow(now.weekday, nowMin, cellMap);
    if (target == null) return;
    // 目标节次顶部的纵向偏移 = 之前各节的行高 + 期间餐条高度之和。
    var offset = 0.0;
    for (var p = 1; p < target; p++) {
      offset += _rowH + _mealHeight(p);
    }
    _dayVScroll.jumpTo(offset.clamp(0.0, _dayVScroll.position.maxScrollExtent));
  }

  /// 按当前时间选择定位目标节次：正在上的课 > 下一节 > 当天最后一节。
  int? _targetPeriodForNow(
    int w,
    int nowMin,
    Map<String, List<_CellEntry>> cellMap,
  ) {
    final periods = <int>[];
    for (var p = 1; p <= widget.schedule.periodsPerDay; p++) {
      final entries = cellMap['${w}_$p'];
      if (entries != null && entries.isNotEmpty) periods.add(p);
    }
    if (periods.isEmpty) return null;
    final building = widget.schedule.firstBuilding;
    if (building != null) {
      // 正在上：当前时间落在某节课的 [开始, 结束) 内。
      for (final p in periods) {
        final pt = building.timeOf(p);
        if (pt == null) continue;
        final s = ScheduleMath.timeToMinutes(pt.start);
        final e = ScheduleMath.timeToMinutes(pt.end);
        if (nowMin >= s && nowMin < e) return p;
      }
      // 下一节：开始时间晚于当前的最早一节。
      for (final p in periods) {
        final pt = building.timeOf(p);
        if (pt == null) continue;
        if (ScheduleMath.timeToMinutes(pt.start) > nowMin) return p;
      }
    }
    // 都已下课（或没有楼宇时间）：定位到当天最后一节。
    return periods.last;
  }

  /// 固定表头行里的单个日期标题格：星期 + 日期（单周模式附调休徽标）。
  Widget _buildHeaderCell(int w, int headerWeek, ThemeData theme) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              ScheduleMath.weekdayName(w),
              style: TextStyle(
                fontSize: AppTypography.body * _scale,
              ),
            ),
            if (widget.mode != TimetableMode.semester)
              _holidayBadge(theme, headerWeek, w),
          ],
        ),
        Text(
          ScheduleMath.formatMd(
            ScheduleMath.dateOf(headerWeek, w, widget.schedule),
          ),
          style: TextStyle(
            fontSize: AppTypography.caption,
            color: theme.colorScheme.outline,
          ),
        ),
      ],
    );
  }

  // 单日 / 单周模式下表头的调休徽标：放假日标「休」，调休补班日标「班」。
  Widget _holidayBadge(ThemeData theme, int week, int weekday) {
    final date = ScheduleMath.dateOf(week, weekday, widget.schedule);
    final v = widget.holidays[ScheduleMath.dateStr(date)];
    if (v == null) return const SizedBox.shrink();
    final isRest = v;
    return Container(
      margin: const EdgeInsets.only(left: 3),
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 0.5),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(4),
        ),
      ),
      child: Text(
        isRest ? '休' : '班',
        style: TextStyle(
          fontSize: AppTypography.caption,
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  // 左侧节次标签列：每节一行 + 对应餐条占位，与右侧各列保持垂直对齐。
  // [width] 非空时使用该宽度（聚焦视图的窄标签列）；
  // [showMealText] 为 false 时餐条位置只留空（不写字、不上背景色）。
  Widget _buildLabelColumn(
    ThemeData theme, {
    double? width,
    bool showMealText = true,
  }) {
    final w = width ?? _labelW;
    final children = <Widget>[];
    for (var p = 1; p <= widget.schedule.periodsPerDay; p++) {
      children.add(
        SizedBox(
          width: w,
          height: _rowH,
          child: Center(
            child: Text(
              '$p',
              style: const TextStyle(fontSize: AppTypography.body),
            ),
          ),
        ),
      );
      if (showMealText) {
        children.addAll(_mealCells(p, w, theme, showText: true));
      } else {
        children.add(SizedBox(width: w, height: _mealHeight(p)));
      }
    }
    return SizedBox(
      width: w,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }

  // 单列（某星期）内容：空节占位 + 课程跨行块 + 餐条占位。
  // [overriddenWidth] 非空时用该宽度（单日模式聚焦视图的宽卡片）；
  // [showMealText] 为真时餐条上写「午餐/晚餐」文字（单日模式聚焦卡片）。
  Widget _buildDayColumn(
    int w,
    Map<String, List<_CellEntry>> cellMap,
    ThemeData theme, {
    double? overriddenWidth,
    bool showMealText = false,
  }) {
    final children = <Widget>[];
    final width = overriddenWidth ?? _dayWidths[w - 1];
    var p = 1;
    while (p <= widget.schedule.periodsPerDay) {
      final entries = cellMap['${w}_$p'];
      if (entries != null && entries.isNotEmpty) {
        var maxEnd = p;
        for (final e in entries) {
          if (e.time.endPeriod > maxEnd) maxEnd = e.time.endPeriod;
        }
        // 跨行块高度：覆盖的节次行高 + 期间各餐条高度。
        var h = (maxEnd - p + 1) * _rowH;
        for (var x = p; x < maxEnd; x++) {
          h += _mealHeight(x);
        }
        children.add(_spanBlock(entries, h, width, theme));
        // 块覆盖第 p..maxEnd 节；第 maxEnd 节之后的餐条补在块下方，
        // 否则该列少一段高度、与其它列错位（如课在饭前格子时餐条消失）。
        children.addAll(
          _mealCells(maxEnd, width, theme, showText: showMealText),
        );
        p = maxEnd + 1;
      } else {
        children.add(
          SizedBox(
            width: width,
            height: _rowH,
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(
                  color: theme.dividerColor.withValues(alpha: 0.45),
                  width: 0.6,
                ),
              ),
            ),
          ),
        );
        children.addAll(_mealCells(p, width, theme, showText: showMealText));
        p++;
      }
    }
    return SizedBox(
      width: width,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }

  // 课程跨行块：一节或多节课并排，整体高度跨多个节次。
  Widget _spanBlock(
    List<_CellEntry> entries,
    double height,
    double width,
    ThemeData theme,
  ) {
    // 网格模式（单周 / 本学期）：同一门课在同格内的多条上课时间合并为一个
    // 方块（如不同上课周/地点，块内每时段一行）；不同课程仍并排。
    // 单日模式：每条上课时间独立方块并排。
    final groups = <List<_CellEntry>>[];
    if (widget.mode != TimetableMode.day) {
      final byCourse = <String, List<_CellEntry>>{};
      for (final e in entries) {
        byCourse.putIfAbsent(e.course.uid, () => []).add(e);
      }
      groups.addAll(byCourse.values);
    } else {
      for (final e in entries) {
        groups.add([e]);
      }
    }
    return SizedBox(
      width: width,
      height: height,
      child: Container(
        padding: EdgeInsets.all(2 * _scale),
        decoration: BoxDecoration(
          border: Border.all(
            color: theme.dividerColor.withValues(alpha: 0.45),
            width: 0.6,
          ),
        ),
        child: Row(
          // 撑满整格高度：否则课程块会缩到内容高度，格子下半截空着。
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final group in groups)
              Expanded(
                child: CourseBlock(
                  course: group.first.course,
                  times: [for (final e in group) e.time],
                  showWeeks: widget.mode != TimetableMode.day,
                  // 单日模式显示课程编号；卡片更宽，字号略放大提升可读性。
                  showId: widget.mode == TimetableMode.day,
                  scale: widget.mode == TimetableMode.day ? _scale * 1.2 : _scale,
                  onTap: () =>
                      widget.onCourseTap(group.first.course, group.first.time),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // 第 [period] 节后的餐条总高度。
  double _mealHeight(int period) {
    var h = 0.0;
    if (widget.schedule.lunch.enabled &&
        widget.schedule.lunch.afterPeriod == period) {
      h += 24;
    }
    if (widget.schedule.dinner.enabled &&
        widget.schedule.dinner.afterPeriod == period) {
      h += 24;
    }
    return h;
  }

  // 第 [period] 节后的餐条条（一条午餐/一条晚餐，高度各 24）。
  List<Widget> _mealCells(
    int period,
    double width,
    ThemeData theme, {
    required bool showText,
  }) {
    final cells = <Widget>[];
    if (widget.schedule.lunch.enabled &&
        widget.schedule.lunch.afterPeriod == period) {
      cells.add(
        _mealBar(theme, width, showText ? widget.schedule.lunch.label : null),
      );
    }
    if (widget.schedule.dinner.enabled &&
        widget.schedule.dinner.afterPeriod == period) {
      cells.add(
        _mealBar(theme, width, showText ? widget.schedule.dinner.label : null),
      );
    }
    return cells;
  }

  Widget _mealBar(ThemeData theme, double width, String? text) {
    return Container(
      width: width,
      height: 24,
      color: theme.colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: text == null
          ? null
          : Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTypography.caption,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
    );
  }
}

/// 网格缩放 + 越界回弹用的滚动物理：
/// - 按住 Ctrl/Cmd 时拒绝消费指针滚轮事件，让事件冒泡到外层 Listener
///   的 [_onPointerSignal] 做缩放；
/// - 普通滚轮与拖动在边缘使用 [BouncingScrollPhysics] 的橡皮筋回弹，
///   松手后带速度地弹回边界（Windows/Android 默认是 Clamping，没有回弹）。
class _ZoomWheelPhysics extends ScrollPhysics {
  const _ZoomWheelPhysics({super.parent});

  @override
  _ZoomWheelPhysics applyTo(ScrollPhysics? ancestor) {
    return _ZoomWheelPhysics(
      parent: BouncingScrollPhysics(parent: buildParent(ancestor)),
    );
  }

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return false;
    }
    return super.shouldAcceptUserOffset(position);
  }
}

/// 让固定的表头行 / 节次列继续响应拖动：把拖动和松手速度转发给主滚动区，
/// 自身只被动显示主滚动区的偏移（含越界回弹），不另起滚动位置。
class _ScrollForwarder extends StatefulWidget {
  const _ScrollForwarder({
    required this.controller,
    required this.axis,
    required this.child,
  });

  final ScrollController controller;
  final Axis axis;
  final Widget child;

  @override
  State<_ScrollForwarder> createState() => _ScrollForwarderState();
}

class _ScrollForwarderState extends State<_ScrollForwarder> {
  Drag? _drag;

  void _handleStart(DragStartDetails details) {
    final controller = widget.controller;
    if (!controller.hasClients) return;
    final position = controller.position;
    if (position is! ScrollPositionWithSingleContext) return;
    _drag?.cancel();
    _drag = position.drag(details, _handleDragEnded);
  }

  void _handleUpdate(DragUpdateDetails details) => _drag?.update(details);

  void _handleEnd(DragEndDetails details) {
    final drag = _drag;
    _drag = null;
    drag?.end(details);
  }

  void _handleCancel() {
    final drag = _drag;
    _drag = null;
    drag?.cancel();
  }

  void _handleDragEnded() {
    _drag = null;
  }

  @override
  void dispose() {
    _handleCancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final horizontal = widget.axis == Axis.horizontal;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: horizontal ? _handleStart : null,
      onHorizontalDragUpdate: horizontal ? _handleUpdate : null,
      onHorizontalDragEnd: horizontal ? _handleEnd : null,
      onHorizontalDragCancel: horizontal ? _handleCancel : null,
      onVerticalDragStart: horizontal ? null : _handleStart,
      onVerticalDragUpdate: horizontal ? null : _handleUpdate,
      onVerticalDragEnd: horizontal ? null : _handleEnd,
      onVerticalDragCancel: horizontal ? null : _handleCancel,
      child: widget.child,
    );
  }
}

/// 带悬停 / 按下 / 聚焦 / 键盘反馈的点击表面。
/// 交互层叠在 [child] 上方，保证不透明内容不会遮住反馈效果。
class _TapSurface extends StatelessWidget {
  const _TapSurface({
    required this.child,
    required this.onTap,
    required this.borderRadius,
    this.semanticLabel,
  });

  final Widget child;
  final VoidCallback onTap;
  final BorderRadius borderRadius;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final overlay = Theme.of(context).colorScheme.primary;
    final shape = RoundedSuperellipseBorder(borderRadius: borderRadius);
    final surface = Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        Positioned.fill(
          child: Material(
            type: MaterialType.transparency,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              customBorder: shape,
              onTap: onTap,
              hoverColor: overlay.withValues(alpha: 0.06),
              focusColor: overlay.withValues(alpha: 0.16),
              highlightColor: overlay.withValues(alpha: 0.10),
              splashColor: overlay.withValues(alpha: 0.18),
            ),
          ),
        ),
      ],
    );
    final label = semanticLabel;
    if (label == null) return surface;
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: surface,
    );
  }
}
