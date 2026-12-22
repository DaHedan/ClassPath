import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:qr/qr.dart' show QrCode, QrErrorCorrectLevel, QrImage;
import 'package:zxing2/qrcode.dart' as zxing;

import '../models/course.dart';
import '../models/schedule.dart';
import '../theme/app_typography.dart';

/// 分享包：一张课程表 + 其全部课程。
///
/// 多端数据结构一致（均为本地 JSON 模型），因此导出文件 / 二维码
/// 可以在 Windows / Android / iOS / Web 之间互相导入。
class ScheduleSharePackage {
  final Schedule schedule;
  final List<Course> courses;

  ScheduleSharePackage({required this.schedule, required this.courses});

  Map<String, dynamic> toJson() => {
    'type': 'classpath_schedule',
    'version': 1,
    'schedule': schedule.toJson(),
    'courses': courses.map((c) => c.toJson()).toList(),
  };

  factory ScheduleSharePackage.fromJson(Map<String, dynamic> json) {
    final s = Schedule.fromJson(
      (json['schedule'] as Map).cast<String, dynamic>(),
    );
    final cs = (json['courses'] as List? ?? [])
        .map((e) => Course.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
    return ScheduleSharePackage(schedule: s, courses: cs);
  }
}

/// 压缩载荷的前缀，用于解码时区分「原始 JSON」与「gzip 压缩的数据」。
const String compressedMagic = 'classpath:gz:';

/// 二维码分享内容：单帧为静态二维码，多帧为需要循环播放的动态二维码。
class QrShareCode {
  /// 完整的二维码载荷（gzip + base64）。
  final String payload;

  /// 逐帧扫描内容；静态时只有 [payload] 一帧。
  final List<String> frames;

  const QrShareCode({required this.payload, required this.frames});

  bool get isDynamic => frames.length > 1;
  int get frameCount => frames.length;
}

/// 动态二维码收集器：连续扫到同一批次的全部帧后拼回完整载荷。
///
/// 重复帧会被忽略；切换到另一张动态二维码（批次或总帧数变化）时自动重来。
class DynamicQrCollector {
  String? _batchId;
  int _total = 0;
  final Map<int, String> _chunks = {};
  bool _complete = false;
  String? _assembled;

  String? get batchId => _batchId;
  int get total => _total;
  int get received => _chunks.length;
  bool get isComplete => _complete;
  String? get assembled => _assembled;

  /// 加入一帧动态二维码，返回已集齐并拼好的完整载荷；未集齐返回 null。
  String? add(String raw) {
    final f = ScheduleShareService.parseDynamicFrame(raw);
    if (f == null) return null;
    if (_batchId != f.batchId || _total != f.total) {
      _batchId = f.batchId;
      _total = f.total;
      _chunks.clear();
      _complete = false;
      _assembled = null;
    }
    _chunks.putIfAbsent(f.index, () => f.chunk);
    if (!_complete && _chunks.length == _total) {
      final sb = StringBuffer();
      for (var i = 0; i < _total; i++) {
        final chunk = _chunks[i];
        if (chunk == null) return null;
        sb.write(chunk);
      }
      _assembled = sb.toString();
      _complete = true;
    }
    return _assembled;
  }

  void reset() {
    _batchId = null;
    _total = 0;
    _chunks.clear();
    _complete = false;
    _assembled = null;
  }
}

/// 楼宇配置分享包：把「学校楼宇」（名称 + 各楼节次时间段）单独导出/导入，
/// 便于同一学校的不同课程表之间复用，或分享给同学。
class BuildingsSharePackage {
  /// 文件类型标识（与课程表分享包区分）。
  static const String typeName = 'classpath_buildings';

  final List<Building> buildings;

  BuildingsSharePackage(this.buildings);

  Map<String, dynamic> toJson() => {
    'type': typeName,
    'version': 1,
    'buildings': buildings.map((b) => b.toJson()).toList(),
  };

