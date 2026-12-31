import 'package:flutter_test/flutter_test.dart';
import 'package:smart_extract_ai/engine.dart';

void main() {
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
