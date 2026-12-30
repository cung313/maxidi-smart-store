import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/api_client.dart';
import '../core/barcode.dart';
import '../core/format.dart';
import '../core/report_export.dart';
import '../core/widgets.dart';
import '../core/vietqr.dart';
import '../widgets/shelf_stock_bar.dart';
import 'warehouse_order_details.dart';

void _notice(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

class MsDashboardScreen extends ConsumerStatefulWidget {
  const MsDashboardScreen({super.key});

  @override
  ConsumerState<MsDashboardScreen> createState() => _MsDashboardScreenState();
}

class _MsDashboardScreenState extends ConsumerState<MsDashboardScreen> {
  late DateTime _from;
  late DateTime _to;
  int? _presetDays = 1;
  late Future<List<Object?>> _data;
  String? _salesError;

  @override
  void initState() {
    super.initState();
    _from = DateTime.now();
    _to = DateTime.now();
    _data = _load();
  }

  String _date(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  bool _hasCompletePaymentData(Json revenue, List<Json> sales) =>
      _hasCompleteSalesList(revenue, sales) &&
      sales.every((sale) {
        final method = textOf(sale, 'payment_method');
        return method == 'CASH' || method == 'VIETQR';
      });

  bool _hasCompleteSalesList(Json revenue, List<Json> sales) {
    final salesAreComplete = sales.every((sale) {
      final amount = sale['total_amount'];
      return amount is num || double.tryParse(amount?.toString() ?? '') != null;
    });
    final salesTotal = sales.fold<double>(
      0,
      (total, sale) => total + numberOf(sale, 'total_amount'),
    );
    return _salesError == null &&
        salesAreComplete &&
        sales.length == numberOf(revenue, 'order_count').toInt() &&
        (salesTotal - numberOf(revenue, 'total_revenue')).abs() < 1;
  }

  List<_DailyRevenuePoint>? _dailyPoints(Json revenue, List<Json> sales) {
    if (!_hasCompleteSalesList(revenue, sales)) return null;
    final from = DateTime(_from.year, _from.month, _from.day);
    final to = DateTime(_to.year, _to.month, _to.day);
    final dayCount = to.difference(from).inDays + 1;
    if (dayCount <= 0) return null;

    final amounts = <String, double>{};
    for (var offset = 0; offset < dayCount; offset++) {
      final day = from.add(Duration(days: offset));
      amounts[_date(day)] = 0;
    }
    for (final sale in sales) {
      final createdAt = sale['created_at']?.toString();
      final parsed = createdAt == null ? null : DateTime.tryParse(createdAt);
      if (parsed == null) return null;
      final utc = parsed.toUtc();
      final key = _date(DateTime.utc(utc.year, utc.month, utc.day));
      if (!amounts.containsKey(key)) return null;
      amounts.update(key, (amount) => amount + numberOf(sale, 'total_amount'));
    }
    return [
      for (final entry in amounts.entries)
        _DailyRevenuePoint(DateTime.parse(entry.key), entry.value),
    ];
  }

  _SalesBreakdown? _itemBreakdown(
    Json revenue,
    List<Json> sales,
    List<Json> products,
  ) {
    if (!_hasCompleteSalesList(revenue, sales)) return null;
    final metadata = <String, Json>{
      for (final product in products)
        if (textOf(product, 'id').isNotEmpty) textOf(product, 'id'): product,
    };
    final totals = <String, _ItemTotals>{};
    for (final sale in sales) {
      final rawItems = sale['items'] ?? sale['sale_items'];
      if (rawItems is! List) return null;
      final items = asJsonList(rawItems);
      if (items.length != rawItems.length) return null;
      var lineTotal = 0.0;
      for (final item in items) {
        final productId = textOf(item, 'product_id');
        final product = metadata[productId];
        final quantity = _optionalNumber(item, 'qty_sold');
        final amount = _optionalNumber(item, 'line_total');
        if (productId.isEmpty ||
            product == null ||
            quantity == null ||
            amount == null) {
          return null;
        }
        lineTotal += amount;
        final total = totals.putIfAbsent(
          productId,
          () => _ItemTotals(
            plu: textOf(product, 'plu', textOf(item, 'plu')),
            name: textOf(product, 'name', textOf(item, 'name')),
            dispo: textOf(product, 'dispo_code'),
          ),
        );
        total.quantity += quantity;
        total.revenue += amount;
      }
      if ((lineTotal - numberOf(sale, 'total_amount')).abs() >= 1) {
        return null;
      }
    }
    final items =
        totals.values
            .map(
              (total) => _SalesItemContribution(
                plu: total.plu,
                name: total.name,
                dispo: total.dispo,
                quantity: total.quantity,
                revenue: total.revenue,
              ),
            )
            .toList()
          ..sort((a, b) => b.revenue.compareTo(a.revenue));
    final dispoTotals = <String, double>{};
    for (final item in items) {
      dispoTotals.update(
        item.dispo.isEmpty ? 'Không rõ' : item.dispo,
        (value) => value + item.revenue,
        ifAbsent: () => item.revenue,
      );
    }
    return _SalesBreakdown(items: items, dispoTotals: dispoTotals);
  }

  double? _optionalNumber(Json json, String key) {
    final value = json[key];
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  Widget _dailyChart(List<_DailyRevenuePoint> points) {
    if (points.every((point) => point.revenue == 0)) {
      return const SizedBox(
        height: 190,
        child: Center(child: Text('Không phát sinh doanh thu trong kỳ.')),
      );
    }
    final maxRevenue = points
        .map((point) => point.revenue)
        .fold<double>(0, (a, b) => a > b ? a : b);
    final interval = points.length < 6 ? 1 : (points.length / 6).ceil();
    return SizedBox(
      height: 220,
      child: LineChart(
        LineChartData(
          minX: 0,
          maxX: points.length <= 1 ? 1 : (points.length - 1).toDouble(),
          minY: 0,
          maxY: maxRevenue <= 0 ? 1 : maxRevenue * 1.15,
          gridData: const FlGridData(show: true, drawVerticalLine: false),
          borderData: FlBorderData(show: false),
          lineBarsData: [
            LineChartBarData(
              spots: [
                for (var index = 0; index < points.length; index++)
                  FlSpot(index.toDouble(), points[index].revenue),
              ],
              color: const Color(0xff0f2942),
              barWidth: 2.5,
              dotData: const FlDotData(show: false),
            ),
          ],
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            rightTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 64,
                getTitlesWidget: (value, meta) => SideTitleWidget(
                  meta: meta,
                  child: Text(
                    money(value),
                    style: const TextStyle(fontSize: 9),
                  ),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 28,
                interval: interval.toDouble(),
                getTitlesWidget: (value, meta) {
                  final index = value.toInt();
                  if (index < 0 || index >= points.length) {
                    return const SizedBox.shrink();
                  }
                  final date = points[index].date;
                  return SideTitleWidget(
                    meta: meta,
                    child: Text(
                      '${date.month}/${date.day}',
                      style: const TextStyle(fontSize: 9),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _shareIndicator(double revenue, double total, Color color) => Row(
    children: [
      Expanded(
        child: LinearProgressIndicator(
          value: total <= 0 ? 0 : (revenue / total).clamp(0, 1).toDouble(),
          color: color,
          backgroundColor: const Color(0xffe2e8f0),
        ),
      ),
      const SizedBox(width: 8),
      Text(total <= 0 ? '—' : '${(revenue / total * 100).toStringAsFixed(1)}%'),
    ],
  );

  Future<List<Object?>> _load() async {
    final api = ref.read(apiClientProvider).dio;
    final results = await Future.wait([
      api.get<Json>(
        '/api/ms/revenue',
        queryParameters: {'from': _date(_from), 'to': _date(_to)},
      ),
      api.get<List<dynamic>>('/api/ms/shelf'),
      api.get<List<dynamic>>(
        '/api/ms/warehouse-orders',
        queryParameters: {'status': 'SENT_TO_WH'},
      ),
      api.get<List<dynamic>>('/api/ms/warehouse-orders'),
      api.get<List<dynamic>>('/api/ms/products'),
    ]);
    List<dynamic>? sales;
    try {
      sales = (await api.get<List<dynamic>>(
        '/api/ms/sales',
        queryParameters: {'from': _date(_from), 'to': _date(_to)},
      )).data;
      _salesError = null;
    } on DioException catch (error) {
      _salesError = apiError(error);
    }
    return [
      ...results.map((response) => response.data),
      sales,
      deliveryMigrationRequired(results[2]) ||
          deliveryMigrationRequired(results[3]),
    ];
  }

  void _reload() => setState(() => _data = _load());

  void _setPreset(int days) {
    final today = DateTime.now();
    setState(() {
      _presetDays = days;
      _to = DateTime(today.year, today.month, today.day);
      _from = _to.subtract(Duration(days: days - 1));
      _data = _load();
    });
  }

  Future<void> _selectRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(start: _from, end: _to),
    );
    if (range == null) return;
    setState(() {
      _presetDays = null;
      _from = range.start;
      _to = range.end;
      _data = _load();
    });
  }

  Future<void> _export(
    Json revenue,
    List<Json> sales,
    List<Json> products,
  ) async {
    final hasPayments = _hasCompletePaymentData(revenue, sales);
    final daily = _dailyPoints(revenue, sales);
    final breakdown = _itemBreakdown(revenue, sales, products);
    final qr = sales
        .where((sale) => textOf(sale, 'payment_method') == 'VIETQR')
        .fold<double>(
          0,
          (total, sale) => total + numberOf(sale, 'total_amount'),
        );
    String cell(Object? value) =>
        '"${value?.toString().replaceAll('"', '""') ?? ''}"';
    final rows = <String>[
      'Metric,Value',
      'From,${_date(_from)}',
      'To,${_date(_to)}',
      'Total revenue,${numberOf(revenue, 'total_revenue')}',
      'Invoices,${numberOf(revenue, 'order_count').toInt()}',
      'Average order value,${numberOf(revenue, 'order_count') == 0 ? '' : numberOf(revenue, 'total_revenue') / numberOf(revenue, 'order_count')}',
      'VietQR revenue,${hasPayments ? qr : 'Unavailable'}',
      'VietQR share,${hasPayments && numberOf(revenue, 'total_revenue') > 0 ? qr / numberOf(revenue, 'total_revenue') * 100 : 'Unavailable'}',
      '',
      'Daily revenue,Date,Revenue',
      if (daily == null)
        'Unavailable,Sales list incomplete or timestamps unavailable,'
      else
        for (final point in daily)
          'Daily,${_date(point.date)},${point.revenue}',
      '',
      'Section,PLU,Name,Dispo,Quantity,Revenue,Revenue share %',
      if (breakdown == null)
        'Unavailable,Sales incomplete or product metadata unavailable,,,,,'
      else ...[
        for (final dispo in breakdown.dispoTotals.entries)
          'Dispo,${cell(dispo.key)},,,,${dispo.value},${numberOf(revenue, 'total_revenue') == 0 ? '' : (dispo.value / numberOf(revenue, 'total_revenue') * 100).toStringAsFixed(2)}',
        for (final item in breakdown.items.take(10))
          'Product,${cell(item.plu)},${cell(item.name)},${cell(item.dispo)},'
              '${item.quantity},${item.revenue},'
              '${numberOf(revenue, 'total_revenue') == 0 ? '' : (item.revenue / numberOf(revenue, 'total_revenue') * 100).toStringAsFixed(2)}',
      ],
    ];
    final message = await exportCsv(
      rows.join('\r\n'),
      'maxidi-ms-revenue-${_date(_to)}.csv',
    );
    if (mounted) _notice(context, message);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Object?>>(
    future: _data,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final revenue = asJson(snapshot.data![0]);
      final shelf = asJsonList(snapshot.data![1]);
      final warehouseSent = asJsonList(snapshot.data![2]);
      final warehouseTransit = asJsonList(snapshot.data![3])
          .where(
            (order) =>
                order['received_at'] == null &&
                const [
                  'IN_TRANSIT',
                  'SHIPPING',
                  'DELIVERED',
                ].contains(order['status']),
          )
          .toList();
      final products = asJsonList(snapshot.data![4]);
      final sales = snapshot.data![5] == null
          ? <Json>[]
          : asJsonList(snapshot.data![5]);
      final paymentDataValid =
          snapshot.data![5] != null && _hasCompletePaymentData(revenue, sales);
      final dailyPoints = snapshot.data![5] == null
          ? null
          : _dailyPoints(revenue, sales);
      final itemBreakdown = snapshot.data![5] == null
          ? null
          : _itemBreakdown(revenue, sales, products);
      final cash = sales
          .where((sale) => textOf(sale, 'payment_method') == 'CASH')
          .fold<double>(
            0,
            (total, sale) => total + numberOf(sale, 'total_amount'),
          );
      final qr = sales
          .where((sale) => textOf(sale, 'payment_method') == 'VIETQR')
          .fold<double>(
            0,
            (total, sale) => total + numberOf(sale, 'total_amount'),
          );
      final orderCount = numberOf(revenue, 'order_count');
      final totalRevenue = numberOf(revenue, 'total_revenue');
      final red = shelf.where((row) => row['status_color'] == 'RED').length;
      final yellow = shelf
          .where((row) => row['status_color'] == 'YELLOW')
          .length;
      return RefreshIndicator(
        onRefresh: () async => _reload(),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (snapshot.data![6] == true) const WarehouseDeliveryWarning(),
            PageHeading(
              title: 'Tổng quan doanh thu',
              subtitle: 'Báo cáo ${_date(_from)} — ${_date(_to)}',
              trailing: IconButton(
                tooltip: 'Làm mới',
                onPressed: _reload,
                icon: const Icon(Icons.refresh),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final days in const [1, 7, 30])
                  ChoiceChip(
                    label: Text(switch (days) {
                      1 => 'Hôm nay',
                      7 => '7 ngày',
                      _ => '30 ngày',
                    }),
                    selected: _presetDays == days,
                    onSelected: (_) => _setPreset(days),
                  ),
                OutlinedButton.icon(
                  onPressed: _selectRange,
                  icon: const Icon(Icons.date_range_outlined),
                  label: Text(
                    _presetDays == null
                        ? '${_date(_from)} — ${_date(_to)}'
                        : 'Tùy chọn ngày',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => _export(revenue, sales, products),
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('Xuất báo cáo CSV'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final count = constraints.maxWidth > 1000
                    ? 4
                    : constraints.maxWidth > 600
                    ? 2
                    : 1;
                final cards = [
                  MetricCard(
                    label: 'Doanh thu ròng',
                    value: money(totalRevenue),
                    icon: Icons.payments_outlined,
                    tint: const Color(0xffe7edf4),
                    detail: 'Theo kỳ báo cáo',
                  ),
                  MetricCard(
                    label: 'Số hóa đơn',
                    value: orderCount.toInt().toString(),
                    icon: Icons.receipt_long_outlined,
                    detail: 'Đơn POS',
                  ),
                  MetricCard(
                    label: 'Giá trị đơn trung bình · AOV',
                    value: orderCount == 0
                        ? '—'
                        : money(totalRevenue / orderCount),
                    icon: Icons.calculate_outlined,
                    detail: orderCount == 0
                        ? 'Không có hóa đơn'
                        : 'Tổng / số hóa đơn',
                  ),
                  MetricCard(
                    label: 'Tỷ lệ thanh toán VietQR',
                    value: paymentDataValid && totalRevenue > 0
                        ? '${(qr / totalRevenue * 100).toStringAsFixed(1)}%'
                        : '—',
                    icon: Icons.qr_code_2_outlined,
                    detail: paymentDataValid
                        ? 'VietQR ${money(qr)} · CASH ${money(cash)}'
                        : 'Không có payment breakdown khả dụng',
                  ),
                ];
                return GridView.count(
                  crossAxisCount: count,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 14,
                  childAspectRatio: count == 1
                      ? 3.2
                      : count == 2
                      ? 2.25
                      : 1.8,
                  children: cards,
                );
              },
            ),
            const SizedBox(height: 22),
            LayoutBuilder(
              builder: (context, constraints) {
                final panels = [
                  sectionCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Doanh thu theo ngày',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 14),
                        if (dailyPoints == null)
                          Text(
                            _salesError == null
                                ? 'Dữ liệu sales không khớp tổng doanh thu / số hóa đơn '
                                      'hoặc thiếu timestamp; chuỗi ngày không khả dụng.'
                                : 'Không tải được dữ liệu sales: $_salesError',
                          )
                        else
                          _dailyChart(dailyPoints),
                      ],
                    ),
                  ),
                  sectionCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Cơ cấu phương thức thanh toán',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 14),
                        if (paymentDataValid && cash + qr > 0)
                          SizedBox(
                            height: 150,
                            child: Row(
                              children: [
                                Expanded(
                                  child: PieChart(
                                    PieChartData(
                                      centerSpaceRadius: 38,
                                      sections: [
                                        PieChartSectionData(
                                          value: cash,
                                          color: const Color(0xff0f2942),
                                          title: 'CASH',
                                          radius: 48,
                                          titleStyle: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                          ),
                                        ),
                                        PieChartSectionData(
                                          value: qr,
                                          color: const Color(0xffc8102e),
                                          title: 'VIETQR',
                                          radius: 48,
                                          titleStyle: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'CASH  ${money(cash)}\nVIETQR  ${money(qr)}',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodySmall,
                                  ),
                                ),
                              ],
                            ),
                          )
                        else
                          SizedBox(
                            height: 110,
                            child: Center(
                              child: Text(
                                paymentDataValid
                                    ? 'Không phát sinh thanh toán trong kỳ.'
                                    : _salesError == null
                                    ? 'Payment breakdown không khả dụng trong payload hiện có.'
                                    : 'Không tải được dữ liệu thanh toán: $_salesError',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ];
                if (constraints.maxWidth > 760) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: panels[0]),
                      const SizedBox(width: 14),
                      Expanded(child: panels[1]),
                    ],
                  );
                }
                return Column(
                  children: [panels[0], const SizedBox(height: 12), panels[1]],
                );
              },
            ),
            sectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Đóng góp theo Dispo / mặt hàng',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    itemBreakdown == null
                        ? 'Sales có giới hạn 500 dòng; chỉ tính khi số dòng và tổng '
                              'khớp doanh thu, line_total/qty_sold hợp lệ, và mọi '
                              'product_id khớp catalog tối đa 1.000 sản phẩm.'
                        : 'Tỷ trọng tính trên tổng doanh thu POS; mặt hàng hiển thị '
                              'tối đa 10 dòng.',
                  ),
                  const SizedBox(height: 12),
                  if (itemBreakdown == null)
                    const Text('Dữ liệu mặt hàng / Dispo hiện không khả dụng.')
                  else if (itemBreakdown.items.isEmpty)
                    const Text('Không phát sinh mặt hàng trong kỳ.')
                  else ...[
                    Text(
                      'Đóng góp theo Dispo',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        columns: const [
                          DataColumn(label: Text('Dispo')),
                          DataColumn(label: Text('Doanh thu'), numeric: true),
                          DataColumn(label: Text('% Tỷ trọng doanh thu')),
                        ],
                        rows: [
                          for (final entry in itemBreakdown.dispoTotals.entries)
                            DataRow(
                              cells: [
                                DataCell(Text('Dispo ${entry.key}')),
                                DataCell(Text(money(entry.value))),
                                DataCell(
                                  SizedBox(
                                    width: 184,
                                    child: _shareIndicator(
                                      entry.value,
                                      totalRevenue,
                                      const Color(0xff0f2942),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Top mặt hàng',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        columns: const [
                          DataColumn(label: Text('Mã PLU')),
                          DataColumn(label: Text('Tên sản phẩm')),
                          DataColumn(label: Text('Dispo')),
                          DataColumn(label: Text('Số lượng'), numeric: true),
                          DataColumn(label: Text('Doanh thu'), numeric: true),
                          DataColumn(label: Text('% Tỷ trọng doanh thu')),
                        ],
                        rows: [
                          for (final item in itemBreakdown.items.take(10))
                            DataRow(
                              cells: [
                                DataCell(Text(item.plu)),
                                DataCell(Text(item.name)),
                                DataCell(Text(item.dispo)),
                                DataCell(Text(item.quantity.toString())),
                                DataCell(Text(money(item.revenue))),
                                DataCell(
                                  SizedBox(
                                    width: 184,
                                    child: _shareIndicator(
                                      item.revenue,
                                      totalRevenue,
                                      const Color(0xffc8102e),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                MetricCard(
                  label: 'Mã kệ cảnh báo đỏ',
                  value: '$red',
                  icon: Icons.error_outline,
                  tint: const Color(0xffffe8e7),
                  detail: 'Cần bổ sung ngay',
                ),
                MetricCard(
                  label: 'Mã kệ sắp hết',
                  value: '$yellow',
                  icon: Icons.warning_amber_outlined,
                  tint: const Color(0xfffff4d7),
                  detail: 'Mức tồn kho vàng',
                ),
                MetricCard(
                  label: 'Đơn hàng đang về',
                  value: '${warehouseSent.length + warehouseTransit.length}',
                  icon: Icons.local_shipping_outlined,
                  tint: const Color(0xffe7edf4),
                  detail:
                      '${warehouseSent.length} gửi kho · ${warehouseTransit.length} đang giao hoặc chờ kiểm nhận',
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class _DailyRevenuePoint {
  const _DailyRevenuePoint(this.date, this.revenue);

  final DateTime date;
  final double revenue;
}

class _ItemTotals {
  _ItemTotals({required this.plu, required this.name, required this.dispo});

  final String plu;
  final String name;
  final String dispo;
  double quantity = 0;
  double revenue = 0;
}

class _SalesItemContribution {
  const _SalesItemContribution({
    required this.plu,
    required this.name,
    required this.dispo,
    required this.quantity,
    required this.revenue,
  });

  final String plu;
  final String name;
  final String dispo;
  final double quantity;
  final double revenue;
}

class _SalesBreakdown {
  const _SalesBreakdown({required this.items, required this.dispoTotals});

  final List<_SalesItemContribution> items;
  final Map<String, double> dispoTotals;
}

class ShelfScreen extends ConsumerStatefulWidget {
  const ShelfScreen({super.key});

  @override
  ConsumerState<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends ConsumerState<ShelfScreen> {
  final _search = TextEditingController();
  Timer? _searchTimer;
  String? _color;
  String? _dispo;
  final List<Json> _cachedRows = [];
  late Future<List<Json>> _rows;
  List<String> _dispos = [];
  final _vScroll = ScrollController();
  final _hScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _rows = _load();
  }

  @override
  void dispose() {
    _vScroll.dispose();
    _hScroll.dispose();
    _searchTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<List<Json>> _load() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<List<dynamic>>(
          '/api/ms/shelf',
          queryParameters: {
            if (_color != null) 'status_color': _color,
            if (_dispo != null) 'dispo_code': _dispo,
            if (_search.text.trim().isNotEmpty) 'search': _search.text.trim(),
          },
        );
    final rows = asJsonList(response.data);
    _cachedRows
      ..clear()
      ..addAll(rows);
    if (mounted && _dispos.isEmpty) {
      final codes =
          rows
              .map((row) => textOf(row, 'dispo_code'))
              .where((code) => code.isNotEmpty)
              .toSet()
              .toList()
            ..sort();
      setState(() => _dispos = codes);
    }
    return rows;
  }

  void _reload() => setState(() => _rows = _load());

  Future<void> _edit(Json row) async {
    final minController = TextEditingController(
      text: numberOf(row, 'min_qty').toString(),
    );
    final maxController = TextEditingController(
      text: numberOf(row, 'max_qty').toString(),
    );
    final formKey = GlobalKey<FormState>();
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Cấu hình kệ · ${textOf(row, 'plu')}'),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(textOf(row, 'name')),
              const SizedBox(height: 14),
              TextFormField(
                controller: minController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Tồn tối thiểu'),
                validator: _validateQuantity,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: maxController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(labelText: 'Tồn tối đa'),
                validator: _validateQuantity,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () {
              if (!formKey.currentState!.validate()) return;
              if (double.parse(minController.text) >
                  double.parse(maxController.text)) {
                _notice(context, 'Tồn tối thiểu không thể lớn hơn tối đa.');
                return;
              }
              Navigator.pop(context, true);
            },
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
    if (save == true && mounted) {
      try {
        await ref
            .read(apiClientProvider)
            .dio
            .patch<Json>(
              '/api/ms/shelf/${textOf(row, 'product_id')}',
              data: {
                'min_qty': double.parse(minController.text),
                'max_qty': double.parse(maxController.text),
              },
            );
        if (mounted) {
          _notice(context, 'Đã cập nhật ngưỡng tồn kệ.');
          _reload();
        }
      } on DioException catch (error) {
        if (mounted) _notice(context, apiError(error));
      }
    }
    minController.dispose();
    maxController.dispose();
  }

  String? _validateQuantity(String? value) {
    final number = double.tryParse(value ?? '');
    if (number == null || number < 0) return 'Nhập số lượng hợp lệ.';
    return null;
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
        child: PageHeading(
          title: 'Tồn kho quầy kệ',
          subtitle: 'Theo dõi mức tồn, màu cảnh báo và hàng đang về kho.',
          trailing: Wrap(
            spacing: 2,
            children: [
              IconButton(
                tooltip: 'Làm mới',
                onPressed: _reload,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            SizedBox(
              width: 420,
              child: MaxidiSmartSearchBar(
                controller: _search,
                items: _cachedRows,
                onChanged: (_) {
                  _searchTimer?.cancel();
                  _searchTimer = Timer(
                    const Duration(milliseconds: 300),
                    _reload,
                  );
                },
                onSubmitted: (_) => _reload(),
                onSelected: (_) => _reload(),
              ),
            ),
            DropdownButton<String?>(
              value: _color,
              hint: const Text('Mọi trạng thái'),
              items: const [
                DropdownMenuItem(value: null, child: Text('Mọi trạng thái')),
                DropdownMenuItem(value: 'RED', child: Text('Đỏ · Cần nhập')),
                DropdownMenuItem(
                  value: 'YELLOW',
                  child: Text('Vàng · Sắp hết'),
                ),
                DropdownMenuItem(value: 'GREEN', child: Text('Xanh · Đủ hàng')),
              ],
              onChanged: (value) => setState(() {
                _color = value;
                _rows = _load();
              }),
            ),
            DropdownButton<String?>(
              value: _dispo,
              hint: const Text('Mọi nhóm Dispo'),
              items: [
                const DropdownMenuItem(
                  value: null,
                  child: Text('Mọi nhóm Dispo'),
                ),
                for (final code in _dispos)
                  DropdownMenuItem(value: code, child: Text('Dispo $code')),
              ],
              onChanged: (value) => setState(() {
                _dispo = value;
                _rows = _load();
              }),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      Expanded(
        child: FutureBuilder<List<Json>>(
          future: _rows,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return LoadError(
                message: apiError(snapshot.error!),
                onRetry: _reload,
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final rows = snapshot.data!;
            if (rows.isEmpty) {
              return const Center(child: Text('Không có dữ liệu tồn kệ.'));
            }
return ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.trackpad,
                },
              ),
              child: Scrollbar(
                controller: _vScroll,
                thumbVisibility: true,
                interactive: true,
                notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
                child: Scrollbar(
                  controller: _hScroll,
                  thumbVisibility: true,
                  interactive: true,
                  notificationPredicate: (n) =>
                      n.metrics.axis == Axis.horizontal,
                  child: SingleChildScrollView(
                    controller: _hScroll,
                    primary: false,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: SingleChildScrollView(
                      controller: _vScroll,
                      primary: false,
                      padding: const EdgeInsets.only(bottom: 16),
                      child: DataTable(
                        columnSpacing: 12,
                        horizontalMargin: 12,
                        headingRowHeight: 40,
                        dataRowMinHeight: 38,
                        dataRowMaxHeight: 44,
                        columns: const [
                          DataColumn(label: Text('Mã PLU')),
                          DataColumn(label: Text('Tên sản phẩm')),
                          DataColumn(label: Text('Dispo')),
                          DataColumn(label: Text('UoM')),
                          DataColumn(label: Text('Qty/UoM'), numeric: true),
                          DataColumn(label: Text('Tồn kệ'), numeric: true),
                          DataColumn(label: Text('Min/Max'), numeric: true),
                          DataColumn(label: Text('Giá bán'), numeric: true),
                          DataColumn(label: Text('Trạng thái')),
                          DataColumn(label: Text('%')),
                          DataColumn(label: Text('Đang về'), numeric: true),
                          DataColumn(label: Text('Cấu hình')),
                        ],
                        rows: [
                          for (final row in rows)
                            DataRow(
                              cells: [
                                DataCell(Text(textOf(row, 'plu'))),
                                DataCell(
                                  SizedBox(
                                    width: 200,
                                    child: Tooltip(
                                      message: textOf(
                                        row,
                                        'name',
                                        textOf(row, 'product_name'),
                                      ),
                                      child: Text(
                                        textOf(
                                          row,
                                          'name',
                                          textOf(row, 'product_name'),
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                ),
                                DataCell(Text(textOf(row, 'dispo_code'))),
                                DataCell(Text(textOf(row, 'uom'))),
                                DataCell(
                                  Text(
                                    numberOf(row, 'qty_per_uom', 1).toString(),
                                  ),
                                ),
                                DataCell(
                                  Text(numberOf(row, 'current_qty').toString()),
                                ),
                                DataCell(
                                  Text(
                                    '${numberOf(row, 'min_qty')} / ${numberOf(row, 'max_qty')}',
                                  ),
                                ),
                                DataCell(
                                  Text(money(numberOf(row, 'selling_price'))),
                                ),
                                DataCell(
                                  Chip(
                                    label: Text(textOf(row, 'status_color')),
                                    visualDensity: VisualDensity.compact,
                                    backgroundColor: _statusTint(
                                      textOf(row, 'status_color'),
                                    ),
                                  ),
                                ),
                                DataCell(
                                  SizedBox(
                                    width: 112,
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: ShelfStockBar(
                                            currentQty: numberOf(
                                              row,
                                              'current_qty',
                                            ),
                                            maxQty: numberOf(row, 'max_qty'),
                                            minQty: numberOf(row, 'min_qty'),
                                            inTransitQty: numberOf(
                                              row,
                                              'in_transit_qty',
                                            ),
                                            qtyPerUom: numberOf(
                                              row,
                                              'qty_per_uom',
                                              1,
                                            ),
                                            uom: textOf(row, 'uom'),
                                            status: textOf(row, 'status_color'),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          numberOf(row, 'max_qty') <= 0
                                              ? '—'
                                              : '${(numberOf(row, 'current_qty') / numberOf(row, 'max_qty') * 100).round()}%',
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    numberOf(row, 'in_transit_qty').toString(),
                                  ),
                                ),
                                DataCell(
                                  IconButton(
                                    tooltip: 'Sửa Min/Max',
                                    onPressed: () => _edit(row),
                                    icon: const Icon(Icons.tune),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ],
  );
}

Color _statusColor(String status) => switch (status) {
  'RED' => const Color(0xffc5393a),
  'YELLOW' => const Color(0xffd18a13),
  'GREEN' => const Color(0xff21865a),
  _ => const Color(0xff62716c),
};

Color _statusTint(String status) => _statusColor(status).withValues(alpha: .13);

class LegacyPosScreen extends ConsumerStatefulWidget {
  const LegacyPosScreen({super.key});

  @override
  ConsumerState<LegacyPosScreen> createState() => _LegacyPosScreenState();
}

class _LegacyPosScreenState extends ConsumerState<LegacyPosScreen> {
  static const _bankId = String.fromEnvironment('VIETQR_BANK_ID');
  static const _accountNo = String.fromEnvironment('VIETQR_ACCOUNT_NO');
  static const _accountName = String.fromEnvironment('VIETQR_ACCOUNT_NAME');

  final _search = TextEditingController();
  final _scannerFocus = FocusNode(debugLabel: 'Barcode scanner');
  final _scanBuffer = StringBuffer();
  Timer? _searchTimer;
  String? _dispo;
  String _payment = 'CASH';
  bool _loading = false;
  List<Json> _products = [];
  final Map<String, _CartLine> _cart = {};

  @override
  void initState() {
    super.initState();
    _loadProducts();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scannerFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _scannerFocus.dispose();
    _searchTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadProducts({String? search, String? dispo}) async {
    final filterDispo = dispo ?? _dispo;
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/ms/products',
            queryParameters: {
              if ((search ?? _search.text).trim().isNotEmpty)
                'search': (search ?? _search.text).trim(),
              if (filterDispo != null && filterDispo.isNotEmpty)
                'dispo_code': filterDispo,
            },
          );
      if (mounted) setState(() => _products = asJsonList(response.data));
    } on DioException catch (error) {
      if (mounted) _notice(context, apiError(error));
    }
  }

  Future<void> _lookup(String code, {required String mode}) async {
    final value = code.trim();
    if (value.isEmpty) return;
    final weighted = parseWeightedEan(value);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<Json>(
            '/api/ms/products/lookup',
            queryParameters: {'code': value},
          );
      final product = asJson(response.data);
      final qty = numberOf(product, 'weighed_qty', weighted?.quantity ?? 1);
      _addToCart(
        product,
        quantity: qty > 0 ? qty : 1,
        mode:
            product['scan_mode']?.toString() ??
            (weighted != null
                ? 'WEIGHT_TAG'
                : mode == 'HID_SCANNER'
                ? 'HID_SCANNER'
                : mode),
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) {
        await _loadProducts(search: value);
        if (mounted) {
          _notice(context, 'Không tìm thấy mã chính xác; đã tìm theo tên/PLU.');
        }
      } else {
        if (mounted) _notice(context, apiError(error));
      }
    }
  }

  void _addToCart(Json product, {double quantity = 1, String mode = 'PLU'}) {
    final id = textOf(product, 'id');
    final stock = numberOf(product, 'current_qty');
    if (id.isEmpty) return;
    final existing = _cart[id];
    final newQty = (existing?.quantity ?? 0) + quantity;
    if (stock <= 0 || newQty > stock) {
      _notice(
        context,
        'Tồn kệ không đủ. Hiện còn ${stock.toStringAsFixed(3)}.',
      );
      return;
    }
    setState(() {
      _cart[id] = _CartLine(product, newQty, mode);
    });
  }

  void _onScanKey(KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.enter) {
      final scanned = _scanBuffer.toString();
      _scanBuffer.clear();
      if (scanned.trim().isNotEmpty) {
        unawaited(_lookup(scanned, mode: 'HID_SCANNER'));
      }
      return;
    }
    if (event is KeyDownEvent && event.character != null) {
      _scanBuffer.write(event.character);
    }
  }

  Future<void> _openCamera() async {
    if (!kIsWeb &&
        defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      _notice(context, 'Quét camera được hỗ trợ trên Web và Android/iOS.');
      return;
    }
    final code = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * .72,
        child: MobileScanner(
          onDetect: (capture) {
            final value = capture.barcodes
                .map((barcode) => barcode.rawValue)
                .whereType<String>()
                .firstOrNull;
            if (value != null && context.mounted) {
              Navigator.of(context).pop(value);
            }
          },
        ),
      ),
    );
    if (code != null && mounted) await _lookup(code, mode: 'BARCODE');
  }

  double get _total => _cart.values.fold(
    0,
    (sum, line) =>
        sum + numberOf(line.product, 'selling_price') * line.quantity,
  );

  Future<void> _checkout() async {
    if (_cart.isEmpty) return;
    if (_payment == 'VIETQR' && (_bankId.isEmpty || _accountNo.isEmpty)) {
      _notice(
        context,
        'Thiếu cấu hình VIETQR_BANK_ID và VIETQR_ACCOUNT_NO cho cửa hàng.',
      );
      return;
    }
    if (_payment == 'VIETQR' && _total.round() <= 0) {
      _notice(context, 'Tổng thanh toán VietQR phải lớn hơn 0 đồng.');
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xác nhận thanh toán'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Tổng thanh toán: ${money(_total)}'),
              const SizedBox(height: 8),
              Text(
                'Phương thức: ${_payment == 'CASH' ? 'Tiền mặt' : 'VietQR'}',
              ),
              if (_payment == 'VIETQR') ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: 210,
                  child: QrImageView(
                    data: buildVietQrPayload(
                      bankId: _bankId,
                      accountNo: _accountNo,
                      accountName: _accountName,
                      amount: _total.round(),
                    ),
                    size: 210,
                  ),
                ),
                Text(
                  _accountName.isEmpty ? _accountNo : _accountName,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Quay lại'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Tạo hóa đơn'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() => _loading = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/ms/sales',
            data: {
              'payment_method': _payment,
              'items': _cart.values
                  .map(
                    (line) => {
                      'product_id': textOf(line.product, 'id'),
                      'qty': line.quantity,
                      'scan_mode': line.scanMode,
                    },
                  )
                  .toList(),
            },
          );
      final receipt = asJson(response.data);
      setState(_cart.clear);
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Thanh toán thành công'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Mã hóa đơn: ${textOf(receipt, 'order_code')}'),
                Text('Tổng tiền: ${money(numberOf(receipt, 'total_amount'))}'),
                Text('Phương thức: ${textOf(receipt, 'payment_method')}'),
              ],
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Hoàn tất'),
              ),
            ],
          ),
        );
      }
      await _loadProducts();
    } on DioException catch (error) {
      if (mounted) _notice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => KeyboardListener(
    focusNode: _scannerFocus,
    onKeyEvent: _onScanKey,
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const PageHeading(
            title: 'Bán hàng POS',
            subtitle:
                'Quét mã bằng đầu đọc USB/Bluetooth, camera hoặc nhập PLU.',
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (_) {
                    _searchTimer?.cancel();
                    _searchTimer = Timer(
                      const Duration(milliseconds: 350),
                      () => _loadProducts(),
                    );
                  },
                  onSubmitted: (value) => _lookup(value, mode: 'PLU'),
                  decoration: InputDecoration(
                    hintText: 'Quét mã vạch hoặc tìm PLU / tên sản phẩm',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: IconButton(
                      tooltip: 'Quét bằng camera',
                      onPressed: _openCamera,
                      icon: const Icon(Icons.qr_code_scanner),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: _openCamera,
                icon: const Icon(Icons.photo_camera_outlined),
                label: const Text('Camera'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth > 900;
                final products = _productPicker();
                final cart = _cartPanel();
                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 6, child: products),
                      const SizedBox(width: 16),
                      Expanded(flex: 4, child: cart),
                    ],
                  );
                }
                return Column(
                  children: [
                    Expanded(flex: 6, child: products),
                    const SizedBox(height: 12),
                    Expanded(flex: 4, child: cart),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    ),
  );

  Widget _productPicker() {
    final categories =
        _products
            .map((product) => textOf(product, 'dispo_code'))
            .where((code) => code.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    return Column(
      children: [
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: const Text('Tất cả'),
                  selected: _dispo == null,
                  onSelected: (_) {
                    setState(() => _dispo = null);
                    _loadProducts(dispo: '');
                  },
                ),
              ),
              for (final code in categories)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('Dispo $code'),
                    selected: _dispo == code,
                    onSelected: (_) {
                      setState(() => _dispo = code);
                      _loadProducts(dispo: code);
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: _products.isEmpty
              ? const Center(child: Text('Nhập PLU hoặc tên để tìm sản phẩm.'))
              : GridView.builder(
                  itemCount: _products.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: MediaQuery.sizeOf(context).width > 1100
                        ? 3
                        : MediaQuery.sizeOf(context).width > 700
                        ? 2
                        : 1,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    childAspectRatio: 2.7,
                  ),
                  itemBuilder: (context, index) {
                    final product = _products[index];
                    return Card(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: () => _addToCart(product),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                '${textOf(product, 'plu')} · ${textOf(product, 'name')}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '${money(numberOf(product, 'selling_price'))} · Còn ${numberOf(product, 'current_qty')}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _cartPanel() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Giỏ hàng',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
              ),
              Text('${_cart.length} mã'),
            ],
          ),
          const Divider(height: 22),
          Expanded(
            child: _cart.isEmpty
                ? const Center(
                    child: Text('Quét hoặc chọn sản phẩm để bắt đầu.'),
                  )
                : ListView(
                    children: [
                      for (final entry in _cart.entries)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            textOf(entry.value.product, 'name'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${entry.value.quantity} × ${money(numberOf(entry.value.product, 'selling_price'))}',
                          ),
                          trailing: IconButton(
                            onPressed: () =>
                                setState(() => _cart.remove(entry.key)),
                            icon: const Icon(Icons.close),
                          ),
                        ),
                    ],
                  ),
          ),
          Text('Thanh toán', style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Tiền mặt'),
                selected: _payment == 'CASH',
                onSelected: (_) => setState(() => _payment = 'CASH'),
              ),
              ChoiceChip(
                label: const Text('VietQR'),
                selected: _payment == 'VIETQR',
                onSelected: (_) => setState(() => _payment = 'VIETQR'),
              ),
            ],
          ),
          if (_payment == 'VIETQR' && (_bankId.isEmpty || _accountNo.isEmpty))
            const Text(
              'Cần cấu hình VIETQR_BANK_ID và VIETQR_ACCOUNT_NO để tạo QR.',
              style: TextStyle(color: Color(0xffa45a00), fontSize: 12),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Tổng',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              Text(
                money(_total),
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _loading || _cart.isEmpty ? null : _checkout,
            icon: const Icon(Icons.receipt_long),
            label: Text(_loading ? 'Đang xử lý…' : 'Thanh toán'),
          ),
        ],
      ),
    ),
  );
}

class _CartLine {
  const _CartLine(this.product, this.quantity, this.scanMode);

  final Json product;
  final double quantity;
  final String scanMode;
}

class ShelfAuditScreen extends ConsumerStatefulWidget {
  const ShelfAuditScreen({super.key});

  @override
  ConsumerState<ShelfAuditScreen> createState() => _ShelfAuditScreenState();
}

class _ShelfAuditScreenState extends ConsumerState<ShelfAuditScreen> {
  final _picker = ImagePicker();
  final _count = TextEditingController();
  final _search = TextEditingController();
  final _note = TextEditingController();
  Uint8List? _imageBytes;
  String? _imageDataUri;
  String? _imageName;
  String? _productId;
  String? _dispo;
  bool _sync = false;
  bool _busy = false;
  List<Json> _products = [];
  List<String> _dispos = [];
  late Future<List<Json>> _history;

  @override
  void initState() {
    super.initState();
    _history = _loadHistory();
    _loadProducts();
  }

  @override
  void dispose() {
    _count.dispose();
    _search.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _loadProducts() async {
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/ms/products',
            queryParameters: {
              if (_search.text.trim().isNotEmpty) 'search': _search.text.trim(),
              if (_dispo != null) 'dispo_code': _dispo,
            },
          );
      final products = asJsonList(response.data);
      if (mounted) {
        setState(() {
          _products = products;
          if (_dispos.isEmpty) {
            _dispos =
                products
                    .map((product) => textOf(product, 'dispo_code'))
                    .where((code) => code.isNotEmpty)
                    .toSet()
                    .toList()
                  ..sort();
          }
          if (_productId != null &&
              products.every((product) => product['id'] != _productId)) {
            _productId = null;
          }
        });
      }
    } on DioException catch (error) {
      if (mounted) _notice(context, apiError(error));
    }
  }

  Future<List<Json>> _loadHistory() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<List<dynamic>>('/api/ms/shelf-audit');
    return asJsonList(response.data);
  }

  Future<void> _pickImage(ImageSource source) async {
    if (!kIsWeb &&
        defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.macOS) {
      _notice(context, 'Chọn ảnh được hỗ trợ trên Web, Android, iOS và macOS.');
      return;
    }
    if (source == ImageSource.camera &&
        !kIsWeb &&
        defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      _notice(context, 'Chụp ảnh được hỗ trợ trên Web và Android/iOS.');
      return;
    }
    try {
      final file = await _picker.pickImage(
        source: source,
        imageQuality: 75,
        maxWidth: 1600,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      final encoded = base64Encode(bytes);
      final mime =
          file.mimeType ??
          (file.name.toLowerCase().endsWith('.png')
              ? 'image/png'
              : 'image/jpeg');
      if (encoded.length + mime.length + 20 > 3000000) {
        _notice(context, 'Ảnh vượt quá giới hạn 3 MB của API kiểm kê.');
        return;
      }
      if (!const ['image/png', 'image/jpeg', 'image/webp'].contains(mime)) {
        _notice(context, 'Ảnh phải ở định dạng PNG, JPEG hoặc WebP.');
        return;
      }
      setState(() {
        _imageBytes = bytes;
        _imageDataUri = 'data:$mime;base64,$encoded';
        _imageName = file.name;
      });
    } on PlatformException catch (error) {
      if (mounted) {
        _notice(context, error.message ?? 'Không thể mở thư viện ảnh.');
      }
    }
  }

  Future<void> _submit() async {
    final qty = double.tryParse(_count.text);
    if (_productId == null || qty == null || qty < 0) {
      _notice(context, 'Chọn sản phẩm và nhập số lượng hợp lệ.');
      return;
    }
    setState(() => _busy = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/ms/shelf-audit/analyze',
            data: {
              'product_id': _productId,
              'counted_qty': qty,
              'method': _imageDataUri == null ? 'MANUAL' : 'CV_CAMERA',
              if (_imageDataUri != null) 'image_url': _imageDataUri,
              if (_note.text.trim().isNotEmpty)
                'detected_boxes_json': {'operator_note': _note.text.trim()},
              'sync_inventory': _sync,
            },
          );
      final result = asJson(response.data);
      if (mounted) {
        _notice(context, textOf(result, 'message', 'Đã lưu kiểm kê.'));
        setState(() {
          _history = _loadHistory();
          _count.clear();
          _note.clear();
        });
      }
    } on DioException catch (error) {
      if (mounted) _notice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      const PageHeading(
        title: 'Kiểm kê quầy kệ',
        subtitle:
            'Chụp ảnh làm bằng chứng, xác nhận số lượng và tùy chọn đồng bộ tồn.',
      ),
      sectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Ảnh chỉ là bằng chứng kiểm kê: API hiện ghi nhận số lượng do nhân viên xác nhận, chưa tự suy luận số lượng bằng AI.',
              style: TextStyle(color: Color(0xff8a5600)),
            ),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) => Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  SizedBox(
                    width: constraints.maxWidth > 540
                        ? 420
                        : constraints.maxWidth,
                    child: TextField(
                      controller: _search,
                      onSubmitted: (_) => _loadProducts(),
                      decoration: InputDecoration(
                        labelText: 'Tìm PLU / sản phẩm',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: IconButton(
                          onPressed: _loadProducts,
                          icon: const Icon(Icons.search),
                        ),
                      ),
                    ),
                  ),
                  DropdownButton<String?>(
                    value: _dispo,
                    hint: const Text('Mọi Dispo'),
                    items: [
                      const DropdownMenuItem(
                        value: null,
                        child: Text('Mọi Dispo'),
                      ),
                      for (final code in _dispos)
                        DropdownMenuItem(
                          value: code,
                          child: Text('Dispo $code'),
                        ),
                    ],
                    onChanged: (value) {
                      setState(() => _dispo = value);
                      _loadProducts();
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _productId,
              decoration: const InputDecoration(labelText: 'Sản phẩm'),
              items: [
                for (final product in _products)
                  DropdownMenuItem(
                    value: textOf(product, 'id'),
                    child: Text(
                      '${textOf(product, 'plu')} · ${textOf(product, 'name')} · Dispo ${textOf(product, 'dispo_code')}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) => setState(() => _productId = value),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: 210,
                  child: TextField(
                    controller: _count,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(labelText: 'SL xác nhận'),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => _pickImage(ImageSource.camera),
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: const Text('Chụp ảnh'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _pickImage(ImageSource.gallery),
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(_imageName ?? 'Chọn ảnh'),
                ),
              ],
            ),
            if (_imageBytes != null) ...[
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.memory(
                  _imageBytes!,
                  height: 180,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Ghi chú kiểm kê (không bắt buộc)',
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _sync,
              onChanged: (value) => setState(() => _sync = value),
              title: const Text('Đồng bộ tồn kệ theo số lượng đã đếm'),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _busy ? null : _submit,
                icon: const Icon(Icons.fact_check_outlined),
                label: Text(_busy ? 'Đang lưu…' : 'Lưu kết quả kiểm kê'),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 22),
      Text('Lịch sử kiểm kê', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      FutureBuilder<List<Json>>(
        future: _history,
        builder: (context, snapshot) {
          if (snapshot.hasError) return Text(apiError(snapshot.error!));
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          return Column(
            children: [
              for (final row in snapshot.data!)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.fact_check_outlined),
                    title: Text(
                      '${textOf(row, 'plu')} · ${textOf(row, 'product_name')}',
                    ),
                    subtitle: Text(
                      'Đếm: ${numberOf(row, 'counted_qty')} · ${textOf(row, 'method')}',
                    ),
                    trailing: Text(formatDateTimeVn(textOf(row, 'created_at'))),
                  ),
                ),
            ],
          );
        },
      ),
    ],
  );
}

class InboundScreen extends StatefulWidget {
  const InboundScreen({super.key});

  @override
  State<InboundScreen> createState() => _InboundScreenState();
}

class _InboundScreenState extends State<InboundScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _ordersTabKey = GlobalKey<_WarehouseOrdersTabState>();

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
        child: PageHeading(
          title: 'Dự báo & đơn kho',
          subtitle:
              'Đặt bổ sung theo dự báo backend và kiểm nhận khi xe giao hàng.',
          trailing: IconButton(
            tooltip: 'Làm mới trang',
            onPressed: () => setState(() {}),
            icon: const Icon(Icons.refresh),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
        child: Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            onPressed: () async {
              final created = await showDialog<bool>(
                context: context,
                builder: (_) => const _CreateWarehouseOrderDialog(),
              );
              if (created == true && mounted) {
                _ordersTabKey.currentState?._reload();
                _tabs.animateTo(1);
              }
            },
            icon: const Icon(Icons.add_shopping_cart_outlined),
            label: const Text('Tạo đơn đặt hàng mới'),
          ),
        ),
      ),
      TabBar(
        controller: _tabs,
        tabs: const [
          Tab(text: 'Dự báo & đặt hàng'),
          Tab(text: 'Đơn đang về & kiểm nhận'),
        ],
      ),
      Expanded(
        child: TabBarView(
          controller: _tabs,
          children: [
            const _ForecastTab(),
            _WarehouseOrdersTab(key: _ordersTabKey),
          ],
        ),
      ),
    ],
  );
}

class _CreateWarehouseOrderDialog extends ConsumerStatefulWidget {
  const _CreateWarehouseOrderDialog();

  @override
  ConsumerState<_CreateWarehouseOrderDialog> createState() =>
      _CreateWarehouseOrderDialogState();
}

class _CreateWarehouseOrderDialogState
    extends ConsumerState<_CreateWarehouseOrderDialog> {
  final _search = TextEditingController();
  final _orderPlu = TextEditingController();
  final _orderUom = TextEditingController();
  final _orderQty = TextEditingController();
  final _orderQtyFocus = FocusNode();
  final Map<String, int> _quantities = {};
  late Future<List<Json>> _products;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _products = _loadProducts();
  }

  @override
  void dispose() {
    _search.dispose();
    _orderPlu.dispose();
    _orderUom.dispose();
    _orderQty.dispose();
    _orderQtyFocus.dispose();
    super.dispose();
  }

  Future<List<Json>> _loadProducts() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<List<dynamic>>(
          '/api/ms/products',
          queryParameters: const {'all': true},
        );
    return asJsonList(response.data);
  }

  int _leadTimeDays(Json product) {
    final configured = numberOf(product, 'lead_time_days').toInt();
    if (configured > 0) return configured;
    return textOf(product, 'dispo_code') == '19' ? 4 : 2;
  }

  String _expectedDeliveryDate(List<Json> products) {
    var days = 2;
    for (final product in products) {
      if (_quantities.containsKey(textOf(product, 'id'))) {
        final leadTime = _leadTimeDays(product);
        if (leadTime > days) days = leadTime;
      }
    }
    final date = DateTime.now().add(Duration(days: days));
    return formatDateVn(date.toIso8601String());
  }

  Future<void> _submit() async {
    if (_quantities.isEmpty ||
        _quantities.values.any((quantity) => quantity < 1)) {
      _notice(context, 'Chọn sản phẩm và nhập số thùng hợp lệ.');
      return;
    }
    setState(() => _sending = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/ms/warehouse-orders',
            data: {
              'note': 'Đặt hàng chủ động',
              'items': _quantities.entries
                  .map(
                    (entry) => {
                      'product_id': entry.key,
                      'ordered_uom_qty': entry.value,
                    },
                  )
                  .toList(),
            },
          );
      if (mounted) {
        _notice(
          context,
          'Đã gửi đơn ${textOf(asJson(response.data), 'po_code')} về kho.',
        );
        Navigator.of(context).pop(true);
      }
    } on DioException catch (error) {
      if (mounted) _notice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: SizedBox(
          width: screenSize.width * .94,
          height: screenSize.height * .84,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Tạo đơn đặt hàng mới',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Đóng',
                      onPressed: _sending ? null : () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                FutureBuilder<List<Json>>(
                  future: _products,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Expanded(
                        child: Center(
                          child: TextButton.icon(
                            onPressed: () =>
                                setState(() => _products = _loadProducts()),
                            icon: const Icon(Icons.refresh),
                            label: const Text(
                              'Không tải được sản phẩm. Thử lại',
                            ),
                          ),
                        ),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const Expanded(
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    final allProducts = snapshot.data!;
                    final products = allProducts
                        .where(
                          (product) =>
                              _quantities.containsKey(textOf(product, 'id')),
                        )
                        .toList();
                    void updateUom(String plu) {
                      final matching = allProducts.where(
                        (product) => textOf(product, 'plu') == plu.trim(),
                      );
                      _orderUom.text = matching.isEmpty
                          ? ''
                          : textOf(matching.first, 'uom');
                    }

                    void addLine() {
                      final matching = allProducts.where(
                        (product) =>
                            textOf(product, 'plu') == _orderPlu.text.trim(),
                      );
                      final quantity = int.tryParse(_orderQty.text.trim());
                      if (matching.isEmpty ||
                          quantity == null ||
                          quantity <= 0 ||
                          quantity > 1000000) {
                        _notice(
                          context,
                          'Chọn PLU và nhập số thùng nguyên từ 1 đến 1.000.000.',
                        );
                        return;
                      }
                      final id = textOf(matching.first, 'id');
                      if (_quantities.containsKey(id)) {
                        _notice(
                          context,
                          'Sản phẩm đã có trong đơn; hãy sửa số thùng ở dòng bên dưới.',
                        );
                        return;
                      }
                      if (_quantities.length >= 500) {
                        _notice(context, 'Mỗi đơn tối đa 500 sản phẩm.');
                        return;
                      }
                      setState(() {
                        _quantities[id] = quantity;
                        _search.clear();
                        _orderPlu.clear();
                        _orderUom.clear();
                        _orderQty.clear();
                      });
                    }

                    return Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          MaxidiSmartSearchBar(
                            controller: _search,
                            items: allProducts,
                            hintText: 'Tìm tên sản phẩm / mã PLU',
                            onSelected: (product) {
                              _orderPlu.text = textOf(product, 'plu');
                              updateUom(_orderPlu.text);
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (mounted) _orderQtyFocus.requestFocus();
                              });
                            },
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              SizedBox(
                                width: 140,
                                child: TextField(
                                  controller: _orderPlu,
                                  onChanged: updateUom,
                                  decoration: const InputDecoration(
                                    labelText: 'Mã PLU',
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 120,
                                child: TextField(
                                  controller: _orderUom,
                                  readOnly: true,
                                  decoration: const InputDecoration(
                                    labelText: 'Đơn vị',
                                    filled: true,
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 120,
                                child: TextField(
                                  controller: _orderQty,
                                  focusNode: _orderQtyFocus,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                  ],
                                  onSubmitted: (_) => addLine(),
                                  decoration: const InputDecoration(
                                    labelText: 'Số thùng',
                                  ),
                                ),
                              ),
                              OutlinedButton(
                                onPressed: _sending ? null : addLine,
                                child: const Text('Thêm dòng'),
                              ),
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              'Giao dự kiến: ${_expectedDeliveryDate(allProducts)} · '
                              '${_quantities.length} sản phẩm đã chọn',
                            ),
                          ),
                          Expanded(
                            child: products.isEmpty
                                ? const Center(
                                    child: Text('Chưa có sản phẩm trong đơn.'),
                                  )
                                : ListView.builder(
                                    itemCount: products.length,
                                    itemBuilder: (context, index) {
                                      final product = products[index];
                                      final id = textOf(product, 'id');
                                      final quantity = _quantities[id];
                                      return ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        leading: Checkbox(
                                          value: quantity != null,
                                          onChanged: _sending
                                              ? null
                                              : (selected) => setState(() {
                                                  if (selected == true) {
                                                    if (_quantities.length >=
                                                        500) {
                                                      _notice(
                                                        context,
                                                        'Mỗi đơn tối đa 500 sản phẩm.',
                                                      );
                                                      return;
                                                    }
                                                    _quantities[id] = 1;
                                                  } else {
                                                    _quantities.remove(id);
                                                  }
                                                }),
                                        ),
                                        title: Text(
                                          '${textOf(product, 'plu')} · ${textOf(product, 'name')}',
                                        ),
                                        subtitle: Text(
                                          'Dispo ${textOf(product, 'dispo_code')} · '
                                          '${qtyPerUom(product)} sản phẩm/${textOf(product, 'uom', 'thùng')}',
                                        ),
                                        trailing: quantity == null
                                            ? null
                                            : SizedBox(
                                                width: 118,
                                                child: TextFormField(
                                                  key: ValueKey(id),
                                                  initialValue: '$quantity',
                                                  enabled: !_sending,
                                                  keyboardType:
                                                      TextInputType.number,
                                                  inputFormatters: [
                                                    FilteringTextInputFormatter
                                                        .digitsOnly,
                                                  ],
                                                  onChanged: (value) =>
                                                      setState(
                                                        () => _quantities[id] =
                                                            int.tryParse(
                                                              value,
                                                            ) ??
                                                            0,
                                                      ),
                                                  decoration: InputDecoration(
                                                    labelText: 'Số thùng',
                                                    suffixText: textOf(
                                                      product,
                                                      'uom',
                                                      'thùng',
                                                    ),
                                                    isDense: true,
                                                  ),
                                                ),
                                              ),
                                      );
                                    },
                                  ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _sending ? null : _submit,
                  icon: _sending
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_outlined),
                  label: Text(_sending ? 'Đang gửi…' : 'Gửi đơn về kho'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ForecastTab extends ConsumerStatefulWidget {
  const _ForecastTab();

  @override
  ConsumerState<_ForecastTab> createState() => _ForecastTabState();
}

class _ForecastTabState extends ConsumerState<_ForecastTab> {
  late Future<List<Json>> _forecasts;
  final _search = TextEditingController();
  final Set<String> _selected = {};
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _forecasts = _load();
  }

  Future<List<Json>> _load() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .post<List<dynamic>>('/api/ms/forecast', data: const {});
    return asJsonList(response.data);
  }

  void _reload() => setState(() => _forecasts = _load());

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _placeOrder(List<Json> rows) async {
    final items = rows
        .where((row) => _selected.contains(textOf(row, 'product_id')))
        .map(
          (row) => {
            'product_id': textOf(row, 'product_id'),
            'ordered_uom_qty': numberOf(row, 'suggested_uom_qty').ceil(),
          },
        )
        .where((row) => (row['ordered_uom_qty'] as int) > 0)
        .toList();
    if (items.isEmpty) {
      _notice(context, 'Chọn ít nhất một mã có gợi ý đặt hàng.');
      return;
    }
    setState(() => _sending = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/ms/warehouse-orders',
            data: {'note': 'Đặt hàng theo dự báo tồn kho', 'items': items},
          );
      if (mounted) {
        _notice(
          context,
          'Đã gửi đơn ${textOf(asJson(response.data), 'po_code')} về kho.',
        );
        _selected.clear();
        _reload();
      }
    } on DioException catch (error) {
      if (mounted) _notice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Json>>(
    future: _forecasts,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final rows = snapshot.data!;
      final reorder =
          rows.where((row) => numberOf(row, 'suggested_uom_qty') > 0).toList()
            ..sort((a, b) {
              final aLow = numberOf(a, 'current_qty') < numberOf(a, 'min_qty');
              final bLow = numberOf(b, 'current_qty') < numberOf(b, 'min_qty');
              if (aLow != bLow) return aLow ? -1 : 1;
              return textOf(a, 'plu').compareTo(textOf(b, 'plu'));
            });
      final query = normalizeVietnamese(_search.text.trim());
      final visible = reorder.where((row) {
        if (query.isEmpty) return true;
        return normalizeVietnamese(
          [
            row['plu'],
            row['product_name'],
            row['name'],
            row['barcode'],
            row['dispo_code'],
          ].whereType<Object>().join(' '),
        ).contains(query);
      }).toList();
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: Column(
              children: [
                MaxidiSmartSearchBar(
                  controller: _search,
                  items: reorder,
                  onChanged: (_) => setState(() {}),
                  onSelected: (row) =>
                      setState(() => _selected.add(textOf(row, 'product_id'))),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${visible.length}/${reorder.length} mã đề xuất · thời gian giao theo Dispo',
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => setState(() {
                        final visibleIds = visible
                            .map((row) => textOf(row, 'product_id'))
                            .toSet();
                        final allSelected =
                            visibleIds.isNotEmpty &&
                            visibleIds.every(_selected.contains);
                        if (allSelected) {
                          _selected.removeAll(visibleIds);
                        } else {
                          _selected.addAll(visibleIds);
                        }
                      }),
                      icon: const Icon(Icons.select_all),
                      label: const Text('Chọn kết quả'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _sending || reorder.isEmpty
                          ? null
                          : () => _placeOrder(reorder),
                      icon: const Icon(Icons.send_outlined),
                      label: Text(
                        _sending
                            ? 'Đang gửi…'
                            : 'Đặt ${_selected.length} mã về kho',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: visible.isEmpty
                ? const Center(child: Text('Hiện chưa có mã nào cần bổ sung.'))
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowHeight: 40,
                        dataRowMinHeight: 38,
                        dataRowMaxHeight: 44,
                        columns: const [
                          DataColumn(label: Text('Chọn')),
                          DataColumn(label: Text('PLU')),
                          DataColumn(label: Text('Sản phẩm')),
                          DataColumn(label: Text('Dispo')),
                          DataColumn(label: Text('Tồn'), numeric: true),
                          DataColumn(label: Text('Max'), numeric: true),
                          DataColumn(label: Text('Đang về'), numeric: true),
                          DataColumn(label: Text('Quy cách')),
                          DataColumn(label: Text('Đề xuất'), numeric: true),
                          DataColumn(label: Text('Giao dự kiến')),
                        ],
                        rows: [
                          for (final row in visible)
                            DataRow(
                              color: WidgetStatePropertyAll(
                                numberOf(row, 'current_qty') <
                                        numberOf(row, 'min_qty')
                                    ? const Color(0xffffebee)
                                    : Colors.transparent,
                              ),
                              selected: _selected.contains(
                                textOf(row, 'product_id'),
                              ),
                              onSelectChanged: (value) => setState(() {
                                final id = textOf(row, 'product_id');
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
                                      textOf(row, 'product_id'),
                                    ),
                                    onChanged: (value) => setState(() {
                                      final id = textOf(row, 'product_id');
                                      if (value == true) {
                                        _selected.add(id);
                                      } else {
                                        _selected.remove(id);
                                      }
                                    }),
                                  ),
                                ),
                                DataCell(Text(textOf(row, 'plu'))),
                                DataCell(
                                  Text(
                                    textOf(
                                      row,
                                      'product_name',
                                      textOf(row, 'name'),
                                    ),
                                  ),
                                ),
                                DataCell(Text(textOf(row, 'dispo_code'))),
                                DataCell(
                                  Text(numberOf(row, 'current_qty').toString()),
                                ),
                                DataCell(
                                  Text(numberOf(row, 'max_qty').toString()),
                                ),
                                DataCell(
                                  Text(
                                    numberOf(row, 'in_transit_qty').toString(),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${qtyPerUom(row)} ${textOf(row, 'uom', 'thùng')}',
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    '${numberOf(row, 'suggested_uom_qty').ceil()} ${textOf(row, 'uom', 'thùng')}',
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    formatDateVn(
                                      DateTime.now()
                                          .add(
                                            Duration(
                                              days: numberOf(
                                                row,
                                                'lead_time_days',
                                              ).toInt(),
                                            ),
                                          )
                                          .toIso8601String(),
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
      );
    },
  );
}

class _WarehouseOrdersTab extends ConsumerStatefulWidget {
  const _WarehouseOrdersTab({super.key});

  @override
  ConsumerState<_WarehouseOrdersTab> createState() =>
      _WarehouseOrdersTabState();
}

class _WarehouseOrdersTabState extends ConsumerState<_WarehouseOrdersTab> {
  late Future<WarehouseOrderListResult> _orders;
  String _status = '';

  @override
  void initState() {
    super.initState();
    _orders = _load();
  }

  Future<WarehouseOrderListResult> _load() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<List<dynamic>>('/api/ms/warehouse-orders');
    return WarehouseOrderListResult(
      asJsonList(response.data),
      deliveryMigrationRequired(response),
    );
  }

  void _reload() => setState(() => _orders = _load());

  Future<void> _receive(Json order) async {
    final api = ref.read(apiClientProvider).dio;
    try {
      final response = await api.get<Json>(
        '/api/ms/warehouse-orders/${textOf(order, 'id')}',
      );
      final detail = asJson(response.data);
      final items = asJsonList(detail['items']);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) =>
            _ReceiveDialog(order: detail, lines: items, onSaved: _reload),
      );
    } on DioException catch (error) {
      if (mounted) _notice(context, apiError(error));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<WarehouseOrderListResult>(
    future: _orders,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final rows = snapshot.data!.orders
          .where(
            (row) =>
                _status.isEmpty ||
                textOf(row, 'status') == _status ||
                (_status == 'IN_TRANSIT' &&
                    textOf(row, 'status') == 'SENT_TO_WH') ||
                (_status == 'RECEIVED_OK' &&
                    textOf(row, 'status') == 'RECEIVED_ISSUE'),
          )
          .toList();
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (snapshot.data!.migrationRequired)
            const WarehouseDeliveryWarning(),
          DropdownButton<String>(
            value: _status,
            items: [
              const DropdownMenuItem(
                value: '',
                child: Text('Tất cả trạng thái'),
              ),
              for (final status in [
                'PENDING',
                'APPROVED',
                'IN_TRANSIT',
                'DELIVERED',
                'RECEIVED_OK',
                'REJECTED',
                'CANCELLED',
              ])
                DropdownMenuItem(
                  value: status,
                  enabled:
                      status != 'DELIVERED' ||
                      !snapshot.data!.migrationRequired,
                  child: Text(warehouseStatusVn(status)),
                ),
            ],
            onChanged: (value) => setState(() => _status = value ?? ''),
          ),
          if (rows.isEmpty)
            const ListTile(title: Text('Không có đơn hàng phù hợp.')),
          const Text('Nhấn đúp vào dòng để xem chi tiết'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columns: const [
                DataColumn(label: Text('Đơn hàng')),
                DataColumn(label: Text('Ngày đặt')),
                DataColumn(label: Text('Giao dự kiến')),
                DataColumn(label: Text('Dòng hàng')),
                DataColumn(label: Text('Trạng thái')),
                DataColumn(label: Text('Kiểm nhận')),
              ],
              rows: [
                for (final row in rows)
                  DataRow(
                    cells: [
                      for (final value in [
                        textOf(row, 'po_code'),
                        formatDateVn(textOf(row, 'order_date')),
                        formatDateVn(textOf(row, 'expected_delivery_date')),
                        numberOf(row, 'item_count').toInt().toString(),
                        textOf(row, 'status') == 'DELIVERED' &&
                                row['received_at'] == null
                            ? 'Đã giao · Chưa kiểm nhận'
                            : warehouseStatusVn(textOf(row, 'status')),
                      ])
                        DataCell(
                          Text(value),
                          onDoubleTap: () => showWarehouseOrderDetails(
                            context,
                            ref.read(apiClientProvider).dio,
                            '/api/ms/warehouse-orders/${textOf(row, 'id')}',
                          ),
                        ),
                      DataCell(
                        FilledButton.tonal(
                          onPressed: const [
                            'IN_TRANSIT',
                            'SENT_TO_WH',
                            'SHIPPING',
                            'DELIVERED',
                            'RECEIVED_OK',
                            'RECEIVED_ISSUE',
                          ].contains(textOf(row, 'status'))
                              ? () => _receive(row)
                              : null,
                          child: Text(
                            const [
                              'RECEIVED_OK',
                              'RECEIVED_ISSUE',
                            ].contains(textOf(row, 'status'))
                                ? 'Báo sai sót'
                                : 'Kiểm nhận',
                          ),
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
  );
}

class _ReceiveDialog extends ConsumerStatefulWidget {
  const _ReceiveDialog({
    required this.order,
    required this.lines,
    required this.onSaved,
  });

  final Json order;
  final List<Json> lines;
  final VoidCallback onSaved;

  @override
  ConsumerState<_ReceiveDialog> createState() => _ReceiveDialogState();
}

class _ReceiveDialogState extends ConsumerState<_ReceiveDialog> {
  final _note = TextEditingController();
  final _evidenceUrl = TextEditingController();
  final Map<String, TextEditingController> _received = {};
  final Map<String, TextEditingController> _damaged = {};
  final Map<String, TextEditingController> _lineNotes = {};
  bool _busy = false;

  bool get _isDiscrepancyMode => textOf(widget.order, 'status') == 'RECEIVED_OK';
  bool get _isPendingReview => textOf(widget.order, 'status') == 'RECEIVED_ISSUE';

  @override
  void initState() {
    super.initState();
    for (final line in widget.lines) {
      final id = textOf(line, 'product_id');
      final actual = numberOf(line, 'actual_received_retail_qty');
      final expected = numberOf(line, 'expected_retail_qty');
      final initial = actual > 0 ? actual : expected;
      final formatted = initial.truncateToDouble() == initial
          ? initial.toInt().toString()
          : initial.toString();
      _received[id] = TextEditingController(text: formatted);
      _damaged[id] = TextEditingController(text: '0');
      _lineNotes[id] = TextEditingController();
    }
  }

  @override
  void dispose() {
    _note.dispose();
    _evidenceUrl.dispose();
    for (final controller in [
      ..._received.values,
      ..._damaged.values,
      ..._lineNotes.values,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final evidence = _evidenceUrl.text.trim();
    if (evidence.isNotEmpty && Uri.tryParse(evidence)?.hasScheme != true) {
      _notice(context, 'Ảnh chứng từ cần là URL hợp lệ.');
      return;
    }

    if (_isPendingReview) {
      _notice(context, 'Đơn này đang có phiếu báo sai sót chờ Admin duyệt.');
      return;
    }

    if (_isDiscrepancyMode) {
      final missingItems = <Json>[];
      for (final line in widget.lines) {
        final id = textOf(line, 'product_id');
        final missing = double.tryParse(_damaged[id]!.text.trim());
        if (missing == null || missing < 0) {
          _notice(context, 'SL thiếu / hư hỏng phải là số không âm.');
          return;
        }
        if (missing > 0) {
          missingItems.add({
            'product_id': id,
            'missing_qty': missing,
            if (_lineNotes[id]!.text.trim().isNotEmpty)
              'note': _lineNotes[id]!.text.trim(),
          });
        }
      }
      if (missingItems.isEmpty) {
        _notice(context, 'Nhập SL thiếu / hư hỏng > 0 cho ít nhất 1 sản phẩm.');
        return;
      }
      setState(() => _busy = true);
      try {
        await ref
            .read(apiClientProvider)
            .dio
            .post<Json>(
              '/api/ms/warehouse-orders/${textOf(widget.order, 'id')}/discrepancy',
              data: {
                if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
                if (evidence.isNotEmpty) 'evidence_image_url': evidence,
                'items': missingItems,
              },
            );
        if (mounted) {
          Navigator.of(context).pop();
          widget.onSaved();
          _notice(context, 'Đã gửi phiếu báo sai sót chờ Admin duyệt.');
        }
      } on DioException catch (error) {
        if (mounted) _notice(context, apiError(error));
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }

    final receiptItems = <Json>[];
    for (final line in widget.lines) {
      final id = textOf(line, 'product_id');
      final received = double.tryParse(_received[id]!.text);
      final damaged = double.tryParse(_damaged[id]!.text);
      if (received == null || damaged == null || received < 0 || damaged < 0) {
        _notice(context, 'SL nhận và hư hỏng phải là số không âm.');
        return;
      }
      receiptItems.add({
        'product_id': id,
        'received_qty': received,
        'damaged_qty': damaged,
        if (_lineNotes[id]!.text.trim().isNotEmpty)
          'note': _lineNotes[id]!.text.trim(),
      });
    }
    setState(() => _busy = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/ms/warehouse-orders/${textOf(widget.order, 'id')}/receive',
            data: {
              'note': _note.text.trim(),
              if (evidence.isNotEmpty) 'evidence_image_url': evidence,
              'items': receiptItems,
            },
          );
      final result = asJson(response.data);
      if (mounted) {
        Navigator.of(context).pop();
        widget.onSaved();
        _notice(
          context,
          'Đã kiểm nhận. Trạng thái đơn: ${textOf(result, 'status')}.',
        );
      }
    } on DioException catch (error) {
      if (mounted) _notice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      _isDiscrepancyMode || _isPendingReview
          ? 'Báo sai sót · ${textOf(widget.order, 'po_code')}'
          : 'Kiểm nhận · ${textOf(widget.order, 'po_code')}',
    ),
    content: SizedBox(
      width: 680,
      child: SingleChildScrollView(
        child: Column(
          children: [
            if (_isDiscrepancyMode)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Đơn đã cộng tồn kho theo SL dự kiến. Chỉ nhập SL thiếu / hư hỏng — khi Admin duyệt, hệ thống sẽ tự trừ tồn kho tương ứng.',
                    style: TextStyle(color: Color(0xff8a5600)),
                  ),
                ),
              ),
            if (_isPendingReview)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Đơn này đang có phiếu báo sai sót chờ Admin kiểm duyệt.',
                    style: TextStyle(color: Color(0xffb42318), fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            for (final line in widget.lines) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${textOf(line, 'plu')} · ${textOf(line, 'product_name')} · Dự kiến ${numberOf(line, 'expected_retail_qty')} ${textOf(line, 'uom')}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _received[textOf(line, 'product_id')],
                      readOnly: _isDiscrepancyMode || _isPendingReview,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: _isDiscrepancyMode || _isPendingReview
                            ? 'SL đã cộng tồn'
                            : 'SL thực nhận',
                        filled: _isDiscrepancyMode || _isPendingReview,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _damaged[textOf(line, 'product_id')],
                      readOnly: _isPendingReview,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: _isDiscrepancyMode || _isPendingReview
                            ? 'SL thiếu / hư hỏng'
                            : 'SL hư hỏng',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _lineNotes[textOf(line, 'product_id')],
                readOnly: _isPendingReview,
                decoration: const InputDecoration(
                  labelText: 'Ghi chú dòng hàng',
                ),
              ),
              const Divider(height: 24),
            ],
            TextField(
              controller: _evidenceUrl,
              readOnly: _isPendingReview,
              decoration: const InputDecoration(
                labelText: 'URL ảnh biên nhận (API nhận URL ảnh)',
                prefixIcon: Icon(Icons.image_outlined),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _note,
              readOnly: _isPendingReview,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Ghi chú chung'),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(
        onPressed: _busy || _isPendingReview ? null : _save,
        child: Text(
          _isPendingReview
              ? 'Đang chờ Admin duyệt'
              : _busy
                  ? 'Đang gửi…'
                  : _isDiscrepancyMode
                      ? 'Gửi phiếu báo sai sót'
                      : 'Gửi phiếu kiểm nhận',
        ),
      ),
    ],
  );
}
