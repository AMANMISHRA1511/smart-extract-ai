import 'package:flutter_test/flutter_test.dart';
import 'package:smart_extract_ai/engine.dart';
import 'package:smart_extract_ai/invoice.dart';

void main() {
  test('empty cloud extraction cannot erase local invoice rows', () {
    final local = <String, String>{
      'document_type': 'invoice',
      'items': '[{"description":"Copy Paper","quantity":"30","unit_price":"37.06","amount":"1111.80"}]',
      'total': '2831.95',
    };
    final merged = mergeExtractionFields(local, {
      'document_type': 'general_document',
      'items': <dynamic>[],
      'total': '',
      'vendor_name': 'Dunder Mifflin',
    });
    expect(parseItems(merged['items']).single['description'], 'Copy Paper');
    expect(merged['total'], '2831.95');
    expect(merged['document_type'], 'invoice');
    expect(merged['vendor_name'], 'Dunder Mifflin');
  });

  test('lost decimals require one exact invoice reconciliation', () {
    final f = rules(r"""Invoice
Description Qty Unit Price Total
Books 30 $3706 unreadable
Pads 23 $3395 $760.65
Cards 13 $52.45 $681.85
Tax $257.45
Total $25745""", 'eng');
    expect(parseItems(f['items']).map((r) => r['calculated_amount']), [
      '1111.80',
      '780.85',
      '681.85',
    ]);
    expect(f['total'], '2574.50');
    expect(f['calculated_subtotal'], '2574.50');
    expect(f['calculated_grand_total'], '2831.95');
    expect(f['ocr_review_note'], contains('Decimal'));
    final g = rules(r"""Invoice
Description Qty Unit Price Total
Pads 23 $3395 unreadable
Total $12345""", 'eng');
    expect(g['calculated_subtotal'], isNull);
    expect(validate(g, acknowledge: true), isNotEmpty);
  });
  test('damaged heading and incomplete invoice cannot silently pass', () {
    final f = rules(r'''Example Ltd
Date 01/01/2026
$''', 'eng');
    expect(f['document_type'], 'invoice');
    expect(validate(f, acknowledge: true), isNotEmpty);
    final g = rules(r'''Example Ltd
Date 01/01/2026
Pens 3 $4.00 $12.00
Tax $1.20
Total $13.20''', 'eng');
    expect(g['calculated_grand_total'], '13.20');
    expect(validate(g), isEmpty);
  });

  test('invoice amounts and tax validation', () {
    final f = rules(
      'Tax Invoice\nVendor: Sharma Traders\nInvoice No: INV-1025\nGSTIN: 27ABCDE1234F1Z5\nSubtotal: INR 4000.00\nTax: INR 720.00\nTotal: INR 4720.00',
      'eng',
    );
    expect(f['total'], '4720.00');
    expect(f['invoice_number'], 'INV-1025');
    expect(validate(f), isEmpty);
    f['total'] = '10';
    expect(validate(f), isNotEmpty);
  });
  test('invoice table, missing decimal and independent printed total', () {
    final f = rules(r"""INVOICE
Acme Stationery, Boston, MA
Date 01/08/2026 Prepared for Example Academy
Invoice No. A-42 Customer code: X-7
Description Qty Unit Price Total
Notebooks 3 $12.50 $37.50
Pens 4 $315 $12.60
TAX $5.01
TOTAL $50.10""", 'eng');
    expect(f['invoice_number'], 'A-42');
    expect(f['invoice_date'], '01/08/2026');
    expect(f['customer_name'], 'Example Academy');
    expect(f['currency'], 'USD');
    final items = parseItems(f['items']);
    expect(items.length, 2);
    expect(items[1]['unit_price'], '3.15');
    expect(f['calculated_subtotal'], '50.10');
    expect(f['total_quantity'], '7');
    expect(f['tax_rate'], '10.00');
    expect(f['calculated_grand_total'], '55.11');
    expect(f['total'], '50.10');
    expect(f['total_difference'], '5.01');
    expect(validate(f), isNotEmpty);
    expect(validate(f, acknowledge: true), isEmpty);
    expect(structuredFields(f, acknowledged: true)['items'], isA<List>());
  });
  test('student uses new evidence, not earlier values', () {
    final recs = [
      for (final code in ['A-123', 'B-456'])
        {
          'learn': true,
          'raw': 'Dispatch Ref: $code\nVendor: Example Ltd',
          'fields': {'dispatch_number': code, 'vendor_name': 'Example Ltd'},
          'quality': 'normal',
          'variant': 'enhanced',
        },
    ];
    final m = PatternModel(recs);
    final raw = 'Dispatch Ref: C-789\nVendor: Example Ltd';
    final f = rules(raw, 'eng');
    expect(m.retrieve(raw), isNotEmpty);
    expect(m.apply(raw, f), 1);
    expect(f['dispatch_number'], 'C-789');
    expect(m.preference(), 'enhanced');
  });
  test('OCR crop fragments recover every invoice row without duplicates', () {
    final f = rules(r'''Invoice
Description
Qty
Unit Price
Total
Copy Paper 30 $37.06 $1111.80
Recycled paper
23
$33.95
$780.85
Watermarked paper 13 $52.45 $681.85
Tax $257.45
Total $2831.95''', 'eng');
    final items = parseItems(f['items']);
    expect(items.length, 3);
    expect(
      items.map((r) => r['description']).toSet(),
      {'Copy Paper', 'Recycled paper', 'Watermarked paper'},
    );
    expect(f['calculated_subtotal'], '2574.50');
  });
  test('consent and insufficient examples block patterns', () {
    final m = PatternModel([
      {
        'learn': false,
        'raw': 'Dispatch Ref: A-123',
        'fields': {'dispatch_number': 'A-123'},
      },
      {
        'learn': true,
        'raw': 'Dispatch Ref: B-456',
        'fields': {'dispatch_number': 'B-456'},
      },
    ]);
    final f = <String, String>{};
    expect(m.apply('Dispatch Ref: C-789', f), 0);
    expect(f, isEmpty);
  });
}
