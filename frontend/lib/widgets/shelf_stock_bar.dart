import 'package:flutter/material.dart';

class ShelfStockBar extends StatelessWidget {
  const ShelfStockBar({
    required this.currentQty,
    required this.maxQty,
    required this.minQty,
    required this.inTransitQty,
    required this.qtyPerUom,
    required this.uom,
    this.status,
    this.height = 10,
    super.key,
  });

  final double currentQty;
  final double maxQty;
  final double minQty;
  final double inTransitQty;
  final double qtyPerUom;
  final String uom;
  final String? status;
  final double height;

  Color get statusColor {
    switch (status) {
      case 'RED':
        return const Color(0xffc5393a);
      case 'YELLOW':
        return const Color(0xffe6a323);
      case 'GREEN':
        return const Color(0xff21865a);
    }
    if (maxQty <= 0 || currentQty <= minQty) return const Color(0xffc5393a);
    if (currentQty < maxQty * 0.6) return const Color(0xffe6a323);
    return const Color(0xff21865a);
  }

  String get tooltipText =>
      'Thực tế: ${_quantity(currentQty)} / Max: ${_quantity(maxQty)} | '
      'Min: ${_quantity(minQty)} | Đang về kho: ${_quantity(inTransitQty)} | '
      'Quy cách: ${_quantity(qtyPerUom)} $uom';

  double get _progress =>
      maxQty <= 0 ? 0 : (currentQty / maxQty).clamp(0, 1).toDouble();

  String _quantity(double value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toString();

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.help,
    child: Tooltip(
      message: tooltipText,
      waitDuration: const Duration(milliseconds: 350),
      child: Semantics(
        label: tooltipText,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(height),
          child: LinearProgressIndicator(
            value: _progress,
            minHeight: height,
            color: statusColor,
            backgroundColor: statusColor.withValues(alpha: 0.14),
          ),
        ),
      ),
    ),
  );
}