  factory BuildingsSharePackage.fromJson(Map<String, dynamic> json) =>
      BuildingsSharePackage(
        (json['buildings'] as List? ?? [])
            .map((e) => Building.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );

  /// 从任意课途文件里取出楼宇：既接受「仅楼宇」文件，也接受完整的
  /// 课程表分享包（取其中的楼宇）。两种都不是则抛 [FormatException]。
  static List<Building> parseBuildings(Map<String, dynamic> json) {
    switch (json['type']) {
      case BuildingsSharePackage.typeName:
        return BuildingsSharePackage.fromJson(json).buildings;
      case 'classpath_schedule':
        return ScheduleSharePackage.fromJson(json).schedule.buildings;
      default:
        throw const FormatException('不是课途的楼宇或课程表文件');
    }
  }
}

/// 分享内容选项：控制哪些可选内容随课程表一起分享。
///
/// 未列出的内容（课程表名称、周数、第一周周一、节次时间、上课时间与地点、
/// 课程编号与颜色等）固定分享。
class ShareOptions {
  /// 用餐时间（午/晚餐）。
  final bool meals;

  /// 调休安排。
  final bool reschedules;

  /// 课程（含上课时间、地点、编号、颜色等）。
  final bool courses;

  /// 教师。
  final bool teacher;

  /// 提前提醒。
  final bool remind;

  /// 考试信息。
  final bool exam;

  /// 备注。
  final bool note;

  /// 不参与分享的课程（按 [Course.uid]）。
  final Set<String> excludedCourses;

  const ShareOptions({
    this.meals = true,
    this.reschedules = true,
    this.courses = true,
    this.teacher = true,
    this.remind = false,
    this.exam = true,
    this.note = false,
    this.excludedCourses = const <String>{},
  });

  ShareOptions copyWith({
    bool? meals,
    bool? reschedules,
    bool? courses,
    bool? teacher,
    bool? remind,
    bool? exam,
    bool? note,
    Set<String>? excludedCourses,
  }) =>
      ShareOptions(
        meals: meals ?? this.meals,
        reschedules: reschedules ?? this.reschedules,
        courses: courses ?? this.courses,
        teacher: teacher ?? this.teacher,
        remind: remind ?? this.remind,
        exam: exam ?? this.exam,
        note: note ?? this.note,
        excludedCourses: excludedCourses ?? this.excludedCourses,
      );
}

/// 课程表分享：编码 / 解码 / 二维码载荷压缩 / 从图片解码二维码。
class ScheduleShareService {
  ScheduleShareService._();

  /// 按 [options] 过滤出实际分享的数据包：
  /// 未勾选的用餐时间 / 调休安排 / 课程会整体置空，
  /// 未勾选的教师 / 提前提醒 / 考试信息 / 备注按课程逐条清空。
  static ScheduleSharePackage filtered(
    Schedule schedule,
    List<Course> courses,
    ShareOptions options,
  ) {
    final s = Schedule(
      id: schedule.id,
      name: schedule.name,
      totalWeeks: schedule.totalWeeks,
      firstMonday: schedule.firstMonday,
      periodsPerDay: schedule.periodsPerDay,
      buildings: schedule.buildings.map((b) => b.copy()).toList(),
      lunch: options.meals
          ? schedule.lunch.copy()
          : MealTime(afterPeriod: 0, label: schedule.lunch.label),
      dinner: options.meals
          ? schedule.dinner.copy()
          : MealTime(afterPeriod: 0, label: schedule.dinner.label),
      reschedules: options.reschedules
          ? schedule.reschedules.map((r) => r.copy()).toList()
          : [],
    );
    final cs = options.courses
        ? [
            for (final c in courses)
              if (!options.excludedCourses.contains(c.uid))
                _filterCourse(c, options),
          ]
        : <Course>[];
    return ScheduleSharePackage(schedule: s, courses: cs);
  }

  static Course _filterCourse(Course c, ShareOptions o) {
    final n = c.copy();
    if (!o.teacher) n.teacher = null;
    if (!o.remind) n.remindMinutes = null;
    if (!o.exam) n.exam = null;
    if (!o.note) n.note = null;
    return n;
  }

  /// 编码为紧凑 JSON 字符串（用于导出文件）。
  static String encode(Schedule schedule, List<Course> courses) =>
      encodeJson(ScheduleSharePackage(schedule: schedule, courses: courses).toJson());

  /// 编码任意课途 JSON（文件导出用）。
  static String encodeJson(Map<String, dynamic> json) => jsonEncode(json);

