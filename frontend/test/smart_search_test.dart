import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/widgets.dart';

void main() {
  testWidgets('clears selected query when the user focuses search again', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    Map<String, dynamic>? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              MaxidiSmartSearchBar(
                controller: controller,
                items: const [
                  {'plu': '123', 'name': 'Sữa'},
                ],
                onSelected: (item) => selected = item,
              ),
              const TextField(key: Key('other')),
            ],
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, '123');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected?['plu'], '123');
    expect(controller.text, contains('123'));
    await tester.tap(find.byKey(const Key('other')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField).first);
    await tester.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(selected?['plu'], '123');
  });

  testWidgets('Tab selects the closest matching item', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    Map<String, dynamic>? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MaxidiSmartSearchBar(
            controller: controller,
            items: const [
              {'plu': '123', 'name': 'Sữa'},
              {'plu': '456', 'name': 'Bánh'},
            ],
            onSelected: (item) => selected = item,
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, '123');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(selected?['plu'], '123');
  });
}
