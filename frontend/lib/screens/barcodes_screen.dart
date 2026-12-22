import 'package:barcode_widget/barcode_widget.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/format.dart';
import '../core/report_export.dart';
import '../core/widgets.dart';

class BarcodesScreen extends ConsumerStatefulWidget {
  const BarcodesScreen({super.key});

  @override
  ConsumerState<BarcodesScreen> createState() => _BarcodesScreenState();
}

class _BarcodesScreenState extends ConsumerState<BarcodesScreen> {
  final _search = TextEditingController();
  late Future<List<Json>> _products;
  final Set<String> _selected = {};
  String _dispo = '';
  String _status = 'ALL';
  bool _onlyPriced = false;
  bool _printing = false;

  @override
  void initState() {
    super.initState();
    _products = _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<List<Json>> _load() async {
    final isAdmin = ref.read(authControllerProvider).role == 'ADMIN';
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            isAdmin ? '/api/admin/products' : '/api/ms/products',
          );
      return asJsonList(response.data);
    } on DioException {
      rethrow;
    }
  }

  void _reload() => setState(() => _products = _load());

  String _barcode(Json product) {
    final direct = textOf(product, 'barcode');
    if (direct.isNotEmpty) return direct;
    final barcodes = asJsonList(product['barcodes']);
    if (barcodes.isEmpty) return '';
    final primary = barcodes.where((item) => item['is_primary'] == true);
    return textOf(primary.isEmpty ? barcodes.first : primary.first, 'barcode');
  }

  List<Json> _filtered(List<Json> products) {
    final query = normalizeVietnamese(_search.text.trim());
    return products.where((product) {
      final fields = normalizeVietnamese(
        [
          product['name'],
          product['product_name'],
          product['plu'],
          product['barcode'],
          product['dispo_code'],
        ].whereType<Object>().join(' '),
      );
      if (query.isNotEmpty && !fields.contains(query)) return false;
      if (_dispo.isNotEmpty && textOf(product, 'dispo_code') != _dispo) {
        return false;
      }
      if (_status != 'ALL' &&
          textOf(product, 'status_color').toUpperCase() != _status) {
        return false;
      }
      if (_onlyPriced && numberOf(product, 'selling_price') <= 0) return false;
      return true;
    }).toList();
  }

  bool _isValidEan13(String code) {
    if (!RegExp(r'^\d{13}$').hasMatch(code)) return false;
    final sum = List<int>.generate(12, (index) {
      final digit = int.parse(code[index]);
      return digit * (index.isEven ? 1 : 3);
    }).fold<int>(0, (total, value) => total + value);
    return (10 - sum % 10) % 10 == int.parse(code[12]);
  }

  String _escapeHtml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  Future<void> _print(List<Json> products, {bool entireGroup = false}) async {
    final labels = entireGroup
        ? products
        : products
              .where((product) => _selected.contains(textOf(product, 'id')))
              .toList();
    if (labels.isEmpty) {
      _notice('Chọn ít nhất một sản phẩm để in.');
      return;
    }
    if (labels.any((product) => _barcode(product).isEmpty)) {
      _notice('Có sản phẩm chưa có barcode. Hãy chạy migration barcode trước.');
      return;
    }
    setState(() => _printing = true);
    try {
      final htmlLabels = labels.map((product) {
        final code = _barcode(product);
        final barcode =
            (_isValidEan13(code) ? Barcode.ean13() : Barcode.code128()).toSvg(
              code,
              width: 360,
              height: 92,
              drawText: false,
            );
        return '''
          <article class="label">
            <div class="name">${_escapeHtml(textOf(product, 'name', textOf(product, 'product_name')))}</div>
            <div class="barcode">$barcode</div>
            <div class="meta"><span>PLU ${_escapeHtml(textOf(product, 'plu'))}</span><span>${_escapeHtml(code)}</span></div>
            ${numberOf(product, 'selling_price') > 0 ? '<div class="price">${_escapeHtml(money(numberOf(product, 'selling_price')))}</div>' : ''}
          </article>
        ''';
      }).join();
      final html =
          '''
        <!doctype html>
        <html lang="vi"><head><meta charset="utf-8"><title>MAXIDI · In mã vạch</title>
        <style>
          @page { size: A4; margin: 10mm; }
          * { box-sizing: border-box; }
          body { margin: 0; color: #0f172a; font: 10pt Arial, sans-serif; }
          main { display: grid; grid-template-columns: repeat(3, 1fr); gap: 5mm; }
          .label { height: 43mm; border: .25mm solid #cbd5e1; padding: 3mm; display: flex; flex-direction: column; justify-content: space-between; overflow: hidden; break-inside: avoid; }
          .name { font-weight: 700; font-size: 9pt; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
          .barcode { width: 100%; height: 23mm; display: flex; align-items: center; justify-content: center; }
          .barcode svg { width: 100%; height: 100%; }
          .meta { display: flex; justify-content: space-between; gap: 2mm; font: 8pt monospace; }
          .price { color: #db2777; font-weight: 700; font-size: 9pt; }
          @media screen { body { padding: 10mm; background: #f4f7fb; } .label { background: white; } }
        </style></head>
        <body><main>$htmlLabels</main><script>window.addEventListener('load', () => window.print());</script></body></html>
      ''';
      await printHtmlDocument(html);
    } on UnsupportedError catch (error) {
      _notice(error.message ?? 'In mã vạch chỉ hỗ trợ trên Web.');
    } on StateError catch (error) {
      _notice(error.message);
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Json>>(
    future: _products,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final all = snapshot.data!;
      final rows = _filtered(all);
      final dispos =
          all
              .map((product) => textOf(product, 'dispo_code'))
              .where((code) => code.isNotEmpty)
              .toSet()
              .toList()
            ..sort();
      final visibleIds = rows.map((row) => textOf(row, 'id')).toSet();
      final allVisibleSelected =
          visibleIds.isNotEmpty && visibleIds.every(_selected.contains);
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageHeading(
              title: 'In mã vạch',
              subtitle:
                  'Chọn sản phẩm hoặc nhóm Dispo để in nhãn A4 quét được bằng POS.',
              trailing: FilledButton.icon(
                onPressed: _printing || !kIsWeb ? null : () => _print(rows),
                icon: _printing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.print_outlined),
                label: Text('In ${_selected.length} nhãn'),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 420,
                  child: MaxidiSmartSearchBar(
                    controller: _search,
                    items: all,
                    onChanged: (_) => setState(() {}),
                    onSelected: (product) =>
                        setState(() => _selected.add(textOf(product, 'id'))),
                  ),
                ),
                DropdownButton<String>(
                  value: _dispo,
                  items: [
                    const DropdownMenuItem(value: '', child: Text('Mọi Dispo')),
                    for (final code in dispos)
                      DropdownMenuItem(value: code, child: Text('Dispo $code')),
                  ],
                  onChanged: (value) => setState(() => _dispo = value ?? ''),
                ),
                FilledButton.tonalIcon(
                  onPressed: _printing || !kIsWeb || _dispo.isEmpty
                      ? null
                      : () {
                          final group = all
                              .where(
                                (product) =>
                                    textOf(product, 'dispo_code') == _dispo,
                              )
                              .toList();
                          setState(
                            () => _selected.addAll(
                              group.map((product) => textOf(product, 'id')),
                            ),
                          );
                          _print(group, entireGroup: true);
                        },
                  icon: const Icon(Icons.print_outlined),
                  label: const Text('Chọn & In cả nhóm Dispo'),
                ),
                DropdownButton<String>(
                  value: _status,
                  items: const [
                    DropdownMenuItem(
                      value: 'ALL',
                      child: Text('Mọi trạng thái tồn'),
                    ),
                    DropdownMenuItem(value: 'RED', child: Text('Cần nhập')),
                    DropdownMenuItem(value: 'YELLOW', child: Text('Sắp hết')),
                    DropdownMenuItem(value: 'GREEN', child: Text('Đủ hàng')),
                  ],
                  onChanged: (value) =>
                      setState(() => _status = value ?? 'ALL'),
                ),
                FilterChip(
                  label: const Text('Có giá bán'),
                  selected: _onlyPriced,
                  onSelected: (value) => setState(() => _onlyPriced = value),
                ),
                OutlinedButton.icon(
                  onPressed: () => setState(() {
                    if (allVisibleSelected) {
                      _selected.removeAll(visibleIds);
                    } else {
                      _selected.addAll(visibleIds);
                    }
                  }),
                  icon: Icon(
                    allVisibleSelected ? Icons.deselect : Icons.select_all,
                  ),
                  label: Text(
                    allVisibleSelected ? 'Bỏ chọn tất cả' : 'Chọn cả nhóm',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('${rows.length} sản phẩm · ${_selected.length} đã chọn'),
            const SizedBox(height: 4),
            Expanded(
              child: rows.isEmpty
                  ? const Center(child: Text('Không có sản phẩm phù hợp.'))
                  : SingleChildScrollView(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          headingRowHeight: 38,
                          dataRowMinHeight: 40,
                          dataRowMaxHeight: 48,
                          columns: const [
                            DataColumn(label: Text('Chọn')),
                            DataColumn(label: Text('PLU')),
                            DataColumn(label: Text('Barcode')),
                            DataColumn(label: Text('Sản phẩm')),
                            DataColumn(label: Text('Dispo')),
                            DataColumn(label: Text('Giá bán')),
                            DataColumn(label: Text('Xem nhãn')),
                          ],
                          rows: [
                            for (final product in rows)
                              DataRow(
                                selected: _selected.contains(
                                  textOf(product, 'id'),
                                ),
                                onSelectChanged: (value) => setState(() {
                                  final id = textOf(product, 'id');
                                  if (value == true) {
                                    _selected.add(id);
                                  } else {
                                    _selected.remove(id);
                                  }
                                }),
                                cells: [
                                  DataCell(
                                    Checkbox(
                                      value: _selected.contains(
                                        textOf(product, 'id'),
                                      ),
                                      onChanged: (value) => setState(() {
                                        final id = textOf(product, 'id');
                                        if (value == true) {
                                          _selected.add(id);
                                        } else {
                                          _selected.remove(id);
                                        }
                                      }),
                                    ),
                                  ),
                                  DataCell(Text(textOf(product, 'plu'))),
                                  DataCell(
                                    Text(
                                      _barcode(product).isEmpty
                                          ? 'Chưa có'
                                          : _barcode(product),
                                    ),
                                  ),
                                  DataCell(
                                    Text(
                                      textOf(
                                        product,
                                        'name',
                                        textOf(product, 'product_name'),
                                      ),
                                    ),
                                  ),
                                  DataCell(Text(textOf(product, 'dispo_code'))),
                                  DataCell(
                                    Text(
                                      money(numberOf(product, 'selling_price')),
                                    ),
                                  ),
                                  DataCell(
                                    SizedBox(
                                      width: 150,
                                      height: 42,
                                      child: _barcode(product).isEmpty
                                          ? const Text('Chưa có mã')
                                          : BarcodeWidget(
                                              barcode:
                                                  _isValidEan13(
                                                    _barcode(product),
                                                  )
                                                  ? Barcode.ean13()
                                                  : Barcode.code128(),
                                              data: _barcode(product),
                                              drawText: false,
                                              width: 150,
                                              height: 42,
                                            ),
                                    ),
                                  ),
                                ],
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
