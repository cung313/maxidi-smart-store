import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/widgets/shelf_stock_bar.dart';

void main() {
  testWidgets('exposes stock, min/max, inbound and package data on hover', (
    tester,
  ) async {
    const widget = ShelfStockBar(
      currentQty: 2,
      maxQty: 3,
      minQty: 1,
      inTransitQty: 4,
      qtyPerUom: 6,
      uom: 'thùng',
      status: 'YELLOW',
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: widget)),
      ),
    );

    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(
      tooltip.message,
      'Thực tế: 2 / Max: 3 | Min: 1 | Đang về kho: 4 | Quy cách: 6 thùng',
    );
    expect(
      find.descendant(
        of: find.byType(ShelfStockBar),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is MouseRegion && widget.cursor == SystemMouseCursors.help,
        ),
      ),
      findsOneWidget,
    );

    await tester.longPress(find.byType(ShelfStockBar));
    await tester.pumpAndSettle();
    expect(find.text(tooltip.message!), findsOneWidget);
  });
}
