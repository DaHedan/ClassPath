import 'package:flutter/material.dart';

import 'app_typography.dart';

/// 表单输入框统一使用连续曲率圆角。
const RoundedSuperellipseBorder kFieldShape = RoundedSuperellipseBorder(
  borderRadius: BorderRadius.all(Radius.circular(12)),
);

/// 输入框默认无描边，聚焦或出错时再描边。
const ShapedInputBorder kFieldBorder = ShapedInputBorder(
  shape: kFieldShape,
  borderSide: BorderSide.none,
);

ShapedInputBorder appFieldBorder(Color color) => ShapedInputBorder(
      shape: kFieldShape,
      borderSide: BorderSide(color: color, width: 1.5),
    );

/// 统一的浅填充输入框装饰：标签放在框外，不再切开顶边。
InputDecoration appFieldDecoration(
  BuildContext context, {
  String? hintText,
  String? errorText,
  int? errorMaxLines,
  Widget? prefixIcon,
  Widget? suffixIcon,
  BoxConstraints? suffixIconConstraints,
  EdgeInsetsGeometry? contentPadding,
  bool isDense = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  return InputDecoration(
    hintText: hintText,
    hintStyle: TextStyle(
      fontSize: AppTypography.body,
      color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
    ),
    errorText: errorText,
    errorMaxLines: errorMaxLines,
    errorStyle: TextStyle(
      fontSize: AppTypography.caption,
      color: scheme.error,
    ),
    filled: true,
    fillColor: scheme.surfaceContainerHighest,
    isDense: isDense,
    contentPadding: contentPadding ??
        const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    border: kFieldBorder,
    enabledBorder: kFieldBorder,
    disabledBorder: kFieldBorder,
    focusedBorder: appFieldBorder(scheme.primary),
    errorBorder: appFieldBorder(scheme.error),
    focusedErrorBorder: appFieldBorder(scheme.error),
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    suffixIconConstraints: suffixIconConstraints,
  );
}

/// 外置标签 + 输入控件的纵向组合。
class AppFormField extends StatelessWidget {
  final String? label;
  final Widget child;
  final double spacing;

  const AppFormField({
    super.key,
    this.label,
    required this.child,
    this.spacing = 6,
  });

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    if (label == null) return child;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: AppTypography.caption,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        SizedBox(height: spacing),
        child,
      ],
    );
  }
}
