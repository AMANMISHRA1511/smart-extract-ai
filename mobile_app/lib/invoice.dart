import 'dart:convert';

const monetaryKeys = [
  'subtotal',
  'tax',
  'cgst',
  'sgst',
  'igst',
  'discount',
  'total',
];
const derivedKeys = [
  'calculated_subtotal',
  'calculated_grand_total',
  'total_quantity',
  'tax_rate',
  'total_difference',
  'calculation_warning',
];
const moneyPattern =
    r'(?:(?:USD|INR|EUR|GBP|CAD|AUD|Rs\.?|US\$|[$₹€£])\s*)?[-+]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,3})?';
const datePattern =
    r'(?:\d{4}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}|\d{1,2}\s+[A-Za-z]{3,9}\s+\d{4}|[A-Za-z]{3,9}\s+\d{1,2},?\s+\d{4})';
const idPattern = r'[A-Z0-9][A-Z0-9./_-]*';
double? parseMoney(String v) {
  final s = v.trim().replaceAll(
    RegExp(
      r'USD|INR|EUR|GBP|CAD|AUD|NZD|JPY|AED|Rs\.?|US\$|[$₹€£]|,|\s',
      caseSensitive: false,
    ),
    '',
  );
  final n = double.tryParse(s);
  return n != null && n.isFinite && n.abs() < 1e12 ? n : null;
}

String formatMoney(double v) => (v * 100).round().toDouble().div100();

extension _Cents on double {
  String div100() => (this / 100).toStringAsFixed(2);
}

String fmtQty(double q) =>
    q == q.roundToDouble() ? q.toStringAsFixed(0) : q.toString();
List<Map<String, String>> parseItems(dynamic raw) {
  try {
    final o = raw is String ? jsonDecode(raw) : raw;
    if (o is! List) return [];
    return o
        .whereType<Map>()
        .map(
          (e) => e.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')),
        )
        .toList();
  } catch (_) {
    return [];
  }
}

