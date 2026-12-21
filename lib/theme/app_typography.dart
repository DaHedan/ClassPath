/// 全局字号层级：全应用只使用这四档字号。
/// 字重只用两档：默认与 w600，w600 仅用于标题、分区标题、选中态和关键徽标。
///
/// - [display] 大数字 / 计时等突出展示；
/// - [title] 页面标题、弹窗标题、空态主标题；
/// - [body] 正文、列表标题、按钮、分区小标题；
/// - [caption] 辅助说明、元信息、错误提示。
abstract final class AppTypography {
  static const double display = 28;
  static const double title = 18;
  static const double body = 14;
  static const double caption = 12;
}
