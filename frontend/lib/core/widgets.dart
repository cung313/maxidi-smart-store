import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'format.dart';

class PageHeading extends StatelessWidget {
  const PageHeading({
    required this.title,
    required this.subtitle,
    this.trailing,
    super.key,
  });

  final String title;
  final String subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 5),
              Text(
                subtitle,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: const Color(0xff62716c),
                ),
              ),
            ],
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

class MaxidiSmartSearchBar extends StatefulWidget {
  const MaxidiSmartSearchBar({
    required this.controller,
    required this.items,
    required this.onSelected,
    this.hintText = 'Tìm tên, PLU, barcode hoặc cửa hàng',
    this.onChanged,
    this.onSubmitted,
    this.showDetailedSearch = true,
    super.key,
  });

  final TextEditingController controller;
  final List<Map<String, dynamic>> items;
  final ValueChanged<Map<String, dynamic>> onSelected;
  final String hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool showDetailedSearch;

  @override
  State<MaxidiSmartSearchBar> createState() => _MaxidiSmartSearchBarState();
}

class _MaxidiSmartSearchBarState extends State<MaxidiSmartSearchBar> {
  late final FocusNode _focusNode;
  bool _selectionCommitted = false;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(debugLabel: 'MAXIDI smart search')
      ..addListener(_clearOnRefocus)
      ..onKeyEvent = (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey != LogicalKeyboardKey.tab &&
            event.logicalKey != LogicalKeyboardKey.enter) {
          return KeyEventResult.ignored;
        }
        final matches = _ranked(widget.controller.text);
        if (matches.isEmpty) return KeyEventResult.ignored;
        _select(matches.first);
        return KeyEventResult.handled;
      };
  }

  @override
  void dispose() {
    _focusNode.removeListener(_clearOnRefocus);
    _focusNode.dispose();
    super.dispose();
  }

  void _clearOnRefocus() {
    if (_focusNode.hasFocus) _clearSelectedQuery();
  }

  void _clearSelectedQuery() {
    if (!_selectionCommitted) return;
    _selectionCommitted = false;
    widget.controller.clear();
    widget.onChanged?.call('');
  }

  String _title(Map<String, dynamic> item) {
    final name =
        item['name']?.toString() ??
        item['product_name']?.toString() ??
        item['store_name']?.toString() ??
        item['full_name']?.toString() ??
        '';
    final code = item['plu']?.toString() ?? item['store_code']?.toString();
    return code == null || code.isEmpty ? name : '$code · $name';
  }

  String _searchableText(Map<String, dynamic> item) => normalizeVietnamese(
    [
      item['name'],
      item['product_name'],
      item['plu'],
      item['barcode'],
      item['store_code'],
      item['store_name'],
      item['username'],
      item['email'],
      item['dispo_code'],
    ].whereType<Object>().join(' '),
  );

  int _distance(String left, String right) {
    if (left.isEmpty || right.isEmpty) return left.length + right.length;
    var previous = List<int>.generate(right.length + 1, (index) => index);
    for (var i = 0; i < left.length; i++) {
      final current = List<int>.filled(right.length + 1, 0)..[0] = i + 1;
      for (var j = 0; j < right.length; j++) {
        current[j + 1] = [
          current[j] + 1,
          previous[j + 1] + 1,
          previous[j] + (left[i] == right[j] ? 0 : 1),
        ].reduce((a, b) => a < b ? a : b);
      }
      previous = current;
    }
    return previous.last;
  }

  List<Map<String, dynamic>> _ranked(String query, {int limit = 8}) {
    final needle = normalizeVietnamese(query.trim());
    if (needle.isEmpty) return [];
    final scored = <({Map<String, dynamic> item, int score})>[];
    for (final item in widget.items) {
      final searchable = _searchableText(item);
      final terms = searchable.split(RegExp(r'\s+'));
      final score = searchable == needle
          ? 0
          : searchable.startsWith(needle)
          ? 1
          : searchable.contains(needle)
          ? 2
          : terms.any((term) => term.startsWith(needle))
          ? 3
          : needle.length >= 3 &&
                terms.any(
                  (term) =>
                      term.length >= needle.length &&
                      _distance(term.substring(0, needle.length), needle) <= 1,
                )
          ? 4
          : 5;
      if (score < 5) scored.add((item: item, score: score));
    }
    scored.sort((left, right) {
      final rank = left.score.compareTo(right.score);
      return rank != 0 ? rank : _title(left.item).compareTo(_title(right.item));
    });
    return scored.map((entry) => entry.item).take(limit).toList();
  }

  void _select(Map<String, dynamic> item) {
    widget.controller.value = TextEditingValue(
      text: _title(item),
      selection: TextSelection.collapsed(offset: _title(item).length),
    );
    widget.onSelected(item);
    _focusNode.requestFocus();
    _selectionCommitted = true;
  }

  Future<void> _showDetailedSearch() async {
    var query = widget.controller.text;
    var dispo = '';
    var status = '';
    var price = '';
    final searchController = TextEditingController(text: query);
    final dispos =
        widget.items
            .map((item) => item['dispo_code']?.toString() ?? '')
            .where((code) => code.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final needle = normalizeVietnamese(query.trim());
            final candidates = needle.isEmpty
                ? widget.items
                : _ranked(query, limit: widget.items.length);
            final matches =
                candidates.where((item) {
                  if (dispo.isNotEmpty &&
                      item['dispo_code']?.toString() != dispo) {
                    return false;
                  }
                  if (status.isNotEmpty &&
                      item['status_color']?.toString().toUpperCase() !=
                          status) {
                    return false;
                  }
                  final hasPrice = numberOf(item, 'selling_price') > 0;
                  if (price == 'priced' && !hasPrice) return false;
                  if (price == 'unpriced' && hasPrice) return false;
                  return true;
                }).toList()..sort((left, right) {
                  final leftRank = needle.isEmpty
                      ? 0
                      : _searchableText(left).contains(needle)
                      ? 0
                      : 1;
                  final rightRank = needle.isEmpty
                      ? 0
                      : _searchableText(right).contains(needle)
                      ? 0
                      : 1;
                  return leftRank.compareTo(rightRank);
                });
            return Dialog(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 900,
                  maxHeight: 720,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Tìm kiếm chi tiết',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        autofocus: true,
                        controller: searchController,
                        onChanged: (value) => setDialogState(() {
                          query = value;
                          widget.controller.text = value;
                        }),
                        decoration: const InputDecoration(
                          hintText: 'Từ khóa, PLU, barcode hoặc tên không dấu',
                          prefixIcon: Icon(Icons.search),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          DropdownButton<String>(
                            value: dispo,
                            hint: const Text('Mọi Dispo'),
                            items: [
                              const DropdownMenuItem(
                                value: '',
                                child: Text('Mọi Dispo'),
                              ),
                              for (final code in dispos)
                                DropdownMenuItem(
                                  value: code,
                                  child: Text('Dispo $code'),
                                ),
                            ],
                            onChanged: (value) =>
                                setDialogState(() => dispo = value ?? ''),
                          ),
                          DropdownButton<String>(
                            value: status,
                            hint: const Text('Mọi trạng thái tồn'),
                            items: const [
                              DropdownMenuItem(
                                value: '',
                                child: Text('Mọi trạng thái tồn'),
                              ),
                              DropdownMenuItem(
                                value: 'RED',
                                child: Text('Cần nhập'),
                              ),
                              DropdownMenuItem(
                                value: 'YELLOW',
                                child: Text('Sắp hết'),
                              ),
                              DropdownMenuItem(
                                value: 'GREEN',
                                child: Text('Đủ hàng'),
                              ),
                            ],
                            onChanged: (value) =>
                                setDialogState(() => status = value ?? ''),
                          ),
                          DropdownButton<String>(
                            value: price,
                            hint: const Text('Mọi tình trạng giá'),
                            items: const [
                              DropdownMenuItem(
                                value: '',
                                child: Text('Mọi tình trạng giá'),
                              ),
                              DropdownMenuItem(
                                value: 'priced',
                                child: Text('Có giá bán'),
                              ),
                              DropdownMenuItem(
                                value: 'unpriced',
                                child: Text('Chưa có giá'),
                              ),
                            ],
                            onChanged: (value) =>
                                setDialogState(() => price = value ?? ''),
                          ),
                        ],
                      ),
                      const Divider(height: 18),
                      Expanded(
                        child: matches.isEmpty
                            ? const Center(
                                child: Text('Không có mục nào khớp bộ lọc.'),
                              )
                            : ListView.builder(
                                itemCount: matches.length,
                                itemBuilder: (context, index) {
                                  final item = matches[index];
                                  final meta = [
                                    if (item['dispo_code'] != null)
                                      'Dispo ${item['dispo_code']}',
                                    if (item['status_color'] != null)
                                      item['status_color'].toString(),
                                    if (item['current_qty'] != null)
                                      'Tồn ${item['current_qty']}',
                                    if (item['selling_price'] != null)
                                      money(numberOf(item, 'selling_price')),
                                  ].join(' · ');
                                  return ListTile(
                                    dense: true,
                                    title: Text(_title(item)),
                                    subtitle: meta.isEmpty ? null : Text(meta),
                                    onTap: () {
                                      Navigator.pop(dialogContext);
                                      _select(item);
                                    },
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    } finally {
      searchController.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Autocomplete<Map<String, dynamic>>(
          textEditingController: widget.controller,
          focusNode: _focusNode,
          displayStringForOption: _title,
          optionsBuilder: (value) => _ranked(value.text),
          onSelected: (item) {
            widget.onSelected(item);
            _selectionCommitted = true;
          },
          fieldViewBuilder:
              (context, controller, focusNode, onFieldSubmitted) => TextField(
                controller: controller,
                focusNode: focusNode,
                onTap: _clearSelectedQuery,
                onChanged: (value) {
                  _selectionCommitted = false;
                  widget.onChanged?.call(value);
                },
                onSubmitted: (value) {
                  if (_ranked(value).isEmpty) widget.onSubmitted?.call(value);
                },
                decoration: InputDecoration(
                  hintText: widget.hintText,
                  prefixIcon: const Icon(Icons.search),
                  isDense: true,
                ),
              ),
          optionsViewBuilder: (context, onSelected, options) => Align(
            alignment: Alignment.topLeft,
            child: Material(
              elevation: 6,
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 640,
                  maxHeight: 340,
                ),
                child: ListView.builder(
                  padding: EdgeInsets.zero,
                  shrinkWrap: true,
                  itemCount: options.length,
                  itemBuilder: (context, index) {
                    final option = options.elementAt(index);
                    return ListTile(
                      dense: true,
                      title: Text(_title(option)),
                      subtitle: Text(
                        [
                          if (option['barcode'] != null)
                            option['barcode'].toString(),
                          if (option['dispo_code'] != null)
                            'Dispo ${option['dispo_code']}',
                        ].join(' · '),
                      ),
                      onTap: () => onSelected(option),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
      if (widget.showDetailedSearch) ...[
        const SizedBox(width: 4),
        IconButton(
          tooltip: 'Mở bộ lọc và danh sách chi tiết',
          onPressed: _showDetailedSearch,
          icon: const Icon(Icons.menu),
        ),
      ],
    ],
  );
}

class MetricCard extends StatelessWidget {
  const MetricCard({
    required this.label,
    required this.value,
    required this.icon,
    this.tint = const Color(0xffe6f4f1),
    this.detail,
    super.key,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color tint;
  final String? detail;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: tint,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: const Color(0xff075e58)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 4),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (detail != null)
                  Text(detail!, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class LoadError extends StatelessWidget {
  const LoadError({required this.message, required this.onRetry, super.key});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off_outlined, size: 44, color: Colors.grey),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('Thử lại'),
          ),
        ],
      ),
    ),
  );
}

Widget sectionCard({required Widget child, EdgeInsetsGeometry? padding}) =>
    Card(
      child: Padding(
        padding: padding ?? const EdgeInsets.all(18),
        child: child,
      ),
    );