void extractInvoiceDetails(String text, Map<String, String> f) {
  String? first(String p) => RegExp(
    p,
    caseSensitive: false,
    multiLine: true,
  ).firstMatch(text)?.group(1)?.trim();
  void put(String k, String p) {
    final v = first(p);
    if (v != null && v.isNotEmpty) f[k] = v;
  }

  final id = first(
    r'\b(?:[i1l][nr]v(?:[o0a][i1l]ce)?\.?|bill|receipt)\s*(?:n[o0º]\.?|number|num\.?|#|नंबर|क्रमांक|id)\s*[:#-]?\s*(' +
        idPattern +
        r')',
  );
  if (id != null && RegExp(r'\d').hasMatch(id)) {
    final numeric = RegExp(r'^\d[\dOo]{4,}$').hasMatch(id);
    f['invoice_number'] = numeric ? id.replaceAll(RegExp('[Oo]'), '0') : id;
    if (numeric && id != f['invoice_number'])
      f['ocr_review_note'] = 'Check the invoice number against the image.';
  }
  final date = first(
    r'\b(?:invoice\s*date|bill\s*date|date|दिनांक|तारीख)\s*:?[\t ]*(' +
        datePattern +
        r')',
  );
  if (date != null) {
    f['invoice_date'] = date;
  } else if (f.containsKey('invoice_date')) {
    f['invoice_date'] =
        RegExp(datePattern).firstMatch(f['invoice_date']!)?.group(0) ?? '';
  }
  put(
    'customer_name',
    r'\b(?:prepared\s+for|bill\s+to|billed\s+to|customer\s+name|buyer)\s*:?[\t ]*([^\n]+?)(?=\s+(?:customer\s+code|booking\s+reference|invoice\s+(?:no\.?|number)|date)\b|$)',
  );
  put(
    'customer_code',
    r'\b(?:customer\s+(?:code|id|no\.?))\s*[:#-]?\s*(' + idPattern + r')',
  );
  put(
    'booking_reference',
    r'\b(?:booking\s+reference|order\s+(?:number|no\.?)|reference\s+no\.?)\s*[:#-]?\s*(' +
        idPattern +
        r')',
  );
  put(
    'payment_terms',
    r'\b(?:payment\s+terms|terms\s+of\s+payment)\s*:?[\t ]*\n?[\t ]*(\d+\s*(?:days?|months?)|net\s*\d+|due\s+on\s+receipt)',
  );
  const labels = {
    'subtotal': r'sub\s*total|taxable\s*(?:value|amount)|उप\s*कुल',
    'tax': r'total\s*tax|sales\s*tax|tax|GST|VAT|कर',
    'cgst': 'CGST',
    'sgst': 'SGST',
    'igst': 'IGST',
    'discount': 'discount',
    'total':
        r'grand\s*total|invoice\s*total|total\s*amount|amount\s*(?:payable|due)|balance\s*due|total|कुल\s*राशि|एकूण\s*रक्कम',
  };
  for (final e in labels.entries) {
    final matches = RegExp(
      r'^\s*(?:' +
          e.value +
          r')\s*[:\-]?\s*(?:\(?\d+(?:\.\d+)?\s*%\)?\s*)?(' +
          moneyPattern +
          r')\s*\|?\s*$',
      caseSensitive: false,
      multiLine: true,
    ).allMatches(text).toList();
    if (matches.isNotEmpty) f[e.key] = matches.last.group(1)!;
  }
  if ((f['tax'] ?? '').isEmpty) {
    final t = first(
      r'^[ \t]*(?:sales\s+tax|tax|gst|vat|t[a4]x|ax)\s*[:=]?\s*(?:\(?\d+(?:\.\d+)?\s*%\)?\s*)?([$₹£€]?\s*\d[\d,]*\.\d{1,2})[ \t]*$',
    );
    if (t != null) f['tax'] = t;
  }
  final currency = first(r'\b(USD|INR|EUR|GBP|CAD|AUD|NZD|JPY|AED)\b');
  if (currency != null) {
    f['currency'] = currency.toUpperCase();
  } else if (text.contains('₹') ||
      RegExp(r'\bRs\.', caseSensitive: false).hasMatch(text)) {
    f['currency'] = 'INR';
  } else if (text.contains(r'$')) {
    f['currency'] = 'USD';
  } else if (text.contains('€')) {
    f['currency'] = 'EUR';
  } else if (text.contains('£')) {
    f['currency'] = 'GBP';
  }
  for (final k in monetaryKeys) {
    if (f[k] != null) {
      final n = parseMoney(f[k]!);
      if (n != null) f[k] = formatMoney(n);
    }
  }
  final header = RegExp(
    r'(?:description|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)',
    caseSensitive: false,
  );
  final row = RegExp(
    r'^\s*([A-Za-z\u0900-\u097f][^\n]*?)\s*[|\t ]+\s*(\d+(?:\.\d+)?)\s*[|\t ]+\s*(' +
        moneyPattern +
        r')\s*[|\t ]+\s*(' +
        moneyPattern +
        r')\s*\|?\s*$',
    caseSensitive: false,
  );
  final partial = RegExp(
    r'^\s*([A-Za-z\u0900-\u097f][^\n]*?)\s+[| ]*\s*(\d+(?:\.\d+)?)\s+[| ]*\s*(' +
        moneyPattern +
        r')\s+\S+\s*\|?\s*$',
    caseSensitive: false,
  );
  var table = false, detected = false, incomplete = false;
  final rows = <String, (int, Map<String, String>)>{};
  for (final line in text.split('\n')) {
    if (header.hasMatch(line)) {
      table = true;
      detected = true;
      continue;
    }
    if (RegExp(
      r'^\s*(?:sub\s*total|total|grand total|tax|payment terms|notes|address)\b',
      caseSensitive: false,
    ).hasMatch(line)) {
      table = false;
      continue;
    }
    if (!table && !(RegExp(r'[$₹€£]').hasMatch(line) && row.hasMatch(line)))
      continue;
    final match = row.firstMatch(line), m = match ?? partial.firstMatch(line);
    if (m == null) {
      if (RegExp(r'\d.*[$₹€£]|[$₹€£].*\d').hasMatch(line)) incomplete = true;
      continue;
    }
    final q = double.tryParse(m.group(2)!);
    var p = parseMoney(m.group(3)!);
    final a = match == null ? null : parseMoney(match.group(4)!);
    if (q == null || p == null) {
      incomplete = true;
      continue;
    }
    final description = m.group(1)!.replaceAll('|', '').trim();
    if (!m.group(3)!.replaceAll(RegExp(r'[^0-9.]'), '').contains('.') &&
        a != null &&
        q > 0 &&
        (q * p - a).abs() > .01 &&
        (q * p / 100 - a).abs() <= .01) {
      p = p / 100;
      incomplete = true;
    }
    if (a == null) incomplete = true;
    final suspect =
        !m.group(3)!.contains('.') &&
        p >= 1000 &&
        (a == null || (q * p - a).abs() > 0.01) &&
        RegExp(r'[$₹£€]').hasMatch(line);
    if (suspect) incomplete = true;
    final item = {
      'description': description,
      'quantity': fmtQty(q),
      'unit_price': suspect ? '' : formatMoney(p),
      if (suspect) 'ocr_unit_price': m.group(3)!,
      'amount': a == null ? '' : formatMoney(a),
    };
    final score = a != null && (q * p - a).abs() <= .01
        ? 2
        : a != null
        ? 1
        : 0;
    final key = description.toLowerCase().replaceAll(
      RegExp(r'[^\w\u0900-\u097f]'),
      '',
    );
    if (!rows.containsKey(key) || score > rows[key]!.$1)
      rows[key] = (score, item);
  }
  if (rows.isNotEmpty) {
    f['items'] = jsonEncode(rows.values.map((r) => r.$2).toList());
  }
  if (detected && (incomplete || rows.isEmpty))
    f['ocr_review_note'] =
        'Some line-item cells could not be read reliably. Review or enter them manually.';
  if (['invoice', 'gst_invoice', 'receipt'].contains(f['document_type'])) {
    for (final key in [
      'invoice_number',
      'invoice_date',
      'vendor_name',
      'customer_name',
      'currency',
      'subtotal',
      'tax',
      'total',
    ]) {
      f.putIfAbsent(key, () => '');
    }
    f.putIfAbsent('items', () => '[]');
  }
  recalculate(f);
}

