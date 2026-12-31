import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_extract_ai/main.dart';

void main() {
  setUpAll(() {
    // Widget tests exercise the vendor workspace, not native Android OAuth.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });
  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });
  testWidgets('Ledger separates same-name customers and filters balances', (
    t,
  ) async {
    await t.pumpWidget(const SmartExtractApp());
    await t.pumpAndSettle();
    final dynamic state = t.state(find.byType(Workspace));
    state.records = <Map<String, dynamic>>[
      for (var i = 0; i < 3; i++)
        {
          'id': '$i',
          'saved': '2026-01-01',
          'fields': {
            'customer_name': 'Sample',
            'customer_phone': i == 2 ? '5551112222' : '5553334444',
            'entry': 'sale',
            'currency': 'INR',
            'total': '100',
            'paid': i == 0 ? '0' : '100',
            'invoice_number': 'INV-$i',
          },
        },
    ];
    state.go(3);
    await t.pumpAndSettle();
    expect(find.text('Part-paid  ·  2 invoices'), findsOneWidget);
    expect(find.text('Paid  ·  1 invoice'), findsOneWidget);
    expect(find.text('Due  ₹100.00'), findsOneWidget);
    await t.enterText(find.byType(TextFormField).first, '1112222');
    await t.pumpAndSettle();
    expect(find.text('5553334444'), findsNothing);
    expect(find.text('5551112222'), findsOneWidget);
  });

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
    for (final e in [
      'Example',
      '9876543210',
      'Pencil',
      '3',
      '100',
    ].asMap().entries) {
      await t.enterText(inputs.at(e.key), e.value);
    }
    await t.pumpAndSettle();
    await t.tap(find.text('Add item'));
    await t.pumpAndSettle();
    await t.enterText(inputs.at(5), '50');
    await t.enterText(inputs.at(6), '10');
    await t.enterText(inputs.at(7), '75');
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
  testWidgets('Scan shows each calculation and updates immediately on edit', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const SmartExtractApp());
    await t.pumpAndSettle();
    await t.tap(find.text('Scan'));
    await t.pumpAndSettle();
    final dynamic state = t.state(find.byType(Workspace));
    state.rawCtrl.text = r"""Example shop
Description Qty Unit Price Total
Books 3 $12.50 $37.50
Pens 4 $3.15 $12.60
Tax $5.01
Total $50.10""";
    await state.extractText();
    await t.pumpAndSettle();
    expect(find.text('3 × 12.50 = 37.50'), findsOneWidget);
    expect(find.text('USD 55.11'), findsWidgets);
    final v = state.editorVersion;
    await t.enterText(find.byKey(ValueKey('$v-item-0-quantity')), '4');
    await t.pumpAndSettle();
    expect(find.text('USD 67.61'), findsWidgets);
    await t.enterText(find.byKey(ValueKey('$v-item-0-unit_price')), '10');
    await t.pumpAndSettle();
    expect(find.text('USD 57.61'), findsWidgets);
    expect(find.text('USD 50.10'), findsOneWidget);
  });
  testWidgets('approval adds scanned sales in their own currency without tax', (
    t,
  ) async {
    await t.pumpWidget(const SmartExtractApp());
    await t.pumpAndSettle();
    final dynamic state = t.state(find.byType(Workspace));
    state.records = <Map<String, dynamic>>[];
    state.go(1);
    await t.pumpAndSettle();
    state.rawCtrl.text = r"""Irvoice No. 7O123456 Customer code: A
Prepared for Example
Description Qty Unit Price Total
Paper 2 $15.00 $30.00
Total $30.00""";
    await state.extractText();
    await t.pumpAndSettle();
    expect(state.fields['invoice_number'], '70123456');
    expect(state.fields['calculated_grand_total'], '30.00');
    state.fields['paid'] = '10';
    state.confirm = true;
    final temp = Directory.systemTemp.createTempSync('billing-');
    addTearDown(() => temp.deleteSync(recursive: true));
    await IOOverrides.runZoned(() async {
      await state.approve();
    }, getSystemTempDirectory: () => Directory('${temp.path}/tmp'));
    await t.pumpAndSettle();
    expect(state.currency, 'USD');
    expect(state.sales.length, 1);
    expect(state.due(state.sales.first), 2000);
    state.go(0);
    await t.pumpAndSettle();
    expect(find.text('USD 30.00'), findsWidgets);
    expect(find.text('USD 20.00'), findsWidgets);
    await t.ensureVisible(find.text('Calculation'));
    await t.tap(find.text('Calculation'));
    await t.pumpAndSettle();
    expect(find.text('Invoice calculation'), findsOneWidget);
    expect(find.text('Balance due'), findsWidgets);
    await t.enterText(find.byType(TextField).last, '29.65');
    await t.pumpAndSettle();
    expect(find.text('USD 19.65'), findsWidgets);
    await t.pageBack();
    await t.pumpAndSettle();
    final old = <String, dynamic>{
      'id': 'old',
      'name': 'Scan',
      'raw': 'Invoice No. B-27\nTax 1.25',
      'fields': {
        'document_type': 'invoice',
        'currency': 'USD',
        'subtotal': '10.00',
        'total': '11.25',
      },
    };
    state.records = <Map<String, dynamic>>[old];
    await IOOverrides.runZoned(() async {
      state.repair(old);
      expect(state.fields['tax'], '1.25');
      state.confirm = true;
      await state.approve();
    }, getSystemTempDirectory: () => Directory('${temp.path}/tmp'));
    await t.pumpAndSettle();
    expect(state.sales.length, 1);
    expect(state.records.length, 1);
    expect(state.sales.first['id'], 'old');
    expect(state.due(state.sales.first), 1125);
  });
}
