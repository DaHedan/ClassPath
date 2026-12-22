import 'package:flutter/material.dart';
import '../theme/app_form.dart';
import '../theme/app_typography.dart';

/// 一个可选项：值 + 展示文字。
typedef SearchSelectOption<T> = ({T value, String label});

/// 选项超过该数量时显示搜索框。
const int kSearchSelectThreshold = 10;

/// 选项列表区域的最大高度（逻辑像素）。
const double kSearchSelectMaxHeight = 264;

/// 弹出可搜索的单项选择对话框。
///
/// 选项超过 10 个时自动显示搜索框；列表区域最高 264 像素，超出滚动。
Future<T?> showSearchSelectDialog<T>({
  required BuildContext context,
  required String title,
  required List<SearchSelectOption<T>> options,
  T? value,
  String searchHint = '搜索',
  String emptyText = '没有匹配的选项',
}) {
  return showDialog<T>(
    context: context,
    builder: (_) => _SearchSelectDialog<T>(
      title: title,
      options: options,
      value: value,
      searchHint: searchHint,
      emptyText: emptyText,
    ),
  );
}

class _SearchSelectDialog<T> extends StatefulWidget {
  final String title;
  final List<SearchSelectOption<T>> options;
  final T? value;
  final String searchHint;
  final String emptyText;

  const _SearchSelectDialog({
    required this.title,
    required this.options,
    this.value,
    required this.searchHint,
    required this.emptyText,
  });

  @override
  State<_SearchSelectDialog<T>> createState() => _SearchSelectDialogState<T>();
}

class _SearchSelectDialogState<T> extends State<_SearchSelectDialog<T>> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool get _showSearch => widget.options.length > kSearchSelectThreshold;

  List<SearchSelectOption<T>> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.options;
    return widget.options
        .where((o) => o.label.toLowerCase().contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = _filtered;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_showSearch) ...[
              TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: appFieldDecoration(
                  context,
                  isDense: true,
                  hintText: widget.searchHint,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
              const SizedBox(height: 8),
            ],
            ConstrainedBox(
              constraints:
                  const BoxConstraints(maxHeight: kSearchSelectMaxHeight),
              child: items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Text(
                        widget.emptyText,
                        style: TextStyle(
                          fontSize: AppTypography.body,
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final selected = item.value == widget.value;
                        return ListTile(
                          dense: true,
                          selected: selected,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 4),
                          title: Text(
                            item.label,
                            style: const TextStyle(fontSize: AppTypography.body),
                          ),
                          trailing: selected
                              ? Icon(
                                  Icons.check,
                                  size: 18,
                                  color: theme.colorScheme.primary,
                                )
                              : null,
                          onTap: () => Navigator.pop(context, item.value),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

/// 带边框的表单选择器：点击后弹出 [showSearchSelectDialog]。
class SearchSelectField<T> extends StatelessWidget {
  final T? value;
  final List<SearchSelectOption<T>> options;
  final ValueChanged<T> onChanged;
  final String? label;
  final String? hintText;
  final String searchHint;
  final bool dense;

  const SearchSelectField({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.label,
    this.hintText,
    this.searchHint = '搜索',
    this.dense = false,
  });

  String? get _selectedLabel {
    for (final option in options) {
      if (option.value == value) return option.label;
    }
    return null;
  }

  Future<void> _open(BuildContext context) async {
    final picked = await showSearchSelectDialog<T>(
      context: context,
      title: label ?? hintText ?? '选择',
      options: options,
      value: value,
      searchHint: searchHint,
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedLabel = _selectedLabel;
    final hasSelection = selectedLabel != null;
    final hintColor =
        theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.65);
    final field = Material(
      color: theme.colorScheme.surfaceContainerHighest,
      shape: kFieldShape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        customBorder: kFieldShape,
        onTap: () => _open(context),
        child: InputDecorator(
          isEmpty: !hasSelection,
          decoration: InputDecoration(
            hintText: hasSelection ? null : hintText,
            hintStyle: TextStyle(
              fontSize: AppTypography.body,
              color: hintColor,
            ),
            isDense: dense,
            contentPadding: EdgeInsets.only(
              left: 14,
              right: 6,
              top: dense ? 10 : 14,
              bottom: dense ? 10 : 14,
            ),
            suffixIcon: Icon(
              Icons.arrow_drop_down,
              size: 22,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            suffixIconConstraints:
                const BoxConstraints(minWidth: 36, minHeight: 36),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            errorBorder: InputBorder.none,
            focusedErrorBorder: InputBorder.none,
            filled: false,
          ),
          child: Text(
            selectedLabel ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: hasSelection
                  ? theme.colorScheme.onSurface
                  : hintColor,
            ),
          ),
        ),
      ),
    );
    return AppFormField(label: label, child: field);
  }
}