void recalculate(Map<String, String> f) {
  for (final k in derivedKeys) {
    f.remove(k);
  }
  final items = parseItems(f['items']);
  final warnings = <String>[];
  var sumCents = 0, qty = 0.0, complete = true;
  for (var i = 0; i < items.length; i++) {
    final row = items[i],
        q = double.tryParse(row['quantity'] ?? ''),
        p = parseMoney(row['unit_price'] ?? ''),
        a = parseMoney(row['amount'] ?? '');
    row.remove('calculated_amount');
    if (q == null || !q.isFinite || q <= 0 || p == null) {
      complete = false;
      warnings.add('Item ${i + 1}: quantity or unit price needs review.');
      continue;
    }
    final c = (q * p * 100).round();
    sumCents += c;
    qty += q;
    row['calculated_amount'] = (c / 100).toStringAsFixed(2);
    if (a == null) {
      warnings.add('Item ${i + 1}: printed amount is missing.');
    } else if ((c - (a * 100).round()).abs() > 1) {
      warnings.add(
        'Item ${i + 1}: printed amount differs from quantity × unit price.',
      );
    }
  }
  if (f.containsKey('items')) f['items'] = jsonEncode(items);
  if (items.isNotEmpty && complete) {
    f['calculated_subtotal'] = (sumCents / 100).toStringAsFixed(2);
    f['total_quantity'] = fmtQty(qty);
  }
  final printedSubtotal = parseMoney(f['subtotal'] ?? '');
  final lineSubtotal = parseMoney(f['calculated_subtotal'] ?? '');
  if (printedSubtotal != null &&
      lineSubtotal != null &&
      (printedSubtotal - lineSubtotal).abs() > .01) {
    warnings.add(
      'Printed subtotal differs from the sum of calculated line items.',
    );
  }
  final subtotal = lineSubtotal ?? printedSubtotal;
  final printed = parseMoney(f['total'] ?? '');
  final tax =
      parseMoney(f['tax'] ?? '') ??
      (['cgst', 'sgst', 'igst'].any((k) => (f[k] ?? '').isNotEmpty)
          ? [
              'cgst',
              'sgst',
              'igst',
            ].fold<double>(0, (s, k) => s + (parseMoney(f[k] ?? '') ?? 0))
          : null);
  final discount = parseMoney(f['discount'] ?? '') ?? 0;
  if (subtotal != null) {
    final calculated =
        ((subtotal * 100).round() +
            ((tax ?? 0) * 100).round() -
            (discount * 100).round()) /
        100;
    f['calculated_grand_total'] = formatMoney(calculated);
    if (subtotal > 0 && tax != null)
      f['tax_rate'] = (tax / subtotal * 100).toStringAsFixed(2);
    if (printed != null) {
      final delta = calculated - printed;
      f['total_difference'] = formatMoney(delta);
      if (delta.abs() > .01)
        warnings.add(
          'Printed invoice total differs from subtotal + tax − discount. Verify tax treatment.',
        );
    }
  }
  if (warnings.isNotEmpty) f['calculation_warning'] = warnings.join(' ');
}

Map<String, dynamic> structuredFields(
  Map<String, dynamic> source, {
  bool acknowledged = false,
}) {
  final f = source.map(
    (k, v) => MapEntry(
      k,
      v is List || v is Map ? jsonEncode(v) : v?.toString() ?? '',
    ),
  );
  recalculate(f);
  final out = <String, dynamic>{...f};
  if (f.containsKey('items'))
    out['items'] = parseItems(
      f['items'],
    ).map((r) => r.map((k, v) => MapEntry(k, v.isEmpty ? null : v))).toList();
  if (acknowledged && f.containsKey('calculation_warning'))
    out['calculation_acknowledged'] = true;
  return out;
}
