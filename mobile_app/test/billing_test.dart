import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_extract_ai/main.dart';

void main() {
  testWidgets('mobile billing totals and navigation', (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const SmartExtractApp());
    await t.pumpAndSettle();
    expect(find.text('Learning'), findsNothing);
    await t.tap(find.text('New invoice'));
    await t.pumpAndSettle();
    final inputs = find.byType(TextFormField);
    for (final e in ['Example', 'Pencil', '3', '100'].asMap().entries) {
      await t.enterText(inputs.at(e.key), e.value);
    }
    await t.pumpAndSettle();
    await t.tap(find.text('Add item'));
    await t.pumpAndSettle();
    await t.enterText(inputs.at(4), '50');
    await t.enterText(inputs.at(5), '10');
    await t.enterText(inputs.at(6), '75');
    await t.pumpAndSettle();
    expect(find.text('₹275.00'), findsOneWidget);
    expect(find.text('Balance  ₹200.00'), findsOneWidget);
    await t.tap(find.text('Stock'));
    await t.pumpAndSettle();
    expect(find.text('Adjust stock'), findsOneWidget);
  });
  testWidgets('outstanding alerts and inventory movements', (t) async {
    await t.pumpWidget(const SmartExtractApp());
    await t.pumpAndSettle();
    final dynamic state = t.state(find.byType(Workspace));
    state.records = <Map<String, dynamic>>[
      for (final paid in ['0', '25', '100'])
        {
          'id': paid,
          'name': 'Example',
          'saved': '2026-01-01',
          'fields': {
            'currency': 'INR',
            'entry': 'sale',
            'customer_name': 'Example',
            'invoice_number': 'INV-$paid',
            'total': '100',
            'paid': paid,
            'stock_change': 'out',
            'items': [
              {'description': 'Pen', 'quantity': '2'},
            ],
          },
        },
      {
        'name': 'Opening',
        'saved': '2026-01-01',
        'fields': {
          'stock_change': 'in',
          'items': [
            {'description': 'Pen', 'quantity': '10'},
          ],
        },
      },
    ];
    state.go(0);
    await t.pumpAndSettle();
    expect(state.stock['pen'], 4);
    expect(state.unpaid.length, 2);
    for (final label in ['Paid', 'Part-paid', 'Unpaid']) {
      expect(find.text(label), findsOneWidget);
    }
    await t.tap(find.byTooltip('Payment reminders'));
    await t.pumpAndSettle();
    expect(find.text('Payment reminders · INR'), findsOneWidget);
    expect(find.text('INV-25'), findsNWidgets(2));
    expect(find.text('INV-100'), findsOneWidget);
  });
}