  /// 解析任意课途 JSON 文本（文件导入用），失败返回 null。
  static Map<String, dynamic>? decodeJson(String text) {
    try {
      final obj = jsonDecode(text);
      return obj is Map ? obj.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  /// 解析分享 JSON（文件导入），失败返回 null。
  static ScheduleSharePackage? decode(String text) {
    final map = decodeJson(text);
    if (map == null) return null;
    if (map['type'] != 'classpath_schedule' || map['schedule'] is! Map) {
      return null;
    }
    try {
      return ScheduleSharePackage.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  /// QR 可承载的最大字节数：version 40 + errorCorrectionLevel L（byte 模式
  /// 数据位约 2956 字节），再预留模式/长度等头部开销，取 2950。
  static const int _qrMaxBytes = 2950;

  /// 静态二维码允许的最大载荷长度；超过后拆成多帧动态二维码。
  /// 控制在约 101 个模块以内，避免二维码过密导致摄像头识别变慢。
  static const int qrStaticMaxLength = 900;

  /// 动态二维码每一帧携带的载荷字符数（加上帧头后仍可轻松编码）。
  /// 单帧约 93 个模块，比更大的分块更容易被摄像头快速识别。
  static const int qrFrameChunkSize = 700;

  /// 动态二维码每帧停留时长（毫秒）。
  static const int qrFrameDurationMs = 450;

  static const String _dynamicPrefix = 'classpath:dy1:';

  /// 生成二维码内容（旧接口）：仅返回不超过单张二维码容量的载荷。
  static String? qrPayload(Schedule schedule, List<Course> courses) =>
      qrPayloadOf(_compact(schedule, courses));

  /// 生成任意课途 JSON 的二维码载荷：一律 gzip + base64（纯 ASCII），
  /// 避免扫码端在没有 ECI 时把中文猜成乱码；超出静态二维码容量返回 null。
  static String? qrPayloadOf(Map<String, dynamic> json) {
    final compressed = compressedPayloadOf(json);
    return compressed.length <= _qrMaxBytes ? compressed : null;
  }

  /// 把任意课途 JSON 压缩编码为二维码载荷（gzip + base64，纯 ASCII）。
  static String compressedPayloadOf(Map<String, dynamic> json) {
    final rawBytes = utf8.encode(jsonEncode(json));
    return '$compressedMagic${base64Encode(GZipEncoder().encodeBytes(Uint8List.fromList(rawBytes), level: 9))}';
  }

  /// 课程表的二维码分享内容：小数据为单张静态二维码，
  /// 超过 [qrStaticMaxLength] 时拆成可循环播放的动态二维码帧。
  static QrShareCode qrShareCode(Schedule schedule, List<Course> courses) =>
      qrShareCodeOf(_compact(schedule, courses));

  /// 任意课途 JSON 的二维码分享内容。
  static QrShareCode qrShareCodeOf(Map<String, dynamic> json) {
    final payload = compressedPayloadOf(json);
    if (payload.length <= qrStaticMaxLength) {
      return QrShareCode(payload: payload, frames: [payload]);
    }
    final batchId = _batchIdOf(payload);
    final total = (payload.length / qrFrameChunkSize).ceil();
    final frames = <String>[
      for (var i = 0; i < total; i++)
        '$_dynamicPrefix$batchId:$i:$total:'
            '${payload.substring(
              i * qrFrameChunkSize,
              i * qrFrameChunkSize + qrFrameChunkSize > payload.length
                  ? payload.length
                  : i * qrFrameChunkSize + qrFrameChunkSize,
            )}',
    ];
    return QrShareCode(payload: payload, frames: frames);
  }

  /// 载荷批次的短标识（FNV-1a 32 位），用于区分不同课程表的动态帧。
  static String _batchIdOf(String payload) {
    var hash = 0x811c9dc5;
    for (final unit in payload.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// 解析一帧动态二维码；不是动态帧时返回 null。
  static ({String batchId, int index, int total, String chunk})?
      parseDynamicFrame(String raw) {
    if (!raw.startsWith(_dynamicPrefix)) return null;
    // 载荷本身含冒号（如 classpath:gz:），只按前 4 个冒号切分字段，
    // 剩余部分整体作为该帧携带的数据块。
    final parts = raw.substring(_dynamicPrefix.length).split(':');
    if (parts.length < 4) return null;
    final batchId = parts[0];
    final index = int.tryParse(parts[1]);
    final total = int.tryParse(parts[2]);
    final chunk = parts.sublist(3).join(':');
    if (batchId.isEmpty ||
        index == null ||
        total == null ||
        total <= 0 ||
        index < 0 ||
        index >= total ||
        chunk.isEmpty) {
      return null;
    }
    return (batchId: batchId, index: index, total: total, chunk: chunk);
  }

  /// 把二维码内容还原为 JSON（自动处理 gzip 压缩），失败返回 null。
  static Map<String, dynamic>? decodePayloadToJson(String payload) {
    String text;
    if (payload.startsWith(compressedMagic)) {
      try {
        final bytes = base64Decode(payload.substring(compressedMagic.length));
        text = utf8.decode(GZipDecoder().decodeBytes(bytes));
      } catch (_) {
        return null;
      }
    } else {
      text = payload;
    }
    return decodeJson(text);
  }

  /// 二维码专用紧凑格式（版本号 2），键名短、结构扁平。
  /// 文件导入仍用完整 [encode]，两者互不影响。
  static Map<String, dynamic> _compact(Schedule s, List<Course> courses) {
    return {
      't': 2,
      's': {
        'n': s.name,
        'tw': s.totalWeeks,
        'fm': s.firstMonday.millisecondsSinceEpoch,
        'pp': s.periodsPerDay,
        'b': [
          for (final b in s.buildings)
            {
              'n': b.name,
              'pt': [
                for (final p in b.periodTimes)
                  [p.startPeriod, p.endPeriod, p.start, p.end],
              ],
            },
        ],
        'l': [s.lunch.afterPeriod, s.lunch.label],
        'd': [s.dinner.afterPeriod, s.dinner.label],
        'r': [
          for (final r in s.reschedules) [r.date, r.source],
        ],
      },
      'c': [
        for (final c in courses)
          {
            'id': c.id,
            'n': c.name,
            't': c.teacher,
            'ct': [
              for (final ct in c.classTimes)
                {
                  'wk': ct.weekday,
                  'sp': ct.startPeriod,
                  'ep': ct.endPeriod,
                  's': ct.start,
                  'e': ct.end,
                  'l': ct.location == null || ct.location!.isEmpty
                      ? null
                      : [ct.location!.building, ct.location!.room],
                  'w': ct.weeks,
                },
            ],
            'l': [c.location.building, c.location.room],
            'c': c.colorValue,
            'r': c.remindMinutes,
            'e': c.exam == null || c.exam!.isEmpty
                ? null
                : [
                    c.exam!.date?.millisecondsSinceEpoch,
                    c.exam!.timeText,
                    c.exam!.location,
                    c.exam!.seat,
                  ],
            'nt': c.note,
          },
      ],
    };
  }

  /// 解析二维码内容：可能是紧凑格式（t:2）、旧版完整 JSON
  /// （type: classpath_schedule）或 gzip 压缩的数据，失败返回 null。
  static ScheduleSharePackage? decodeQrPayload(String payload) {
    final obj = decodePayloadToJson(payload);
    if (obj == null) return null;
    if (obj['type'] == 'classpath_schedule') {
      return decode(jsonEncode(obj)); // 旧版完整 JSON
    }
    if (obj['t'] == 2) {
      try {
        return _decompact(obj);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// 把紧凑格式还原为课程表数据包。
  static ScheduleSharePackage? _decompact(Map<String, dynamic> json) {
    try {
      final s = (json['s'] as Map).cast<String, dynamic>();
      final lunch = (s['l'] as List? ?? []);
      final dinner = (s['d'] as List? ?? []);
      final schedule = Schedule(
        name: s['n'] as String,
        totalWeeks: s['tw'] as int,
        firstMonday: DateTime.fromMillisecondsSinceEpoch(s['fm'] as int),
        periodsPerDay: s['pp'] as int,
        buildings: [
          for (final b in (s['b'] as List? ?? []))
            Building(
              name: (b as Map)['n'] as String,
              periodTimes: [
                for (final p in (b['pt'] as List? ?? []))
                  PeriodTime(
                    startPeriod: (p as List)[0] as int,
                    endPeriod: p[1] as int,
                    start: p[2] as String,
                    end: p[3] as String,
                  ),
              ],
            ),
        ],
        lunch: MealTime(
          afterPeriod: lunch.isEmpty ? 0 : lunch[0] as int,
          label: lunch.length < 2 ? '午餐' : lunch[1] as String,
        ),
        dinner: MealTime(
          afterPeriod: dinner.isEmpty ? 0 : dinner[0] as int,
          label: dinner.length < 2 ? '晚餐' : dinner[1] as String,
        ),
        reschedules: [
          for (final r in (s['r'] as List? ?? []))
            RescheduleDay(
              date: (r as List)[0] as String,
              source: r[1] as String,
            ),
        ],
      );
      final courses = [
        for (final c in (json['c'] as List? ?? []))
          Course(
            scheduleId: schedule.id,
            id: (c as Map)['id'] as String? ?? '',
            name: c['n'] as String,
            teacher: c['t'] as String?,
            classTimes: [
              for (final ct in (c['ct'] as List? ?? []))
                ClassTime(
                  weekday: (ct as Map)['wk'] as int,
                  startPeriod: ct['sp'] as int,
                  endPeriod: ct['ep'] as int,
                  start: ct['s'] as String,
                  end: ct['e'] as String,
                  location: ct['l'] == null
                      ? null
                      : CourseLocation(
                          building: (ct['l'] as List)[0] as String,
                          room: (ct['l'] as List)[1] as String,
                        ),
                  weeks: ct['w'] == null ? null : (ct['w'] as List).cast<int>(),
                ),
            ],
            location: CourseLocation(
              building: (c['l'] as List)[0] as String,
              room: (c['l'] as List)[1] as String,
            ),
            colorValue: c['c'] as int? ?? 0xFF7FA8E0,
            remindMinutes: c['r'] as int?,
            exam: c['e'] == null
                ? null
                : ExamInfo(
                    date: (c['e'] as List)[0] == null
                        ? null
                        : DateTime.fromMillisecondsSinceEpoch(
                            (c['e'] as List)[0] as int,
                          ),
                    timeText: (c['e'] as List)[1] as String?,
                    location: (c['e'] as List)[2] as String?,
                    seat: (c['e'] as List)[3] as String?,
                  ),
            note: c['nt'] as String?,
          ),
      ];
      return ScheduleSharePackage(schedule: schedule, courses: courses);
    } catch (_) {
      return null;
    }
  }

  /// 从图片字节解码二维码，返回二维码原始内容；失败返回 null。
  ///
  /// 普通静态图片直接返回唯一内容；动态 GIF 逐帧识别并收集，集齐后返回
  /// 拼合的完整载荷；单帧二维码内容保持原样返回。
  static Future<String?> qrContentFromImageBytes(Uint8List bytes) async {
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;
      final collector = DynamicQrCollector();
      final frames = decoded.frames.isEmpty ? [decoded] : decoded.frames;
      for (final frame in frames) {
        final raw = _decodeQrFromSingleFrame(frame);
        if (raw == null) continue;
        final dynamicFrame = parseDynamicFrame(raw);
        if (dynamicFrame == null) return raw;
        final assembled = collector.add(raw);
        if (assembled != null) return assembled;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 对单帧图片尝试多种预处理 / 二值化组合，返回二维码原始内容。
  static String? _decodeQrFromSingleFrame(img.Image frame) {
    // 过大的图片先等比缩小，加快灰度转换与解码速度。
    final decoded = _downscale(frame, 1600);
    final variants = <img.Image>[decoded];
    // 码点偏小 / 密集时放大重试，通常能显著提高识别率。
    if (decoded.width < 1600 && decoded.height < 1600) {
      variants.add(
        img.copyResize(
          decoded,
          width: decoded.width * 2,
          height: decoded.height * 2,
          interpolation: img.Interpolation.nearest,
        ),
      );
    }
    for (final im in variants) {
      final normal = _decodeQr(im, hybrid: true, invert: false);
      if (normal != null) return normal;
      final inverted = _decodeQr(im, hybrid: true, invert: true);
      if (inverted != null) return inverted;
      final global = _decodeQr(im, hybrid: false, invert: false);
      if (global != null) return global;
    }
    return null;
  }

  /// 对单张图片做一次二维码解码；[invert] 表示是否反色（白码黑底）。
  static String? _decodeQr(
    img.Image im, {
    required bool hybrid,
    required bool invert,
  }) {
    try {
      final w = im.width;
      final h = im.height;
      final pixels = Int32List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final p = im.getPixel(x, y);
          var v =
              (p.a.toInt() << 24) |
              (p.r.toInt() << 16) |
              (p.g.toInt() << 8) |
              p.b.toInt();
          if (invert) v = 0xFFFFFFFF & ~v; // 保留 alpha，翻转 RGB
          pixels[y * w + x] = v;
        }
      }
      final source = zxing.RGBLuminanceSource(w, h, pixels);
      final bitmap = zxing.BinaryBitmap(
        hybrid
            ? zxing.HybridBinarizer(source)
            : zxing.GlobalHistogramBinarizer(source),
      );
      final result = zxing.QRCodeReader().decode(bitmap);
      return result.text;
    } catch (e) {
      debugPrint(
        'zxing 解码失败(hybrid=$hybrid, invert=$invert, '
        '${im.width}x${im.height}): $e',
      );
      return null;
    }
  }

  /// 用 image 库直接绘制二维码 PNG（白底 + 静区 + 整数像素模块）。
  ///
  /// 与 Flutter Canvas 离屏渲染相比，模块边界为整数像素、无浮点模糊，
  /// zxing 等解码器更容易识别。优先使用高纠错级别，数据过长时自动降级。
  /// [size] 二维码逻辑尺寸（不含静区），[quiet] 静区宽度，
  /// [scale] 输出分辨率倍数。无法容纳内容时返回 null。
  static Uint8List? renderQrPng(
    String payload, {
    double size = 260,
    double quiet = 20,
    int scale = 3,
  }) {
    QrCode? code;
    for (final ecl in const [
      QrErrorCorrectLevel.L,
      QrErrorCorrectLevel.M,
      QrErrorCorrectLevel.Q,
      QrErrorCorrectLevel.H,
    ]) {
      try {
        code = QrCode.fromData(data: payload, errorCorrectLevel: ecl);
        break;
      } catch (_) {}
    }
    if (code == null) return null;
    final qrImage = QrImage(code);
    final n = qrImage.moduleCount;
    final qpx = (quiet * scale).round();
    final modulePx = ((size * scale) / n).floor();
    if (modulePx < 2) return null;
    final side = n * modulePx + qpx * 2;
    final im = img.Image(width: side, height: side);
    img.fill(im, color: img.ColorRgb8(255, 255, 255));
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (qrImage.isDark(y, x)) {
          img.fillRect(
            im,
            x1: qpx + x * modulePx,
            y1: qpx + y * modulePx,
            x2: qpx + (x + 1) * modulePx - 1,
            y2: qpx + (y + 1) * modulePx - 1,
            color: img.ColorRgb8(0, 0, 0),
          );
        }
      }
    }
    return img.encodePng(im);
  }

  /// 批量绘制多帧二维码 PNG：所有帧统一模块大小与画布尺寸，避免播放时抖动。
  ///
  /// 参数含义与 [renderQrPng] 相同；任一帧无法编码时返回 null。
  static List<Uint8List>? renderQrPngs(
    List<String> payloads, {
    double size = 260,
    double quiet = 20,
    int scale = 3,
  }) {
    if (payloads.isEmpty) return null;
    if (payloads.length == 1) {
      final png = renderQrPng(
        payloads.first,
        size: size,
        quiet: quiet,
        scale: scale,
      );
      return png == null ? null : [png];
    }
    final qrImages = <QrImage>[];
    var maxModules = 0;
    for (final payload in payloads) {
      QrCode? code;
      for (final ecl in const [
        QrErrorCorrectLevel.L,
        QrErrorCorrectLevel.M,
        QrErrorCorrectLevel.Q,
        QrErrorCorrectLevel.H,
      ]) {
        try {
          code = QrCode.fromData(data: payload, errorCorrectLevel: ecl);
          break;
        } catch (_) {}
      }
      if (code == null) return null;
      final qr = QrImage(code);
      if (qr.moduleCount > maxModules) maxModules = qr.moduleCount;
      qrImages.add(qr);
    }
    final qpx = (quiet * scale).round();
    final modulePx = ((size * scale) / maxModules).floor();
    if (modulePx < 2) return null;
    final side = maxModules * modulePx + qpx * 2;
    final result = <Uint8List>[];
    for (final qrImage in qrImages) {
      final n = qrImage.moduleCount;
      final offset = ((side - n * modulePx) / 2).floor();
      final im = img.Image(width: side, height: side);
      img.fill(im, color: img.ColorRgb8(255, 255, 255));
      for (var y = 0; y < n; y++) {
        for (var x = 0; x < n; x++) {
          if (qrImage.isDark(y, x)) {
            img.fillRect(
              im,
              x1: offset + x * modulePx,
              y1: offset + y * modulePx,
              x2: offset + (x + 1) * modulePx - 1,
              y2: offset + (y + 1) * modulePx - 1,
              color: img.ColorRgb8(0, 0, 0),
            );
          }
        }
      }
      result.add(img.encodePng(im));
    }
    return result;
  }

  /// 二维码的统一渲染参数：逻辑尺寸 [qrRenderSize]、静区 [qrQuiet]。
  /// 页面展示以 [qrScale] 倍分辨率输出；分享卡片以 [shareCardScale] 倍输出，
  /// 让卡片尺寸保持在 1000 像素以内，避免微信等应用提示“图片过大”。
  static const double qrRenderSize = 260;
  static const double qrQuiet = 20;
  static const int qrScale = 3;
  static const int shareCardScale = 2;

  /// 生成分享卡片用的二维码 PNG（按 [shareCardScale] 输出）。
  static List<Uint8List>? renderShareCardQrPngs(List<String> payloads) =>
      renderQrPngs(
        payloads,
        size: qrRenderSize,
        quiet: qrQuiet,
        scale: shareCardScale,
      );

  /// 离屏绘制分享卡片的底图（不含二维码），返回 PNG 与二维码留白区域。
  ///
  /// 文字 / 图标用 Flutter Canvas 绘制、按 [shareCardScale] 倍输出；二维码
  /// 区域留白，由调用方把 image 库绘制的二维码原像素居中合成进去。
  static Future<
      ({Uint8List png, int qrX, int qrY, int qrArea})?> _renderShareCardBase({
    required String title,
    required String subtitle,
    required String tip,
  }) async {
    final scale = shareCardScale.toDouble();
    const w = 380.0;
    const pad = 16.0;
    const iconSize = 18.0;

    // 软件图标
    final iconData = await rootBundle.load('assets/ClassPath_1024.png');
    final iconImage = await decodeImageFromList(iconData.buffer.asUint8List());
    final iconSrc = Rect.fromLTWH(
      0,
      0,
      iconImage.width.toDouble(),
      iconImage.height.toDouble(),
    );

    // 预排版各段文字，拿到真实尺寸。
    final nameTp = TextPainter(
      text: TextSpan(
        text: title,
        style: const TextStyle(
          fontSize: AppTypography.title,
          fontWeight: FontWeight.w600,
          color: Color(0xFF222222),
          height: 1.3,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: w - pad * 2);
    final subTp = TextPainter(
      text: TextSpan(
        text: subtitle,
        style: const TextStyle(fontSize: AppTypography.caption, color: Color(0xFF888888)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final tipTp = TextPainter(
      text: TextSpan(
        text: tip,
        style: const TextStyle(fontSize: AppTypography.caption, color: Color(0xFF666666)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final brandTp = TextPainter(
      text: const TextSpan(
        text: '课途',
        style: TextStyle(
          fontSize: AppTypography.body,
          color: Color(0xFF333333),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    // 卡片总高。
    final qrArea = qrRenderSize + qrQuiet * 2;
    final h = pad +
        iconSize +
        10 +
        nameTp.height +
        4 +
        subTp.height +
        12 +
        qrArea +
        12 +
        tipTp.height +
        pad;

    // 离屏绘制文字层（放大 scale 倍保证导出清晰），二维码区域留白。
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(scale);
    canvas.drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = Colors.white);
    canvas.drawRSuperellipse(
      ui.RSuperellipse.fromRectAndRadius(
        Rect.fromLTWH(0, 0, w, h),
        const Radius.circular(16),
      ),
      Paint()..color = Colors.white,
    );

    // 顶部：软件图标 + 课途
    final brandTotal = iconSize + 6 + brandTp.width;
    var y = pad;
    final iconX = (w - brandTotal) / 2;
    canvas.drawImageRect(
      iconImage,
      iconSrc,
      Rect.fromLTWH(iconX, y, iconSize, iconSize),
      Paint()..filterQuality = FilterQuality.high,
    );
    brandTp.paint(
      canvas,
      Offset(iconX + iconSize + 6, y + (iconSize - brandTp.height) / 2),
    );
    y += iconSize + 10;

    // 名称
    nameTp.paint(canvas, Offset((w - nameTp.width) / 2, y));
    y += nameTp.height + 4;

    // 副标题（如「共 16 周」）
    subTp.paint(canvas, Offset((w - subTp.width) / 2, y));
    y += subTp.height + 12;

    // 二维码区域留白（二维码 PNG 稍后合成）。
    final qrX = (w - qrArea) / 2;
    final qrY = y;
    canvas.drawRect(
      Rect.fromLTWH(qrX, y, qrArea, qrArea),
      Paint()..color = Colors.white,
    );
    y += qrArea + 12;

    // 提示文字
    tipTp.paint(canvas, Offset((w - tipTp.width) / 2, y));

    final picture = recorder.endRecording();
    final image = await picture.toImage(
      (w * scale).toInt(),
      (h * scale).toInt(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    iconImage.dispose();
    final cardPng = data?.buffer.asUint8List();
    if (cardPng == null) return null;
    return (
      png: cardPng,
      qrX: (qrX * scale).round(),
      qrY: (qrY * scale).round(),
      qrArea: (qrArea * scale).round(),
    );
  }

  /// 把二维码图片按比例缩放到留白区域内（正常尺寸不会触发缩放）。
  static img.Image _fitQrToArea(img.Image qr, int area) {
    final longest = qr.width > qr.height ? qr.width : qr.height;
    if (longest <= area) return qr;
    final ratio = area / longest;
    return img.copyResize(
      qr,
      width: (qr.width * ratio).floor().clamp(1, area),
      height: (qr.height * ratio).floor().clamp(1, area),
    );
  }

  /// 将二维码居中合成到分享卡片的留白区域。
  static void _compositeQr(
    img.Image target,
    img.Image qr,
    ({Uint8List png, int qrX, int qrY, int qrArea}) layout,
  ) {
    final fitted = _fitQrToArea(qr, layout.qrArea);
    final dstX = layout.qrX + ((layout.qrArea - fitted.width) / 2).round();
    final dstY = layout.qrY + ((layout.qrArea - fitted.height) / 2).round();
    img.compositeImage(target, fitted, dstX: dstX, dstY: dstY);
  }

  /// 离屏绘制「分享卡片」PNG：顶部课途图标 + 名称，中部二维码，底部提示。
  ///
  /// [qrPng] 由 [renderShareCardQrPngs] 生成（[shareCardScale] 倍输出）。
  /// 绘制失败返回 null。
  static Future<Uint8List?> renderShareCardPng({
    required Uint8List qrPng,
    required String title,
    required String subtitle,
    required String tip,
  }) async {
    final qrDecoded = img.decodeImage(qrPng);
    if (qrDecoded == null) return null;
    final layout = await _renderShareCardBase(
      title: title,
      subtitle: subtitle,
      tip: tip,
    );
    if (layout == null) return null;
    final base = img.decodeImage(layout.png);
    if (base == null) return null;
    _compositeQr(base, qrDecoded, layout);
    return img.encodePng(base);
  }

  /// 离屏绘制动态「分享卡片」GIF：版式与 [renderShareCardPng] 一致，
  /// 中部二维码逐帧切换并无限循环播放。
  ///
  /// [qrPngs] 由 [renderShareCardQrPngs] 生成（[shareCardScale] 倍输出），
  /// 尺寸统一。所有帧共用同一套调色板，避免文字和图标在二维码切换时闪烁。
  /// 绘制失败返回 null。
  static Future<Uint8List?> renderShareCardGif({
    required List<Uint8List> qrPngs,
    required String title,
    required String subtitle,
    required String tip,
    int frameDurationMs = qrFrameDurationMs,
  }) async {
    if (qrPngs.isEmpty) return null;
    final qrImages = <img.Image>[];
    for (final png in qrPngs) {
      final decoded = img.decodeImage(png);
      if (decoded == null) return null;
      qrImages.add(decoded);
    }
    final layout = await _renderShareCardBase(
      title: title,
      subtitle: subtitle,
      tip: tip,
    );
    if (layout == null) return null;
    final base = img.decodeImage(layout.png);
    if (base == null) return null;

    // 用第一帧建立统一调色板（含二维码纯黑纯白与文字/图标颜色）。
    final first = base.clone();
    _compositeQr(first, qrImages.first, layout);
    final quantizer = img.OctreeQuantizer(first, numberOfColors: 64);
    final delayCs = (frameDurationMs / 10).round().clamp(2, 65535);
    final encoder = img.GifEncoder(
      delay: delayCs,
      repeat: 0,
      dither: img.DitherKernel.none,
    );
    for (final qrImage in qrImages) {
      final frame = base.clone();
      _compositeQr(frame, qrImage, layout);
      final indexed = img.ditherImage(
        frame,
        quantizer: quantizer,
        kernel: img.DitherKernel.none,
      );
      encoder.addFrame(indexed, duration: delayCs);
    }
    return encoder.finish();
  }

  /// 等比缩小图片，使长边不超过 [maxSide]。
  static img.Image _downscale(img.Image image, int maxSide) {
    final w = image.width;
    final h = image.height;
    final longest = w > h ? w : h;
    if (longest <= maxSide) return image;
    final scale = maxSide / longest;
    return img.copyResize(
      image,
      width: (w * scale).round(),
      height: (h * scale).round(),
    );
  }
}
