import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/format.dart';
import '../core/detail_dialog.dart';
import '../core/widgets.dart';

const _mapCenter = LatLng(10.9804, 106.6650);

String _dateString(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

double _chartMaximum(double value) {
  if (value <= 0) return 1;
  final target = value * 1.05;
  final magnitude = math
      .pow(10, (math.log(target) / math.ln10).floor())
      .toDouble();
  for (final multiple in [1.0, 2.0, 2.5, 5.0, 10.0]) {
    if (multiple * magnitude >= target) return multiple * magnitude;
  }
  return 10 * magnitude;
}

String _chartLabel(double value) {
  if (value >= 1000000000) return '${(value / 1000000000).toStringAsFixed(1)}B';
  if (value >= 1000000) return '${(value / 1000000).toStringAsFixed(1)}M';
  if (value >= 1000) return '${(value / 1000).toStringAsFixed(0)}K';
  return value.toStringAsFixed(value < 1 ? 2 : 0);
}

void _operationNotice(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

String _reportMoney(Json row, String field) =>
    row[field] == null ? '—' : money(numberOf(row, field));

String _reportNumber(Json row, String field, {String suffix = ''}) =>
    row[field] == null ? '—' : '${numberOf(row, field)}$suffix';

Widget _targetMetric(
  Json row,
  String field,
  double target, {
  bool minimum = false,
}) {
  if (row[field] == null) return const Text('—');
  final value = numberOf(row, field);
  final met = minimum ? value >= target : value <= target;
  return Text(
    minimum ? '${money(value)}/giờ' : '$value%',
    style: TextStyle(
      color: met ? const Color(0xff15803d) : const Color(0xffb91c1c),
    ),
  );
}

class SalesReportScreen extends ConsumerStatefulWidget {
  const SalesReportScreen({super.key});

  @override
  ConsumerState<SalesReportScreen> createState() => _SalesReportScreenState();
}

class _SalesReportScreenState extends ConsumerState<SalesReportScreen> {
  late DateTime _from;
  late DateTime _to;
  late DateTime _weekStart;
  late Future<List<Json>> _daily;
  late Future<Json> _weekly;
  int _tab = 0;
  List<Json> _stores = [];
  String? _importStoreId;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    _from = DateTime(today.year, today.month, today.day);
    _to = _from;
    _weekStart = _monday(_from);
    _daily = _loadDaily();
    _weekly = _loadWeekly();
    _loadStores();
  }

  DateTime _monday(DateTime date) => DateTime(
    date.year,
    date.month,
    date.day,
  ).subtract(Duration(days: date.weekday - 1));

  Future<void> _loadStores() async {
    if (ref.read(authControllerProvider).role != 'ADMIN') return;
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>('/api/admin/stores');
      if (mounted) setState(() => _stores = asJsonList(response.data));
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    }
  }

  Future<List<Json>> _loadDaily() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<List<dynamic>>(
          '/api/ms/sales-report/daily',
          queryParameters: {
            'from': _dateString(_from),
            'to': _dateString(_to),
            if (_importStoreId != null) 'store_id': _importStoreId,
          },
        );
    return asJsonList(response.data);
  }

  Future<Json> _loadWeekly() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<Json>(
          '/api/ms/sales-report/weekly',
          queryParameters: {
            'week_start': _dateString(_weekStart),
            if (_importStoreId != null) 'store_id': _importStoreId,
          },
        );
    return asJson(response.data);
  }

  void _reload() => setState(() {
    _daily = _loadDaily();
    _weekly = _loadWeekly();
  });

  Future<void> _editStaffHours(Json row) async {
    final isAdmin = ref.read(authControllerProvider).role == 'ADMIN';
    if (isAdmin && _importStoreId == null) {
      _operationNotice(context, 'Chọn cửa hàng để sửa giờ công.');
      return;
    }
    final controller = TextEditingController(
      text: textOf(row, 'staff_hours', '0'),
    );
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Giờ công · ${formatDateVn(textOf(row, 'date'))}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Giờ làm nhân viên'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || !mounted) return;
    final hours = double.tryParse(value);
    if (hours == null ||
        !hours.isFinite ||
        hours < 0 ||
        hours > 1000000 ||
        (hours * 100 - (hours * 100).round()).abs() > 0.000001) {
      _operationNotice(
        context,
        'Giờ công phải từ 0 đến 1.000.000 và tối đa 2 chữ số thập phân.',
      );
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .put<Json>(
            '/api/ms/sales-report/daily/${textOf(row, 'date')}/staff-hours',
            data: {
              'staff_hours': hours,
              if (isAdmin) 'store_id': _importStoreId,
            },
          );
      if (mounted) {
        _operationNotice(context, 'Đã lưu giờ công.');
        _reload();
      }
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectDate({required bool start}) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: start ? _from : _to,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (selected == null) return;
    setState(() {
      if (start) {
        _from = selected;
        if (_from.isAfter(_to)) _to = selected;
      } else {
        _to = selected;
        if (_to.isBefore(_from)) _from = selected;
      }
      _daily = _loadDaily();
    });
  }

  Future<void> _selectWeek() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _weekStart,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (selected == null) return;
    setState(() {
      _weekStart = _monday(selected);
      _weekly = _loadWeekly();
    });
  }

  Future<void> _importReport() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xlsx', 'csv'],
      withData: true,
    );
    if (!mounted) return;
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.single;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      _operationNotice(context, 'Không đọc được nội dung tệp.');
      return;
    }
    final role = ref.read(authControllerProvider).role;
    if (role == 'ADMIN' && _importStoreId == null) {
      _operationNotice(context, 'Chọn cửa hàng trước khi nhập báo cáo.');
      return;
    }
    setState(() => _busy = true);
    try {
      final form = FormData.fromMap({
        'file': MultipartFile.fromBytes(bytes, filename: file.name),
        if (role == 'ADMIN') 'store_id': _importStoreId,
      });
      final response = await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/ms/sales-report/import',
            data: form,
            options: Options(contentType: 'multipart/form-data'),
          );
      if (mounted) {
        _operationNotice(
          context,
          'Đã nhập ${numberOf(asJson(response.data), 'imported_rows').toInt()} dòng.',
        );
        _reload();
      }
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportReport() async {
    setState(() => _busy = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<int>>(
            '/api/ms/sales-report/export',
            queryParameters: {
              'from': _dateString(_from),
              'to': _dateString(_to),
              'week_start': _dateString(_weekStart),
              if (_importStoreId != null) 'store_id': _importStoreId,
            },
            options: Options(responseType: ResponseType.bytes),
          );
      final bytes = Uint8List.fromList(response.data ?? const <int>[]);
      await FileSaver.instance.saveFile(
        name: 'maxidi-sales-report-${_dateString(_from)}-${_dateString(_to)}',
        bytes: bytes,
        ext: 'xlsx',
        mimeType: MimeType.microsoftExcel,
      );
      if (mounted) _operationNotice(context, 'Đã xuất báo cáo Excel.');
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeading(
          title: 'Báo cáo bán hàng',
          subtitle:
              'Doanh thu, hủy hàng, giảm giá và hiệu suất theo ngày/tuần.',
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ChoiceChip(
              label: const Text('Theo ngày'),
              selected: _tab == 0,
              onSelected: (_) => setState(() => _tab = 0),
            ),
            ChoiceChip(
              label: const Text('Theo tuần'),
              selected: _tab == 1,
              onSelected: (_) => setState(() => _tab = 1),
            ),
            if (ref.watch(authControllerProvider).role == 'ADMIN' &&
                _stores.isNotEmpty)
              SizedBox(
                width: 240,
                child: DropdownButtonFormField<String>(
                  initialValue: _importStoreId,
                  decoration: const InputDecoration(
                    labelText: 'Cửa hàng báo cáo / nhập liệu',
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: null,
                      child: Text('Toàn chuỗi'),
                    ),
                    for (final store in _stores)
                      DropdownMenuItem(
                        value: textOf(store, 'id'),
                        child: Text(
                          '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                        ),
                      ),
                  ],
                  onChanged: (value) => setState(() {
                    _importStoreId = value;
                    _daily = _loadDaily();
                    _weekly = _loadWeekly();
                  }),
                ),
              ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _importReport,
              icon: const Icon(Icons.upload_file_outlined),
              label: const Text('Nhập Excel/CSV'),
            ),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _exportReport,
              icon: const Icon(Icons.download_outlined),
              label: const Text('Xuất .xlsx'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(child: _tab == 0 ? _dailyView() : _weeklyView()),
      ],
    ),
  );

  Widget _dailyView() => Column(
    children: [
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => _selectDate(start: true),
            icon: const Icon(Icons.calendar_today_outlined),
            label: Text('Từ ${formatDateVn(_dateString(_from))}'),
          ),
          OutlinedButton.icon(
            onPressed: () => _selectDate(start: false),
            icon: const Icon(Icons.event_outlined),
            label: Text('Đến ${formatDateVn(_dateString(_to))}'),
          ),
          IconButton(
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
            tooltip: 'Làm mới',
          ),
        ],
      ),
      const SizedBox(height: 10),
      Expanded(
        child: FutureBuilder<List<Json>>(
          future: _daily,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text(apiError(snapshot.error!)));
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final rows = snapshot.data!;
            if (rows.isEmpty) {
              return const Center(
                child: Text('Không có dữ liệu trong khoảng ngày này.'),
              );
            }
            final maxSales = rows.fold<double>(
              0,
              (maxValue, row) => maxValue > numberOf(row, 'total_sales')
                  ? maxValue
                  : numberOf(row, 'total_sales'),
            );
            final chartMax = _chartMaximum(maxSales);
            return ListView(
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'Mục tiêu: Hủy ≤ 0,80% · Giảm giá ≤ 0,80% · Tổng chi phí ≤ 1,60% · '
                    'Productivity ≥ 1.100.000 đ/giờ · Kiểm kê Fresh 1,75% / Ambient 0,35%',
                  ),
                ),
                SizedBox(
                  height: 210,
                  child: BarChart(
                    BarChartData(
                      maxY: chartMax,
                      barGroups: [
                        for (var index = 0; index < rows.length; index++)
                          if (rows[index]['total_sales'] != null)
                            BarChartGroupData(
                              x: index,
                              barRods: [
                                BarChartRodData(
                                  toY: numberOf(rows[index], 'total_sales'),
                                  color: const Color(0xff0f2942),
                                  width: 12,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ],
                            ),
                      ],
                      titlesData: FlTitlesData(
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 64,
                            interval: chartMax / 5,
                            getTitlesWidget: (value, meta) => SideTitleWidget(
                              meta: meta,
                              child: Text(
                                _chartLabel(value),
                                style: const TextStyle(fontSize: 10),
                              ),
                            ),
                          ),
                        ),
                        rightTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false),
                        ),
                        topTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false),
                        ),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            getTitlesWidget: (value, meta) {
                              final index = value.toInt();
                              if (index < 0 || index >= rows.length) {
                                return const SizedBox.shrink();
                              }
                              return SideTitleWidget(
                                meta: meta,
                                child: Text(
                                  formatDateVn(textOf(rows[index], 'date')),
                                  style: const TextStyle(fontSize: 9),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      gridData: const FlGridData(
                        show: true,
                        drawVerticalLine: false,
                      ),
                      borderData: FlBorderData(show: false),
                    ),
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: const [
                      DataColumn(label: Text('Date')),
                      DataColumn(label: Text('Revenue')),
                      DataColumn(label: Text('Transaction')),
                      DataColumn(label: Text('Average bill')),
                      DataColumn(label: Text('Hủy')),
                      DataColumn(label: Text('% Disposal')),
                      DataColumn(label: Text('Hủy đầu vào')),
                      DataColumn(label: Text('Giảm giá')),
                      DataColumn(label: Text('% Discount')),
                      DataColumn(label: Text('Total chi phí')),
                      DataColumn(label: Text('% Total chi phí')),
                      DataColumn(label: Text('Productivity')),
                      DataColumn(label: Text('Số giờ công')),
                    ],
                    rows: [
                      for (final row in rows)
                        DataRow(
                          cells: [
                            DataCell(Text(formatDateVn(textOf(row, 'date')))),
                            DataCell(Text(_reportMoney(row, 'total_sales'))),
                            DataCell(
                              Text(
                                row['customer_count'] == null
                                    ? '—'
                                    : numberOf(
                                        row,
                                        'customer_count',
                                      ).toInt().toString(),
                              ),
                            ),
                            DataCell(
                              Text(_reportMoney(row, 'avg_basket_value')),
                            ),
                            DataCell(
                              Text(_reportMoney(row, 'write_off_amount')),
                            ),
                            DataCell(_targetMetric(row, 'write_off_pct', .8)),
                            DataCell(
                              Text(_reportMoney(row, 'input_disposal_amount')),
                            ),
                            DataCell(
                              Text(_reportMoney(row, 'discount_amount')),
                            ),
                            DataCell(_targetMetric(row, 'discount_pct', .8)),
                            DataCell(
                              Text(_reportMoney(row, 'total_cost_amount')),
                            ),
                            DataCell(_targetMetric(row, 'total_cost_pct', 1.6)),
                            DataCell(
                              _targetMetric(
                                row,
                                'productivity',
                                1100000,
                                minimum: true,
                              ),
                            ),
                            DataCell(
                              TextButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => _editStaffHours(row),
                                icon: const Icon(Icons.edit_outlined, size: 16),
                                label: Text(_reportNumber(row, 'staff_hours')),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ],
  );

  Widget _weeklyView() => Column(
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: _selectWeek,
          icon: const Icon(Icons.calendar_view_week_outlined),
          label: Text(
            'Tuần bắt đầu ${formatDateVn(_dateString(_weekStart))} (Thứ Hai)',
          ),
        ),
      ),
      Expanded(
        child: FutureBuilder<Json>(
          future: _weekly,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text(apiError(snapshot.error!)));
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final report = snapshot.data!;
            final days = asJsonList(report['days']);
            final products = asJsonList(report['product_order_ratios']);
            final current = asJson(report['current_week']);
            final previous = asJson(report['last_week']);
            final maxSales = days.fold<double>(
              0,
              (maxValue, row) => maxValue > numberOf(row, 'total_sales')
                  ? maxValue
                  : numberOf(row, 'total_sales'),
            );
            return ListView(
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _metricCard(
                      'Tuần này',
                      _reportMoney(current, 'total_sales'),
                    ),
                    _metricCard(
                      'Tuần trước',
                      _reportMoney(previous, 'total_sales'),
                    ),
                    _metricCard(
                      'Hóa đơn',
                      '${current['customer_count'] ?? '—'} / ${previous['customer_count'] ?? '—'}',
                    ),
                    _metricCard(
                      'Số lượng bán',
                      '${numberOf(current, 'items_sold_count').toInt()} / ${numberOf(previous, 'items_sold_count').toInt()}',
                    ),
                  ],
                ),
                SizedBox(
                  height: 220,
                  child: BarChart(
                    BarChartData(
                      maxY: _chartMaximum(maxSales),
                      barGroups: [
                        for (var index = 0; index < days.length; index++)
                          if (days[index]['total_sales'] != null ||
                              days[index]['last_week_sales'] != null)
                            BarChartGroupData(
                              x: index,
                              barRods: [
                                if (days[index]['total_sales'] != null)
                                  BarChartRodData(
                                    toY: numberOf(days[index], 'total_sales'),
                                    color: const Color(0xff0f2942),
                                    width: 12,
                                  ),
                                if (days[index]['last_week_sales'] != null)
                                  BarChartRodData(
                                    toY: numberOf(
                                      days[index],
                                      'last_week_sales',
                                    ),
                                    color: const Color(0xffcbd5e1),
                                    width: 12,
                                  ),
                              ],
                            ),
                      ],
                      titlesData: FlTitlesData(
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 64,
                            interval: _chartMaximum(maxSales) / 5,
                            getTitlesWidget: (value, meta) => SideTitleWidget(
                              meta: meta,
                              child: Text(
                                _chartLabel(value),
                                style: const TextStyle(fontSize: 10),
                              ),
                            ),
                          ),
                        ),
                        rightTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false),
                        ),
                        topTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: false),
                        ),
                        bottomTitles: const AxisTitles(
                          sideTitles: SideTitles(showTitles: true),
                        ),
                      ),
                      gridData: const FlGridData(
                        show: true,
                        drawVerticalLine: false,
                      ),
                      borderData: FlBorderData(show: false),
                    ),
                  ),
                ),
                const Text(
                  'Theo ngày · tuần này so với cùng thứ tuần trước',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowHeight: 40,
                    dataRowMinHeight: 38,
                    dataRowMaxHeight: 44,
                    columns: const [
                      DataColumn(label: Text('Ngày')),
                      DataColumn(label: Text('Tuần này'), numeric: true),
                      DataColumn(label: Text('Tuần trước'), numeric: true),
                      DataColumn(label: Text('WoW %')),
                      DataColumn(label: Text('Doanh thu ròng'), numeric: true),
                      DataColumn(label: Text('Hủy / %'), numeric: true),
                      DataColumn(label: Text('Giảm giá / %'), numeric: true),
                      DataColumn(label: Text('Hóa đơn'), numeric: true),
                      DataColumn(label: Text('SL bán'), numeric: true),
                    ],
                    rows: [
                      for (final day in days)
                        DataRow(
                          cells: [
                            DataCell(Text(formatDateVn(textOf(day, 'date')))),
                            DataCell(Text(_reportMoney(day, 'total_sales'))),
                            DataCell(
                              Text(_reportMoney(day, 'last_week_sales')),
                            ),
                            DataCell(
                              Text(
                                day['wow_pct'] == null
                                    ? '—'
                                    : '${numberOf(day, 'wow_pct')}%',
                              ),
                            ),
                            DataCell(Text(_reportMoney(day, 'net_revenue'))),
                            DataCell(
                              Text(
                                '${_reportMoney(day, 'write_off_amount')} / ${_reportNumber(day, 'write_off_pct', suffix: '%')}',
                              ),
                            ),
                            DataCell(
                              Text(
                                '${_reportMoney(day, 'discount_amount')} / ${_reportNumber(day, 'discount_pct', suffix: '%')}',
                              ),
                            ),
                            DataCell(
                              Text(
                                day['customer_count'] == null
                                    ? '—'
                                    : numberOf(
                                        day,
                                        'customer_count',
                                      ).toInt().toString(),
                              ),
                            ),
                            DataCell(
                              Text(
                                numberOf(day, 'items_sold_count').toString(),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Tỷ lệ bán và đề xuất nhập hàng',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: const [
                      DataColumn(label: Text('Cửa hàng')),
                      DataColumn(label: Text('PLU / sản phẩm')),
                      DataColumn(label: Text('TB/ngày')),
                      DataColumn(label: Text('Tuần trước')),
                      DataColumn(label: Text('WoW %')),
                      DataColumn(label: Text('Tỷ lệ đặt')),
                      DataColumn(label: Text('SL nhập')),
                    ],
                    rows: [
                      for (final row in products)
                        DataRow(
                          cells: [
                            DataCell(
                              Text(
                                '${textOf(row, 'store_code')} · ${textOf(row, 'store_name')}',
                              ),
                            ),
                            DataCell(
                              Text(
                                '${textOf(row, 'plu')} · ${textOf(row, 'name')}',
                              ),
                            ),
                            DataCell(
                              Text(
                                '${numberOf(row, 'avg_daily_qty').toStringAsFixed(2)} ${textOf(row, 'uom')}',
                              ),
                            ),
                            DataCell(
                              Text(
                                numberOf(
                                  row,
                                  'last_week_avg_daily_qty',
                                ).toStringAsFixed(2),
                              ),
                            ),
                            DataCell(
                              Text(
                                row['wow_pct'] == null
                                    ? '—'
                                    : '${numberOf(row, 'wow_pct')}%',
                              ),
                            ),
                            DataCell(
                              Text(
                                row['suggested_order_ratio'] == null
                                    ? '—'
                                    : numberOf(
                                        row,
                                        'suggested_order_ratio',
                                      ).toStringAsFixed(2),
                              ),
                            ),
                            DataCell(
                              Text(
                                '${numberOf(row, 'suggested_uom').toInt()} ${textOf(row, 'uom')}',
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ],
  );

  Widget _metricCard(String title, String value) => SizedBox(
    width: 210,
    child: Card(
      child: ListTile(
        title: Text(title),
        subtitle: Text(
          value,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
    ),
  );
}

class StoresMapScreen extends ConsumerStatefulWidget {
  const StoresMapScreen({super.key});

  @override
  ConsumerState<StoresMapScreen> createState() => _StoresMapScreenState();
}

class _StoresMapScreenState extends ConsumerState<StoresMapScreen> {
  final _plu = TextEditingController();
  final _mapSearch = TextEditingController();
  final _transferSearch = TextEditingController();
  Timer? _transferDebounce;
  DateTime? _transferFrom;
  DateTime? _transferTo;
  String? _transferFromStore;
  String? _transferToStore;
  String? _transferStatus;
  int _transferPage = 1;
  int _transferRequest = 0;
  bool _transfersLoading = false;
  String? _transfersError;
  final _mapController = MapController();
  List<Json> _stores = [];
  List<Json> _transfers = [];
  List<Json> _sourceProducts = [];
  Json? _selected;
  String? _sourceStoreId;
  int _tab = 0;
  double _mapZoom = 13;
  String _mapFilter = 'ALL';
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    final sourceStoreId = textOf(
      ref.read(authControllerProvider).user ?? {},
      'store_id',
    );
    _sourceStoreId = sourceStoreId.isEmpty ? null : sourceStoreId;
    _loadStores();
    _loadSourceProducts();
  }

  @override
  void dispose() {
    _plu.dispose();
    _mapSearch.dispose();
    _transferSearch.dispose();
    _transferDebounce?.cancel();
    _mapController.dispose();
    super.dispose();
  }

  List<List<Json>> _clusterStores(List<Json> stores) {
    final groups = <List<Json>>[];
    math.Point<double> point(Json store) {
      final latitude =
          numberOf(store, 'latitude').clamp(-85.0, 85.0) * math.pi / 180;
      final x = (numberOf(store, 'longitude') + 180) / 360;
      final y =
          (1 -
              math.log(math.tan(latitude) + 1 / math.cos(latitude)) / math.pi) /
          2;
      final scale = 256 * math.pow(2, _mapZoom);
      return math.Point(x * scale, y * scale);
    }

    for (final store in stores.where(
      (row) => row['latitude'] != null && row['longitude'] != null,
    )) {
      final position = point(store);
      final group = groups.where(
        (candidate) => point(candidate.first).distanceTo(position) < 58,
      );
      if (group.isEmpty) {
        groups.add([store]);
      } else {
        group.first.add(store);
      }
    }
    return groups;
  }

  void _selectMapStore(Json store, bool compact) {
    setState(() => _selected = store);
    if (compact) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (context) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .55,
            child: _storeDetails(store),
          ),
        ),
      );
    }
  }

  void _openMapGroup(List<Json> group, bool compact) {
    if (group.length == 1) {
      _selectMapStore(group.first, compact);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text('${group.length} cửa hàng gần nhau')),
            for (final store in group)
              ListTile(
                title: Text(
                  '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                ),
                subtitle: Text(textOf(store, 'address')),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _selectMapStore(store, compact);
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _loadStores() async {
    setState(() => _loading = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/stores/map',
            queryParameters: {
              if (_plu.text.trim().isNotEmpty) 'plu': _plu.text.trim(),
              if (_sourceStoreId != null && _sourceStoreId!.isNotEmpty)
                'from_store_id': _sourceStoreId,
            },
          );
      if (mounted) setState(() => _stores = asJsonList(response.data));
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadTransfers() async {
    final requestId = ++_transferRequest;
    setState(() {
      _transfersLoading = true;
      _transfersError = null;
    });
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/transfers',
            queryParameters: {
              if (_transferSearch.text.trim().isNotEmpty)
                'q': _transferSearch.text.trim(),
              if (_transferFrom != null)
                'from_date': _dateString(_transferFrom!),
              if (_transferTo != null) 'to_date': _dateString(_transferTo!),
              if (_transferFromStore != null)
                'from_store_id': _transferFromStore,
              if (_transferToStore != null) 'to_store_id': _transferToStore,
              if (_transferStatus != null) 'status': _transferStatus,
              'page': _transferPage,
              'limit': 50,
            },
          );
      if (mounted && requestId == _transferRequest) {
        setState(() => _transfers = asJsonList(response.data));
      }
    } on DioException catch (error) {
      if (mounted && requestId == _transferRequest) {
        setState(() => _transfersError = apiError(error));
      }
    } finally {
      if (mounted && requestId == _transferRequest) {
        setState(() => _transfersLoading = false);
      }
    }
  }

  void _filterTransfers() {
    setState(() => _transferPage = 1);
    _loadTransfers();
  }

  Future<void> _pickTransferDate(bool from) async {
    final today = DateTime.now().toUtc().add(const Duration(hours: 7));
    final selected = await showDatePicker(
      context: context,
      initialDate: (from ? _transferFrom : _transferTo) ?? today,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (selected == null || !mounted) return;
    setState(() {
      if (from) {
        _transferFrom = selected;
        if (_transferTo != null && _transferTo!.isBefore(selected)) {
          _transferTo = selected;
        }
      } else {
        _transferTo = selected;
        if (_transferFrom != null && _transferFrom!.isAfter(selected)) {
          _transferFrom = selected;
        }
      }
    });
    _filterTransfers();
  }

  void _quickTransferDates(int days) {
    final now = DateTime.now().toUtc().add(const Duration(hours: 7));
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      _transferTo = today;
      _transferFrom = days == 0
          ? DateTime(today.year, today.month)
          : today.subtract(Duration(days: days - 1));
    });
    _filterTransfers();
  }

  Future<void> _selectSource(String? value) async {
    setState(() {
      _sourceStoreId = value;
      _selected = null;
    });
    await Future.wait([_loadStores(), _loadSourceProducts()]);
  }

  Future<void> _loadSourceProducts() async {
    final sourceId = _sourceStoreId;
    if (sourceId == null || sourceId.isEmpty) {
      if (mounted) setState(() => _sourceProducts = []);
      return;
    }
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>('/api/stores/$sourceId/inventory');
      if (mounted && sourceId == _sourceStoreId) {
        setState(() => _sourceProducts = asJsonList(response.data));
      }
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    }
  }

  Future<void> _createTransfer(Json destination) async {
    final sourceId = _sourceStoreId;
    if (sourceId == null ||
        sourceId.isEmpty ||
        sourceId == textOf(destination, 'id')) {
      _operationNotice(context, 'Chọn cửa hàng gửi khác cửa hàng nhận.');
      return;
    }
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>('/api/stores/$sourceId/inventory');
      final inventory = asJsonList(response.data);
      if (!mounted) return;
      if (inventory.isEmpty) {
        _operationNotice(context, 'Không có tồn kho khả dụng để chuyển.');
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => _TransferDialog(
          destination: destination,
          sourceStoreId: sourceId,
          inventory: inventory,
          preferredPlu: _plu.text.trim(),
          onCreated: () async {
            await _loadTransfers();
            await _loadStores();
          },
        ),
      );
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    }
  }

  Future<void> _advanceTransfer(Json transfer, String status) async {
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .patch<Json>(
            '/api/transfers/${textOf(transfer, 'id')}/status',
            data: {'status': status},
          );
      await _loadTransfers();
      await _loadStores();
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    }
  }

  Future<void> _editMapStore(Json store) async {
    final name = TextEditingController(text: textOf(store, 'store_name'));
    final address = TextEditingController(text: textOf(store, 'address'));
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sửa cửa hàng'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: 'Tên cửa hàng'),
            ),
            TextField(
              controller: address,
              decoration: const InputDecoration(labelText: 'Địa chỉ'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
    if (saved == true && mounted) {
      try {
        await ref
            .read(apiClientProvider)
            .dio
            .patch<Json>(
              '/api/stores/${textOf(store, 'id')}',
              data: {
                'store_name': name.text.trim(),
                'address': address.text.trim(),
              },
            );
        if (mounted) setState(() => _selected = null);
        await _loadStores();
        if (mounted) _operationNotice(context, 'Đã cập nhật cửa hàng.');
      } on DioException catch (error) {
        if (mounted) _operationNotice(context, apiError(error));
      }
    }
    name.dispose();
    address.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeading(
          title: 'Bản đồ cửa hàng',
          subtitle: 'Tìm điểm thiếu hàng và điều phối chuyển kho nội bộ.',
        ),
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('Bản đồ'),
              selected: _tab == 0,
              onSelected: (_) => setState(() => _tab = 0),
            ),
            ChoiceChip(
              label: const Text('Điều chuyển'),
              selected: _tab == 1,
              onSelected: (_) {
                setState(() => _tab = 1);
                _loadTransfers();
              },
            ),
            if (ref.watch(authControllerProvider).role == 'ADMIN')
              SizedBox(
                width: 260,
                child: DropdownButtonFormField<String>(
                  initialValue: _sourceStoreId,
                  decoration: const InputDecoration(labelText: 'Cửa hàng gửi'),
                  items: [
                    for (final store in _stores)
                      DropdownMenuItem(
                        value: textOf(store, 'id'),
                        child: Text(
                          '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                        ),
                      ),
                  ],
                  onChanged: _selectSource,
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(child: _tab == 0 ? _mapView() : _transfersView()),
      ],
    ),
  );

  Widget _mapView() => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 850;
      final query = normalizeVietnamese(_mapSearch.text.trim());
      final visible =
          _stores.where((store) {
            final searchable = normalizeVietnamese(
              '${textOf(store, 'store_code')} ${textOf(store, 'store_name')} ${textOf(store, 'address')}',
            );
            if (query.isNotEmpty && !searchable.contains(query)) return false;
            if (_mapFilter == 'LOW' && store['is_alert_red'] != true) {
              return false;
            }
            if (_mapFilter == 'DC' && store['is_warehouse'] != true) {
              return false;
            }
            if (_mapFilter == 'NEAR' &&
                (store['plu_short'] != true ||
                    store['distance_km'] == null ||
                    store['is_warehouse'] == true ||
                    textOf(store, 'id') == _sourceStoreId)) {
              return false;
            }
            return true;
          }).toList()..sort(
            (a, b) => numberOf(
              a,
              'distance_km',
              double.infinity,
            ).compareTo(numberOf(b, 'distance_km', double.infinity)),
          );
      return Stack(
        children: [
          Positioned.fill(
            child: FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: _mapCenter,
                initialZoom: 13,
                onPositionChanged: (camera, _) {
                  if ((camera.zoom - _mapZoom).abs() >= 0.1) {
                    setState(() => _mapZoom = camera.zoom);
                  }
                },
              ),
              children: [
                TileLayer(
                  urlTemplate:
                      'https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}',
                  userAgentPackageName: 'com.maxidi.smartstore',
                ),
                MarkerLayer(
                  markers: [
                    for (final group in _clusterStores(visible))
                      Marker(
                        point: LatLng(
                          group
                                  .map((store) => numberOf(store, 'latitude'))
                                  .reduce((a, b) => a + b) /
                              group.length,
                          group
                                  .map((store) => numberOf(store, 'longitude'))
                                  .reduce((a, b) => a + b) /
                              group.length,
                        ),
                        width: 58,
                        height: 36,
                        child: Tooltip(
                          message: group.length == 1
                              ? '${textOf(group.first, 'store_code')} · ${textOf(group.first, 'store_name')}'
                              : '${group.length} cửa hàng',
                          child: GestureDetector(
                            onTap: () => _openMapGroup(group, compact),
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      group.any(
                                        (store) =>
                                            textOf(_selected ?? {}, 'id') ==
                                            textOf(store, 'id'),
                                      )
                                      ? const Color(0xffdb2777)
                                      : group.length > 1
                                      ? const Color(0xff0369a1)
                                      : group.first['is_warehouse'] == true
                                      ? const Color(0xff0f2942)
                                      : group.first['is_alert_red'] == true
                                      ? const Color(0xffb91c1c)
                                      : const Color(0xff0284c7),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 1,
                                  ),
                                ),
                                child: Text(
                                  group.length > 1
                                      ? '${group.length}'
                                      : group.first['is_warehouse'] == true
                                      ? 'DC'
                                      : textOf(group.first, 'store_code'),
                                  maxLines: 1,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          Positioned(
            top: 8,
            left: 8,
            right: compact ? 8 : null,
            width: compact ? null : 380,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Material(
                  elevation: 3,
                  borderRadius: BorderRadius.circular(24),
                  child: TextField(
                    controller: _mapSearch,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      hintText: 'Tìm mã, tên hoặc địa chỉ cửa hàng',
                      prefixIcon: Icon(Icons.search),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                SizedBox(
                  height: 48,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final option in const <(String, String)>[
                          ('ALL', 'Tất cả'),
                          ('LOW', 'Báo đỏ sắp hết'),
                          ('DC', 'Kho DC'),
                          ('NEAR', 'Gần nhất nhận chuyển hàng'),
                        ])
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text(option.$2),
                              selected: _mapFilter == option.$1,
                              onSelected: (_) =>
                                  setState(() => _mapFilter = option.$1),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Material(
                  elevation: 2,
                  borderRadius: BorderRadius.circular(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: MaxidiSmartSearchBar(
                          controller: _plu,
                          items: _sourceProducts,
                          hintText: 'Chọn sản phẩm cần điều chuyển',
                          showDetailedSearch: false,
                          onSelected: (product) {
                            _plu.text = textOf(product, 'plu');
                            setState(() => _mapFilter = 'NEAR');
                            _loadStores();
                          },
                          onSubmitted: (_) => _loadStores(),
                        ),
                      ),
                      if (_mapFilter == 'NEAR') _nearbyButton(visible),
                      if (_loading)
                        const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        IconButton(
                          onPressed: _loadStores,
                          icon: const Icon(Icons.search),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (!compact && _selected != null)
            Positioned(
              left: 8,
              top: _mapFilter == 'NEAR' ? 210 : 165,
              bottom: 8,
              width: 380,
              child: _storeDetails(_selected!),
            ),
          const Positioned(
            bottom: 4,
            left: 8,
            child: Material(
              color: Colors.white,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Text(
                  'Tiles © Esri — Esri, HERE, Garmin, OpenStreetMap contributors',
                  style: TextStyle(fontSize: 10),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 12,
            right: 12,
            child: Card(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Phóng to',
                    onPressed: () => _mapController.move(
                      _mapController.camera.center,
                      _mapController.camera.zoom + 1,
                    ),
                    icon: const Icon(Icons.add),
                  ),
                  IconButton(
                    tooltip: 'Thu nhỏ',
                    onPressed: () => _mapController.move(
                      _mapController.camera.center,
                      _mapController.camera.zoom - 1,
                    ),
                    icon: const Icon(Icons.remove),
                  ),
                  IconButton(
                    tooltip: 'Về Thủ Dầu Một',
                    onPressed: () => _mapController.move(_mapCenter, 13),
                    icon: const Icon(Icons.my_location),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _nearbyButton(List<Json> visible) => FilledButton.tonalIcon(
    onPressed: () => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .6,
          child: visible.isEmpty
              ? const Center(
                  child: Text('Không có cửa hàng thiếu hàng gần đây.'),
                )
              : ListView(
                  children: [
                    for (final store in visible)
                      ListTile(
                        title: Text(
                          '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                        ),
                        subtitle: Text(
                          '${numberOf(store, 'distance_km').toStringAsFixed(2)} km · Tồn ${numberOf(store, 'plu_stock_qty')}',
                        ),
                        trailing: const Icon(Icons.swap_horiz),
                        onTap: () {
                          Navigator.pop(context);
                          setState(() => _selected = store);
                          _createTransfer(store);
                        },
                      ),
                  ],
                ),
        ),
      ),
    ),
    icon: const Icon(Icons.near_me_outlined),
    label: Text('Cửa hàng gần nhất (${visible.length})'),
  );

  Widget _storeDetails(Json store) {
    final shortages = store['top_shortage_plus'] is List
        ? asJsonList(store['top_shortage_plus'])
        : <Json>[];
    final isSource = textOf(store, 'id') == _sourceStoreId;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            Text(textOf(store, 'address', 'Chưa có địa chỉ')),
            Text(
              'Thiếu ${numberOf(store, 'low_stock_count').toInt()} mã hàng${store['distance_km'] == null ? '' : ' · ${numberOf(store, 'distance_km').toStringAsFixed(2)} km'}',
            ),
            if (store['latest_sales'] != null)
              Text(
                'Doanh thu ròng ${formatDateVn(textOf(store, 'latest_sales_date'))}: ${money(numberOf(store, 'latest_sales'))}',
              ),
            const Divider(),
            Expanded(
              child: shortages.isEmpty
                  ? const Center(
                      child: Text('Không có mặt hàng dưới mức tồn tối thiểu.'),
                    )
                  : ListView(
                      children: [
                        for (final item in shortages)
                          ListTile(
                            dense: true,
                            title: Text(
                              '${textOf(item, 'plu')} · ${textOf(item, 'name')}',
                            ),
                            subtitle: Text(
                              'Còn ${numberOf(item, 'current_qty')} / tối thiểu ${numberOf(item, 'min_qty')}',
                            ),
                          ),
                      ],
                    ),
            ),
            if (!isSource && _sourceStoreId != null)
              FilledButton.icon(
                onPressed: () => _createTransfer(store),
                icon: const Icon(Icons.swap_horiz),
                label: const Text('Tạo điều chuyển đến đây'),
              ),
            if (ref.watch(authControllerProvider).role == 'ADMIN')
              TextButton.icon(
                onPressed: () => _editMapStore(store),
                icon: const Icon(Icons.edit_outlined),
                label: const Text('Sửa cửa hàng'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _transfersView() => Column(
    children: [
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 260),
        child: SingleChildScrollView(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 260,
                child: TextField(
                  controller: _transferSearch,
                  decoration: const InputDecoration(
                    labelText: 'Tìm mã phiếu, cửa hàng, hàng hóa',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (_) {
                    _transferDebounce?.cancel();
                    _transferDebounce = Timer(
                      const Duration(milliseconds: 350),
                      _filterTransfers,
                    );
                  },
                ),
              ),
              OutlinedButton(
                onPressed: () => _pickTransferDate(true),
                child: Text(
                  'Từ ngày: ${_transferFrom == null ? 'Tất cả' : formatDateVn(_dateString(_transferFrom!))}',
                ),
              ),
              OutlinedButton(
                onPressed: () => _pickTransferDate(false),
                child: Text(
                  'Đến ngày: ${_transferTo == null ? 'Tất cả' : formatDateVn(_dateString(_transferTo!))}',
                ),
              ),
              for (final option in [
                (1, 'Hôm nay'),
                (7, '7 ngày'),
                (0, 'Tháng này'),
              ])
                TextButton(
                  onPressed: () => _quickTransferDates(option.$1),
                  child: Text(option.$2),
                ),
              SizedBox(
                width: 150,
                child: DropdownButtonFormField<String>(
                  initialValue: _transferStatus,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Trạng thái'),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('Tất cả')),
                    for (final status in [
                      'DRAFT',
                      'PENDING',
                      'POSTED',
                      'CANCELLED',
                      'APPROVED',
                      'IN_TRANSIT',
                      'RECEIVED',
                    ])
                      DropdownMenuItem(value: status, child: Text(status)),
                  ],
                  onChanged: (value) {
                    setState(() => _transferStatus = value);
                    _filterTransfers();
                  },
                ),
              ),
              for (final sender in [true, false])
                SizedBox(
                  width: 200,
                  child: DropdownButtonFormField<String>(
                    initialValue: sender
                        ? _transferFromStore
                        : _transferToStore,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: sender ? 'Cửa hàng gửi' : 'Cửa hàng nhận',
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: null,
                        child: Text('Tất cả'),
                      ),
                      for (final store in _stores.where(
                        (s) => s['is_warehouse'] != true,
                      ))
                        DropdownMenuItem(
                          value: textOf(store, 'id'),
                          child: Text(
                            '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      setState(() {
                        if (sender) {
                          _transferFromStore = value;
                        } else {
                          _transferToStore = value;
                        }
                      });
                      _filterTransfers();
                    },
                  ),
                ),
              TextButton(
                onPressed: () {
                  _transferDebounce?.cancel();
                  setState(() {
                    _transferSearch.clear();
                    _transferFrom = null;
                    _transferTo = null;
                    _transferStatus = null;
                    _transferFromStore = null;
                    _transferToStore = null;
                  });
                  _filterTransfers();
                },
                child: const Text('Xóa lọc'),
              ),
              IconButton(
                tooltip: 'Làm mới',
                onPressed: _loadTransfers,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
      ),
      Expanded(
        child: _transfersLoading
            ? const Center(child: CircularProgressIndicator())
            : _transfersError != null
            ? LoadError(message: _transfersError!, onRetry: _loadTransfers)
            : _transfers.isEmpty
            ? const Center(child: Text('Không có phiếu điều chuyển phù hợp.'))
            : ListView(
                children: [
                  for (final transfer in _transfers)
                    Card(
                      child: ListTile(
                        title: Text(textOf(transfer, 'doc_no')),
                        subtitle: Text(
                          '${textOf(transfer, 'from_store_code')} → ${textOf(transfer, 'to_store_code')} · '
                          '${formatDateVn(textOf(transfer, 'posting_date', textOf(transfer, 'created_at')))} · '
                          '${moneyOrDash(transfer, 'total_amount')} · ${asJsonList(transfer['items']).length} dòng',
                        ),
                        trailing: StatusBadge(textOf(transfer, 'status')),
                        onTap: () => _showTransferDetails(transfer),
                      ),
                    ),
                ],
              ),
      ),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: _transferPage > 1 && !_transfersLoading
                ? () {
                    setState(() => _transferPage--);
                    _loadTransfers();
                  }
                : null,
            child: const Text('Trang trước'),
          ),
          Text('Trang $_transferPage'),
          TextButton(
            onPressed: _transfers.length == 50 && !_transfersLoading
                ? () {
                    setState(() => _transferPage++);
                    _loadTransfers();
                  }
                : null,
            child: const Text('Trang sau'),
          ),
        ],
      ),
    ],
  );

  void _showTransferDetails(Json transfer) {
    showDialog<void>(
      context: context,
      builder: (context) => DetailDialog(
        title: 'Phiếu ${textOf(transfer, 'doc_no')}',
        status: textOf(transfer, 'status'),
        metadata: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${textOf(transfer, 'from_store_code')} · ${textOf(transfer, 'from_store_name')} → ${textOf(transfer, 'to_store_code')} · ${textOf(transfer, 'to_store_name')}',
            ),
            Text(
              'Ngày: ${formatDateVn(textOf(transfer, 'posting_date', textOf(transfer, 'created_at')))}',
            ),
            Text(textOf(transfer, 'reason')),
            if (textOf(transfer, 'remarks').isNotEmpty)
              Text(textOf(transfer, 'remarks')),
            Text('Tổng: ${moneyOrDash(transfer, 'total_amount')}'),
          ],
        ),
        children: [
          for (final item in asJsonList(transfer['items']))
            ListTile(
              title: Text(
                '${textOf(item, 'plu')} · ${textOf(item, 'product_name_snapshot', textOf(item, 'product_name'))}',
              ),
              subtitle: Text(textOf(item, 'note')),
              trailing: Text(
                '${numberOf(item, 'qty')} · ${moneyOrDash(item, 'line_total')}',
                textAlign: TextAlign.right,
              ),
            ),
          _transferAction(transfer, context),
        ],
      ),
    );
  }

  Widget _transferAction(Json transfer, BuildContext dialogContext) {
    final role = ref.read(authControllerProvider).role;
    final ownStore = _sourceStoreId ?? '';
    final status = textOf(transfer, 'status');
    String? next;
    String label = '';
    if (status == 'PENDING' &&
        (role == 'ADMIN' || ownStore == textOf(transfer, 'from_store_id'))) {
      next = 'APPROVED';
      label = 'Duyệt';
    } else if (status == 'APPROVED' &&
        (role == 'ADMIN' || ownStore == textOf(transfer, 'from_store_id'))) {
      next = 'IN_TRANSIT';
      label = 'Bắt đầu vận chuyển';
    } else if (status == 'IN_TRANSIT' &&
        (role == 'ADMIN' || ownStore == textOf(transfer, 'to_store_id'))) {
      next = 'RECEIVED';
      label = 'Đã nhận hàng';
    }
    if (next == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          onPressed: () {
            Navigator.pop(dialogContext);
            _advanceTransfer(transfer, next!);
          },
          child: Text(label),
        ),
      ),
    );
  }
}

class _TransferDialog extends ConsumerStatefulWidget {
  const _TransferDialog({
    required this.destination,
    required this.sourceStoreId,
    required this.inventory,
    required this.preferredPlu,
    required this.onCreated,
  });

  final Json destination;
  final String sourceStoreId;
  final List<Json> inventory;
  final String preferredPlu;
  final Future<void> Function() onCreated;

  @override
  ConsumerState<_TransferDialog> createState() => _TransferDialogState();
}

class _TransferDialogState extends ConsumerState<_TransferDialog> {
  final _qty = TextEditingController();
  final _reason = TextEditingController(text: 'Điều chuyển nội bộ');
  final _note = TextEditingController();
  String? _productId;
  DateTime? _expirationDate;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final preferred = widget.inventory.where(
      (row) => textOf(row, 'plu') == widget.preferredPlu,
    );
    if (preferred.isNotEmpty) {
      _productId = textOf(preferred.first, 'product_id');
    }
  }

  @override
  void dispose() {
    _qty.dispose();
    _reason.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final productId = _productId;
    final quantity = double.tryParse(_qty.text);
    if (productId == null || quantity == null || quantity <= 0) return;
    final selected = widget.inventory.firstWhere(
      (row) => textOf(row, 'product_id') == productId,
    );
    if (quantity > numberOf(selected, 'current_qty')) {
      _operationNotice(context, 'Số lượng vượt tồn kho hiện có.');
      return;
    }
    setState(() => _saving = true);
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/transfers',
            data: {
              'from_store_id': widget.sourceStoreId,
              'to_store_id': textOf(widget.destination, 'id'),
              'reason': _reason.text.trim(),
              'items': [
                {
                  'product_id': productId,
                  'qty': quantity,
                  if (_expirationDate != null)
                    'expiration_date': _dateString(_expirationDate!),
                  if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
                },
              ],
            },
          );
      await widget.onCreated();
      if (mounted) Navigator.pop(context);
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Chuyển đến ${textOf(widget.destination, 'store_code')}'),
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<String>(
            initialValue: _productId,
            decoration: const InputDecoration(
              labelText: 'Sản phẩm đang có tồn',
            ),
            items: [
              for (final item in widget.inventory)
                DropdownMenuItem(
                  value: textOf(item, 'product_id'),
                  child: Text(
                    '${textOf(item, 'plu')} · ${textOf(item, 'name')} · còn ${numberOf(item, 'current_qty')}',
                  ),
                ),
            ],
            onChanged: (value) => setState(() => _productId = value),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _qty,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Số lượng'),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () async {
                final selected = await showDatePicker(
                  context: context,
                  initialDate: _expirationDate ?? DateTime.now(),
                  firstDate: DateTime(2020),
                  lastDate: DateTime(2100),
                );
                if (selected != null && mounted) {
                  setState(() => _expirationDate = selected);
                }
              },
              icon: const Icon(Icons.event_outlined),
              label: Text(
                _expirationDate == null
                    ? 'Hạn dùng (tùy chọn)'
                    : 'Hạn dùng ${formatDateVn(_dateString(_expirationDate!))}',
              ),
            ),
          ),
          TextField(
            controller: _reason,
            decoration: const InputDecoration(labelText: 'Lý do'),
          ),
          TextField(
            controller: _note,
            decoration: const InputDecoration(
              labelText: 'Ghi chú / hạn dùng (nếu gần hết hạn)',
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: Text(_saving ? 'Đang tạo…' : 'Tạo phiếu PENDING'),
      ),
    ],
  );
}

class GoodsIssueScreen extends ConsumerStatefulWidget {
  const GoodsIssueScreen({super.key});

  @override
  ConsumerState<GoodsIssueScreen> createState() => _GoodsIssueScreenState();
}

class _GoodsIssueScreenState extends ConsumerState<GoodsIssueScreen> {
  List<Json> _stores = [];
  List<Json> _inventory = [];
  List<Json> _issues = [];
  final List<Json> _draft = [];
  String? _storeId;
  final _productSearch = TextEditingController();
  final _plu = TextEditingController();
  final _uom = TextEditingController();
  final _qty = TextEditingController();
  final _quantityFocus = FocusNode();
  final _reason = TextEditingController(text: 'Hủy hàng hư hỏng');
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final auth = ref.read(authControllerProvider);
    final storeId = textOf(auth.user ?? {}, 'store_id');
    _storeId = storeId.isEmpty ? null : storeId;
    _load();
  }

  @override
  void dispose() {
    _qty.dispose();
    _reason.dispose();
    _productSearch.dispose();
    _plu.dispose();
    _uom.dispose();
    _quantityFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final isAdmin = ref.read(authControllerProvider).role == 'ADMIN';
    try {
      if (isAdmin) {
        final response = await ref
            .read(apiClientProvider)
            .dio
            .get<List<dynamic>>('/api/admin/stores');
        _stores = asJsonList(response.data);
      }
      final api = ref.read(apiClientProvider).dio;
      final selectedStore = _storeId;
      final issues = await api.get<List<dynamic>>(
        '/api/goods-issues',
        queryParameters: isAdmin ? null : {'store_id': selectedStore},
      );
      final inventory = selectedStore != null && selectedStore.isNotEmpty
          ? await api.get<List<dynamic>>('/api/stores/$selectedStore/inventory')
          : null;
      if (mounted && _storeId == selectedStore) {
        setState(() {
          _inventory = asJsonList(inventory?.data);
          _issues = asJsonList(issues.data);
        });
      }
      if (mounted) setState(() {});
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    }
  }

  void _selectPlu(String plu) {
    final matches = _inventory.where((row) => textOf(row, 'plu') == plu.trim());
    _uom.text = matches.isEmpty ? '' : textOf(matches.first, 'uom');
  }

  void _addDraft() {
    final matches = _inventory.where(
      (row) => textOf(row, 'plu') == _plu.text.trim(),
    );
    final quantity = double.tryParse(_qty.text);
    if (matches.isEmpty ||
        quantity == null ||
        !quantity.isFinite ||
        quantity <= 0 ||
        quantity > 1000000 ||
        (quantity * 100 - (quantity * 100).round()).abs() > 0.000001) {
      _operationNotice(
        context,
        'Chọn PLU hợp lệ và nhập số lượng dương (tối đa 2 chữ số thập phân).',
      );
      return;
    }
    final product = matches.first;
    if (_draft.any((row) => textOf(row, 'plu') == textOf(product, 'plu'))) {
      _operationNotice(
        context,
        'Sản phẩm đã có trong danh sách; hãy sửa số lượng tại dòng đó.',
      );
      return;
    }
    if (quantity > numberOf(product, 'current_qty')) {
      _operationNotice(context, 'Số lượng hủy vượt tồn kho hiện có.');
      return;
    }
    setState(() {
      _draft.add({
        'plu': textOf(product, 'plu'),
        'name': textOf(product, 'name'),
        'uom': textOf(product, 'uom'),
        'qty': _qty.text.trim(),
        'stock': numberOf(product, 'current_qty'),
      });
      _productSearch.clear();
      _plu.clear();
      _uom.clear();
      _qty.clear();
    });
  }

  Future<void> _postIssue() async {
    if (_storeId == null ||
        _storeId!.isEmpty ||
        _draft.isEmpty ||
        _reason.text.trim().isEmpty) {
      _operationNotice(context, 'Chọn cửa hàng, thêm sản phẩm và nhập lý do.');
      return;
    }
    final items = <Json>[];
    for (final row in _draft) {
      final quantity = double.tryParse(textOf(row, 'qty'));
      if (quantity == null ||
          !quantity.isFinite ||
          quantity <= 0 ||
          quantity > 1000000 ||
          quantity > numberOf(row, 'stock') ||
          (quantity * 100 - (quantity * 100).round()).abs() > 0.000001) {
        _operationNotice(
          context,
          'Kiểm tra số lượng hợp lệ và tồn kho của ${textOf(row, 'plu')}.',
        );
        return;
      }
      items.add({'plu': textOf(row, 'plu'), 'qty': quantity});
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/goods-issues',
            data: {
              if (ref.read(authControllerProvider).role == 'ADMIN')
                'store_id': _storeId,
              'remarks': _reason.text.trim(),
              'items': items,
            },
          );
      if (!mounted) return;
      setState(() => _draft.clear());
      _operationNotice(context, 'Đã ghi nhận phiếu hủy và trừ tồn kho.');
      await _load();
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      const PageHeading(
        title: 'Hủy hàng / Write Off',
        subtitle: 'Ghi nhận hư hỏng, trừ tồn kho và lưu chứng từ.',
      ),
      LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= 1100
              ? 3
              : constraints.maxWidth >= 680
              ? 2
              : 1;
          final fieldWidth =
              (constraints.maxWidth - (columns - 1) * 12) / columns;
          return Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              if (ref.watch(authControllerProvider).role == 'ADMIN')
                SizedBox(
                  width: fieldWidth,
                  child: DropdownButtonFormField<String>(
                    initialValue: _storeId,
                    decoration: const InputDecoration(labelText: 'Cửa hàng'),
                    items: [
                      for (final store in _stores)
                        DropdownMenuItem(
                          value: textOf(store, 'id'),
                          child: Text(
                            '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                          ),
                        ),
                    ],
                    onChanged: _busy || _draft.isNotEmpty
                        ? null
                        : (value) {
                            setState(() {
                              _storeId = value;
                              _inventory = [];
                              _productSearch.clear();
                              _plu.clear();
                              _uom.clear();
                              _qty.clear();
                            });
                            _load();
                          },
                  ),
                ),
              SizedBox(
                width: fieldWidth,
                child: MaxidiSmartSearchBar(
                  controller: _productSearch,
                  items: _inventory,
                  hintText: 'Tìm PLU, tên hoặc barcode',
                  onSelected: (product) {
                    _plu.text = textOf(product, 'plu');
                    _selectPlu(_plu.text);
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _quantityFocus.requestFocus();
                    });
                  },
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: TextField(
                  controller: _plu,
                  onChanged: _selectPlu,
                  decoration: const InputDecoration(labelText: 'Mã PLU'),
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: TextField(
                  controller: _uom,
                  readOnly: true,
                  decoration: const InputDecoration(
                    labelText: 'Đơn vị',
                    filled: true,
                  ),
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: TextField(
                  controller: _qty,
                  focusNode: _quantityFocus,
                  onSubmitted: (_) => _addDraft(),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'Số lượng hủy'),
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: OutlinedButton(
                  onPressed: _busy ? null : _addDraft,
                  child: const Text('Thêm dòng'),
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: TextField(
                  controller: _reason,
                  decoration: const InputDecoration(
                    labelText: 'Lý do / ghi chú',
                  ),
                ),
              ),
              SizedBox(
                width: fieldWidth,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _postIssue,
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: const Text('Ghi nhận Write Off'),
                ),
              ),
            ],
          );
        },
      ),
      const SizedBox(height: 18),
      Text('Danh sách tạm (${_draft.length})'),
      if (_draft.isNotEmpty)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            columns: const [
              DataColumn(label: Text('PLU')),
              DataColumn(label: Text('Tên sản phẩm')),
              DataColumn(label: Text('Số lượng')),
              DataColumn(label: Text('Đơn vị')),
              DataColumn(label: Text('Xóa')),
            ],
            rows: [
              for (final item in _draft)
                DataRow(
                  key: ValueKey(textOf(item, 'plu')),
                  cells: [
                    DataCell(Text(textOf(item, 'plu'))),
                    DataCell(Text(textOf(item, 'name'))),
                    DataCell(
                      SizedBox(
                        width: 100,
                        child: TextFormField(
                          initialValue: textOf(item, 'qty'),
                          enabled: !_busy,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          onChanged: (value) => item['qty'] = value,
                        ),
                      ),
                    ),
                    DataCell(Text(textOf(item, 'uom'))),
                    DataCell(
                      IconButton(
                        tooltip: 'Xóa dòng',
                        onPressed: _busy
                            ? null
                            : () => setState(() => _draft.remove(item)),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      const SizedBox(height: 18),
      Text('Phiếu gần đây (${_issues.length})'),
      const Text('Nhấn đúp vào dòng để xem chi tiết'),
      if (_issues.isNotEmpty)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowHeight: 38,
            dataRowMinHeight: 38,
            dataRowMaxHeight: 44,
            columns: const [
              DataColumn(label: Text('Chứng từ')),
              DataColumn(label: Text('Cửa hàng')),
              DataColumn(label: Text('Ngày')),
              DataColumn(label: Text('Lý do')),
              DataColumn(label: Text('Giá trị'), numeric: true),
              DataColumn(label: Text('Trạng thái')),
            ],
            rows: [
              for (final issue in _issues)
                DataRow(
                  cells: [
                    for (final value in [
                      textOf(issue, 'doc_no'),
                      '${textOf(issue, 'store_code')} · ${textOf(issue, 'store_name')}',
                      formatDateVn(textOf(issue, 'issue_date')),
                      textOf(issue, 'remarks'),
                      money(numberOf(issue, 'total_amount')),
                      textOf(issue, 'status'),
                    ])
                      DataCell(
                        Text(value),
                        onDoubleTap: () => _showIssue(issue),
                      ),
                  ],
                ),
            ],
          ),
        ),
    ],
  );

  void _showIssue(Json issue) {
    showDialog<void>(
      context: context,
      builder: (context) => DetailDialog(
        title: 'Hủy hàng ${textOf(issue, 'doc_no')}',
        status: textOf(issue, 'status'),
        metadata: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${textOf(issue, 'store_code')} · ${textOf(issue, 'store_name')}',
            ),
            Text(formatDateVn(textOf(issue, 'issue_date'))),
            Text(textOf(issue, 'remarks')),
            Text('Tổng: ${money(numberOf(issue, 'total_amount'))}'),
          ],
        ),
        children: [
          for (final item in asJsonList(issue['items']))
            ListTile(
              dense: true,
              title: Text(
                '${textOf(item, 'plu')} · ${textOf(item, 'product_name')}',
              ),
              trailing: Text(
                '${numberOf(item, 'qty')} ${textOf(item, 'uom')}',
                textAlign: TextAlign.right,
              ),
            ),
        ],
      ),
    );
  }
}

class RetailPriceScreen extends ConsumerStatefulWidget {
  const RetailPriceScreen({super.key});

  @override
  ConsumerState<RetailPriceScreen> createState() => _RetailPriceScreenState();
}

class _RetailPriceScreenState extends ConsumerState<RetailPriceScreen> {
  final _search = TextEditingController();
  final Map<String, TextEditingController> _prices = {};
  final Map<String, TextEditingController> _barcodes = {};
  List<Json> _products = [];
  String _priceFilter = 'all';
  String _dispo = '';
  String? _selectedProductId;
  final Set<String> _saving = {};
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    for (final controller in _prices.values) {
      controller.dispose();
    }
    for (final controller in _barcodes.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>('/api/admin/products');
      final rows = asJsonList(response.data);
      if (mounted) {
        setState(() => _products = rows);
      }
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save(Json product) async {
    final plu = textOf(product, 'plu');
    final id = textOf(product, 'id');
    final priceText = _prices[id]?.text.trim() ?? '';
    final barcode = _barcodes[id]?.text.trim() ?? '';
    final price = double.tryParse(priceText);
    if (priceText.isNotEmpty && (price == null || price <= 0)) {
      _operationNotice(context, 'Nhập giá bán lớn hơn 0.');
      return;
    }
    if (price == null && barcode.isEmpty) {
      _operationNotice(context, 'Nhập giá bán hoặc mã vạch.');
      return;
    }
    setState(() => _saving.add(id));
    try {
      final data = <String, dynamic>{};
      if (price != null) data['selling_price'] = price;
      if (barcode.isNotEmpty) data['barcode'] = barcode;
      final response = await ref
          .read(apiClientProvider)
          .dio
          .patch<Json>('/api/admin/products/$id/retail', data: data);
      if (!mounted) return;
      setState(() {
        final index = _products.indexWhere((row) => textOf(row, 'id') == id);
        if (index >= 0) {
          _products[index] = {..._products[index], ...asJson(response.data)};
        }
      });
      _operationNotice(context, 'Đã cập nhật sản phẩm $plu.');
    } on DioException catch (error) {
      if (mounted) _operationNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _saving.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = normalizeVietnamese(_search.text.trim());
    final dispos =
        _products
            .map((row) => textOf(row, 'dispo_code'))
            .where((code) => code.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final rows = _products.where((row) {
      final priced = numberOf(row, 'selling_price') > 0;
      if (_priceFilter == 'priced' && !priced) return false;
      if (_priceFilter == 'unpriced' && priced) return false;
      if (_dispo.isNotEmpty && textOf(row, 'dispo_code') != _dispo) {
        return false;
      }
      if (_selectedProductId != null) {
        return textOf(row, 'id') == _selectedProductId;
      }
      return query.isEmpty ||
          normalizeVietnamese(
            '${textOf(row, 'plu')} ${textOf(row, 'name')} ${textOf(row, 'barcode')}',
          ).contains(query);
    }).toList();
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageHeading(
            title: 'Cập nhật giá bán',
            subtitle: 'Tra cứu và cập nhật giá bán hoặc mã vạch sản phẩm.',
          ),
          MaxidiSmartSearchBar(
            controller: _search,
            items: _products,
            onChanged: (_) => setState(() => _selectedProductId = null),
            onSelected: (product) =>
                setState(() => _selectedProductId = textOf(product, 'id')),
          ),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final filter in [
                ('all', 'Tất cả'),
                ('unpriced', 'Chưa có giá'),
                ('priced', 'Đã có giá'),
              ])
                ChoiceChip(
                  label: Text(filter.$2),
                  selected: _priceFilter == filter.$1,
                  onSelected: (_) => setState(() => _priceFilter = filter.$1),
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
              Text('${rows.length} sản phẩm'),
            ],
          ),
          if (_loading) const LinearProgressIndicator(),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: math.max(constraints.maxWidth, 850),
                  child: Column(
                    children: [
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            SizedBox(width: 90, child: Text('PLU')),
                            Expanded(child: Text('Sản phẩm')),
                            SizedBox(width: 90, child: Text('Dispo')),
                            SizedBox(width: 140, child: Text('Giá bán')),
                            SizedBox(width: 180, child: Text('Mã vạch')),
                            SizedBox(width: 48),
                          ],
                        ),
                      ),
                      Expanded(
                        child: ListView.builder(
                          itemCount: rows.length,
                          itemBuilder: (context, index) {
                            final product = rows[index];
                            final id = textOf(product, 'id');
                            final priceController = _prices.putIfAbsent(
                              id,
                              () => TextEditingController(
                                text: numberOf(product, 'selling_price') > 0
                                    ? numberOf(
                                        product,
                                        'selling_price',
                                      ).toStringAsFixed(0)
                                    : '',
                              ),
                            );
                            final barcodeController = _barcodes.putIfAbsent(
                              id,
                              () => TextEditingController(
                                text: textOf(product, 'barcode'),
                              ),
                            );
                            return SizedBox(
                              height: 58,
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 90,
                                    child: Text(textOf(product, 'plu')),
                                  ),
                                  Expanded(
                                    child: Text(
                                      textOf(product, 'name'),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  SizedBox(
                                    width: 90,
                                    child: Text(textOf(product, 'dispo_code')),
                                  ),
                                  SizedBox(
                                    width: 140,
                                    child: TextField(
                                      controller: priceController,
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(
                                        hintText: 'Giá (₫)',
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 180,
                                    child: TextField(
                                      controller: barcodeController,
                                      decoration: const InputDecoration(
                                        hintText: 'Mã vạch',
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Lưu',
                                    onPressed: _saving.contains(id)
                                        ? null
                                        : () => _save(product),
                                    icon: const Icon(Icons.save_outlined),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
