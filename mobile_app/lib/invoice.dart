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

// Restore lost decimal points only when the whole table has one exact solution.
bool reconcileScan(
  List<Map<String, String>> lines,
  Map<String, String> fields,
  bool integerTotal,
) {
  final printed = parseMoney(fields['total'] ?? '');
  if (printed == null || printed <= 0 || lines.isEmpty) return false;
  final target = (printed * 100).round();
  final uncertain = lines
      .where((l) => l.containsKey('ocr_unit_price'))
      .toList();
  if (uncertain.length > 6 || (uncertain.isEmpty && !integerTotal))
    return false;
  int cents(String k) => ((parseMoney(fields[k] ?? '') ?? 0) * 100).round();
  final tax = cents('tax') != 0
      ? cents('tax')
      : cents('cgst') + cents('sgst') + cents('igst');
  final discount = cents('discount');
  int extension(Map<String, String> l, int rate) =>
      (double.parse(l['quantity']!) * rate).round();
  var base = 0;
  for (final l in lines) {
    if (!l.containsKey('ocr_unit_price'))
      base += extension(l, ((parseMoney(l['unit_price']!) ?? 0) * 100).round());
  }
  final solutions = <List<int>>[];
  void solve(List<int> rates, int sum) {
    if (solutions.length > 1) return;
    if (rates.length < uncertain.length) {
      final line = uncertain[rates.length];
      final digits = parseMoney(line['ocr_unit_price']!)!.round();
      for (final rate in [digits, digits * 10]) {
        solve([...rates, rate], sum + extension(line, rate));
      }
      return;
    }
    for (final divisor in integerTotal ? [1, 10, 100] : [1]) {
      if (target % divisor != 0) continue;
      final total = target ~/ divisor;
      if (total == sum - discount || total == sum + tax - discount)
        solutions.add([...rates, total]);
    }
  }

  solve([], base);
  if (solutions.length != 1) return false;
  final result = solutions.single;
  for (var i = 0; i < uncertain.length; i++) {
    uncertain[i]['unit_price'] = formatMoney(result[i] / 100);
  }
  fields['total'] = formatMoney(result.last / 100);
  return uncertain.isNotEmpty || target != result.last;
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
  put('vendor_name', r'^\s*(?:billed\s+by|vendor|seller|supplier|company)\s*:?\s*([^\n]+)');
  put('due_date', r'\bdue\s*date\s*:?\s*(' + datePattern + r')');
  put(
    'customer_name',
    r'\b(?:prepared\s+for|bill\s+to|billed\s+to|customer\s+name|buyer)\s*:?[\t ]*([^\n]+?)(?=\s+(?:customer\s+code|booking\s+reference|invoice\s+(?:no\.?|number)|date)\b|$)',
  );
  put(
    'customer_phone',
    r'^[ \t]*(?:customer|buyer|client)\s+(?:phone|mobile|contact)(?:\s+(?:number|no\.?))?[ :\t]*(\+?[\d ()-]{7,24})$',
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
    'subtotal': r'sub\s*total|subtotal|उप\s*कुल',
    'taxable_amount': r'taxable\s*(?:value|amount)',
    'tax': r'total\s*tax|sales\s*tax|tax|GST|VAT|कर',
    'cgst': 'CGST',
    'sgst': 'SGST',
    'igst': 'IGST',
    'discount': 'discount',
    'total':
        r'grand\s*total|invoice\s*total|total\s*amount|amount\s*(?:payable|due)|balance\s*due|total|कुल\s*राशि|एकूण\s*रक्कम',
  };
  var integerTotal = false;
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
    if (matches.isNotEmpty) {
      f[e.key] = matches.last.group(1)!;
      if (e.key == 'total')
        integerTotal = RegExp(r'^[^0-9]*[0-9]{4,}$').hasMatch(f[e.key]!);
    }
  }
  final discountMatch = RegExp(
    r'^\s*discount(?:\s*\([^)]*\))?\s*[:=]?\s*[-−]?\s*(' +
        moneyPattern +
        r')\s*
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
  final gstRow = RegExp(
    r'^\s*(?:\d{1,3}[.)]?\s+)?([A-Za-z\u0900-\u097f][^\n]*?)\s+(\d{2,8})\s+(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?\s*%)\s+(' +
        moneyPattern +
        r')\s+(' +
        moneyPattern +
        r')\s+(' +
        moneyPattern +
        r')\s+(' +
        moneyPattern +
        r')\s*
    r'(?:descri?ption|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)',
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
  final rows = <Map<String, String>>[];
  final seenRows = <String>{};
  final tableLines = <String>[];
  final sourceLines = text.split('\n');
  for (var lineIndex = 0; lineIndex < sourceLines.length; lineIndex++) {
    final line = sourceLines[lineIndex].trim();
    final nearbyHeaderText = sourceLines.skip(lineIndex).take(5).join(' ');
    final splitHeader =
        RegExp(r'\b(?:description|item|product|particulars)\b',
                caseSensitive: false)
            .hasMatch(line) &&
        RegExp(r'\b(?:qty|quantity)\b', caseSensitive: false)
            .hasMatch(nearbyHeaderText) &&
        RegExp(r'\b(?:unit\s*price|rate|price|amount|total)\b',
                caseSensitive: false)
            .hasMatch(nearbyHeaderText);
    if (header.hasMatch(line) || splitHeader) {
      table = true;
      detected = true;
      continue;
    }
    if (table &&
        RegExp(
          r'^\s*(?:qty|quantity|unit\s*price|rate|amount|total)\s*:?[\t ]*$',
          caseSensitive: false,
        ).hasMatch(line)) {
      continue;
    }
    if (RegExp(
      r'^\s*(?:sub\s*total|grand\s*total|invoice\s*total|total\s*tax|tax|payment\s+terms|notes|address)\b',
      caseSensitive: false,
    ).hasMatch(line)) {
      table = false;
      continue;
    }
    final gstMatch = gstRow.firstMatch(line);
    if (!table &&
        gstMatch == null &&
        !(RegExp(r'[$₹€£]').hasMatch(line) && row.hasMatch(line))) {
      continue;
    }
    if (gstMatch != null) {
      final quantity = double.tryParse(gstMatch.group(3)!);
      final taxable = parseMoney(gstMatch.group(5)!);
      if (quantity != null && quantity > 0 && taxable != null) {
        final description = gstMatch.group(1)!.replaceAll('|', '').trim();
        final key =
            '${description.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '')}|$quantity';
        if (seenRows.add(key)) {
          rows.add({
            'description': description,
            'quantity': fmtQty(quantity),
            'unit_price': formatMoney(taxable / quantity),
            'amount': formatMoney(taxable),
            'taxable_amount': formatMoney(taxable),
            'hsn_code': gstMatch.group(2)!,
            'gst_rate': gstMatch.group(4)!.replaceAll(' ', ''),
            if (parseMoney(gstMatch.group(6)!) != null)
              'sgst': formatMoney(parseMoney(gstMatch.group(6)!)!),
            if (parseMoney(gstMatch.group(7)!) != null)
              'cgst': formatMoney(parseMoney(gstMatch.group(7)!)!),
            if (parseMoney(gstMatch.group(8)!) != null)
              'printed_amount': formatMoney(parseMoney(gstMatch.group(8)!)!),
          });
        }
      } else {
        incomplete = true;
      }
      continue;
    }
    final match = row.firstMatch(line);
    final m = match ?? partial.firstMatch(line);
    if (table && match == null) tableLines.add(line);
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
    final rowKey =
        '${description.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '')}|$q';
    if (seenRows.add(rowKey)) rows.add(item);
  }
  // OCR can return each table cell on its own line. Rejoin a small window
  // only when it reconstructs a valid quantity × price = amount row.
  if (tableLines.length >= 2) {
    for (var start = 0; start < tableLines.length; start++) {
      for (var width = 2;
          width <= 5 && start + width <= tableLines.length;
          width++) {
        final joined = tableLines
            .skip(start)
            .take(width)
            .join(' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        final match = row.firstMatch(joined);
        if (match == null) continue;
        final q = double.tryParse(match.group(2)!);
        final p = parseMoney(match.group(3)!);
        final amount = parseMoney(match.group(4)!);
        if (q == null || q <= 0 || p == null || amount == null) continue;
        final exactPrice = (q * p - amount).abs() <= .02;
        final repairedScale = [10, 100].any(
          (scale) => (q * p / scale - amount).abs() <= .02,
        );
        if (!exactPrice && !repairedScale) continue;
        final description = match.group(1)!.replaceAll('|', '').trim();
        if (description.isEmpty) continue;
        final candidate = {
          'description': description,
          'quantity': fmtQty(q),
          'unit_price': exactPrice ? formatMoney(p) : '',
          if (!exactPrice) 'ocr_unit_price': match.group(3)!,
          'amount': formatMoney(amount),
        };
        final duplicateIndex = rows.indexWhere((existing) =>
            existing['description'] == candidate['description'] &&
            existing['quantity'] == candidate['quantity']);
        if (duplicateIndex < 0) {
          rows.add(candidate);
        } else if ((rows[duplicateIndex]['unit_price'] ?? '').isEmpty &&
            (candidate['unit_price'] ?? '').isNotEmpty) {
          rows[duplicateIndex] = candidate;
        }
      }
    }
    if (rows.isNotEmpty) detected = true;
  }
  final repaired = reconcileScan(rows, f, integerTotal);
  if (rows.isNotEmpty) f['items'] = jsonEncode(rows);
  if (repaired) {
    f['ocr_review_note'] =
        'Decimal points restored using item quantities and the invoice total. Verify prices and total before saving.';
  } else if (detected && (incomplete || rows.isEmpty))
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
,
    caseSensitive: false,
    multiLine: true,
  ).firstMatch(text);
  if (discountMatch != null) {
    final discount = parseMoney(discountMatch.group(1)!);
    if (discount != null) f['discount'] = formatMoney(discount);
  }
  if ((f['tax'] ?? '').isEmpty &&
      ['cgst', 'sgst', 'igst'].any((k) => (f[k] ?? '').isNotEmpty)) {
    final combined = ['cgst', 'sgst', 'igst']
        .fold<double>(0, (sum, k) => sum + (parseMoney(f[k] ?? '') ?? 0));
    f['tax'] = formatMoney(combined);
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
    r'(?:descri?ption|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)',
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
  final rows = <Map<String, String>>[];
  final seenRows = <String>{};
  final tableLines = <String>[];
  final sourceLines = text.split('\n');
  for (var lineIndex = 0; lineIndex < sourceLines.length; lineIndex++) {
    final line = sourceLines[lineIndex].trim();
    final nearbyHeaderText = sourceLines.skip(lineIndex).take(5).join(' ');
    final splitHeader =
        RegExp(r'\b(?:description|item|product|particulars)\b',
                caseSensitive: false)
            .hasMatch(line) &&
        RegExp(r'\b(?:qty|quantity)\b', caseSensitive: false)
            .hasMatch(nearbyHeaderText) &&
        RegExp(r'\b(?:unit\s*price|rate|price|amount|total)\b',
                caseSensitive: false)
            .hasMatch(nearbyHeaderText);
    if (header.hasMatch(line) || splitHeader) {
      table = true;
      detected = true;
      continue;
    }
    if (table &&
        RegExp(
          r'^\s*(?:qty|quantity|unit\s*price|rate|amount|total)\s*:?[\t ]*$',
          caseSensitive: false,
        ).hasMatch(line)) {
      continue;
    }
    if (RegExp(
      r'^\s*(?:sub\s*total|grand\s*total|invoice\s*total|total\s*tax|tax|payment\s+terms|notes|address)\b',
      caseSensitive: false,
    ).hasMatch(line)) {
      table = false;
      continue;
    }
    if (!table && !(RegExp(r'[$₹€£]').hasMatch(line) && row.hasMatch(line))) {
      continue;
    }
    final match = row.firstMatch(line);
    final m = match ?? partial.firstMatch(line);
    if (table && match == null) tableLines.add(line);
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
    final rowKey =
        '${description.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '')}|$q';
    if (seenRows.add(rowKey)) rows.add(item);
  }
  // OCR can return each table cell on its own line. Rejoin a small window
  // only when it reconstructs a valid quantity × price = amount row.
  if (tableLines.length >= 2) {
    for (var start = 0; start < tableLines.length; start++) {
      for (var width = 2;
          width <= 5 && start + width <= tableLines.length;
          width++) {
        final joined = tableLines
            .skip(start)
            .take(width)
            .join(' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        final match = row.firstMatch(joined);
        if (match == null) continue;
        final q = double.tryParse(match.group(2)!);
        final p = parseMoney(match.group(3)!);
        final amount = parseMoney(match.group(4)!);
        if (q == null || q <= 0 || p == null || amount == null) continue;
        final exactPrice = (q * p - amount).abs() <= .02;
        final repairedScale = [10, 100].any(
          (scale) => (q * p / scale - amount).abs() <= .02,
        );
        if (!exactPrice && !repairedScale) continue;
        final description = match.group(1)!.replaceAll('|', '').trim();
        if (description.isEmpty) continue;
        final candidate = {
          'description': description,
          'quantity': fmtQty(q),
          'unit_price': exactPrice ? formatMoney(p) : '',
          if (!exactPrice) 'ocr_unit_price': match.group(3)!,
          'amount': formatMoney(amount),
        };
        final duplicateIndex = rows.indexWhere((existing) =>
            existing['description'] == candidate['description'] &&
            existing['quantity'] == candidate['quantity']);
        if (duplicateIndex < 0) {
          rows.add(candidate);
        } else if ((rows[duplicateIndex]['unit_price'] ?? '').isEmpty &&
            (candidate['unit_price'] ?? '').isNotEmpty) {
          rows[duplicateIndex] = candidate;
        }
      }
    }
    if (rows.isNotEmpty) detected = true;
  }
  final repaired = reconcileScan(rows, f, integerTotal);
  if (rows.isNotEmpty) f['items'] = jsonEncode(rows);
  if (repaired) {
    f['ocr_review_note'] =
        'Decimal points restored using item quantities and the invoice total. Verify prices and total before saving.';
  } else if (detected && (incomplete || rows.isEmpty))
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
,
    caseSensitive: false,
  );
  final header = RegExp(
    r'(?:descri?ption|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)',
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
  final rows = <Map<String, String>>[];
  final seenRows = <String>{};
  final tableLines = <String>[];
  final sourceLines = text.split('\n');
  for (var lineIndex = 0; lineIndex < sourceLines.length; lineIndex++) {
    final line = sourceLines[lineIndex].trim();
    final nearbyHeaderText = sourceLines.skip(lineIndex).take(5).join(' ');
    final splitHeader =
        RegExp(r'\b(?:description|item|product|particulars)\b',
                caseSensitive: false)
            .hasMatch(line) &&
        RegExp(r'\b(?:qty|quantity)\b', caseSensitive: false)
            .hasMatch(nearbyHeaderText) &&
        RegExp(r'\b(?:unit\s*price|rate|price|amount|total)\b',
                caseSensitive: false)
            .hasMatch(nearbyHeaderText);
    if (header.hasMatch(line) || splitHeader) {
      table = true;
      detected = true;
      continue;
    }
    if (table &&
        RegExp(
          r'^\s*(?:qty|quantity|unit\s*price|rate|amount|total)\s*:?[\t ]*$',
          caseSensitive: false,
        ).hasMatch(line)) {
      continue;
    }
    if (RegExp(
      r'^\s*(?:sub\s*total|grand\s*total|invoice\s*total|total\s*tax|tax|payment\s+terms|notes|address)\b',
      caseSensitive: false,
    ).hasMatch(line)) {
      table = false;
      continue;
    }
    if (!table && !(RegExp(r'[$₹€£]').hasMatch(line) && row.hasMatch(line))) {
      continue;
    }
    final match = row.firstMatch(line);
    final m = match ?? partial.firstMatch(line);
    if (table && match == null) tableLines.add(line);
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
    final rowKey =
        '${description.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '')}|$q';
    if (seenRows.add(rowKey)) rows.add(item);
  }
  // OCR can return each table cell on its own line. Rejoin a small window
  // only when it reconstructs a valid quantity × price = amount row.
  if (tableLines.length >= 2) {
    for (var start = 0; start < tableLines.length; start++) {
      for (var width = 2;
          width <= 5 && start + width <= tableLines.length;
          width++) {
        final joined = tableLines
            .skip(start)
            .take(width)
            .join(' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        final match = row.firstMatch(joined);
        if (match == null) continue;
        final q = double.tryParse(match.group(2)!);
        final p = parseMoney(match.group(3)!);
        final amount = parseMoney(match.group(4)!);
        if (q == null || q <= 0 || p == null || amount == null) continue;
        final exactPrice = (q * p - amount).abs() <= .02;
        final repairedScale = [10, 100].any(
          (scale) => (q * p / scale - amount).abs() <= .02,
        );
        if (!exactPrice && !repairedScale) continue;
        final description = match.group(1)!.replaceAll('|', '').trim();
        if (description.isEmpty) continue;
        final candidate = {
          'description': description,
          'quantity': fmtQty(q),
          'unit_price': exactPrice ? formatMoney(p) : '',
          if (!exactPrice) 'ocr_unit_price': match.group(3)!,
          'amount': formatMoney(amount),
        };
        final duplicateIndex = rows.indexWhere((existing) =>
            existing['description'] == candidate['description'] &&
            existing['quantity'] == candidate['quantity']);
        if (duplicateIndex < 0) {
          rows.add(candidate);
        } else if ((rows[duplicateIndex]['unit_price'] ?? '').isEmpty &&
            (candidate['unit_price'] ?? '').isNotEmpty) {
          rows[duplicateIndex] = candidate;
        }
      }
    }
    if (rows.isNotEmpty) detected = true;
  }
  final repaired = reconcileScan(rows, f, integerTotal);
  if (rows.isNotEmpty) f['items'] = jsonEncode(rows);
  if (repaired) {
    f['ocr_review_note'] =
        'Decimal points restored using item quantities and the invoice total. Verify prices and total before saving.';
  } else if (detected && (incomplete || rows.isEmpty))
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
,
    caseSensitive: false,
    multiLine: true,
  ).firstMatch(text);
  if (discountMatch != null) {
    final discount = parseMoney(discountMatch.group(1)!);
    if (discount != null) f['discount'] = formatMoney(discount);
  }
  if ((f['tax'] ?? '').isEmpty &&
      ['cgst', 'sgst', 'igst'].any((k) => (f[k] ?? '').isNotEmpty)) {
    final combined = ['cgst', 'sgst', 'igst']
        .fold<double>(0, (sum, k) => sum + (parseMoney(f[k] ?? '') ?? 0));
    f['tax'] = formatMoney(combined);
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
    r'(?:descri?ption|item|product|particulars)\b.*(?:qty|quantity|unit\s*price|rate|price|amount|total)',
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
  final rows = <Map<String, String>>[];
  final seenRows = <String>{};
  final tableLines = <String>[];
  final sourceLines = text.split('\n');
  for (var lineIndex = 0; lineIndex < sourceLines.length; lineIndex++) {
    final line = sourceLines[lineIndex].trim();
    final nearbyHeaderText = sourceLines.skip(lineIndex).take(5).join(' ');
    final splitHeader =
        RegExp(r'\b(?:description|item|product|particulars)\b',
                caseSensitive: false)
            .hasMatch(line) &&
        RegExp(r'\b(?:qty|quantity)\b', caseSensitive: false)
            .hasMatch(nearbyHeaderText) &&
        RegExp(r'\b(?:unit\s*price|rate|price|amount|total)\b',
                caseSensitive: false)
            .hasMatch(nearbyHeaderText);
    if (header.hasMatch(line) || splitHeader) {
      table = true;
      detected = true;
      continue;
    }
    if (table &&
        RegExp(
          r'^\s*(?:qty|quantity|unit\s*price|rate|amount|total)\s*:?[\t ]*$',
          caseSensitive: false,
        ).hasMatch(line)) {
      continue;
    }
    if (RegExp(
      r'^\s*(?:sub\s*total|grand\s*total|invoice\s*total|total\s*tax|tax|payment\s+terms|notes|address)\b',
      caseSensitive: false,
    ).hasMatch(line)) {
      table = false;
      continue;
    }
    if (!table && !(RegExp(r'[$₹€£]').hasMatch(line) && row.hasMatch(line))) {
      continue;
    }
    final match = row.firstMatch(line);
    final m = match ?? partial.firstMatch(line);
    if (table && match == null) tableLines.add(line);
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
    final rowKey =
        '${description.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '')}|$q';
    if (seenRows.add(rowKey)) rows.add(item);
  }
  // OCR can return each table cell on its own line. Rejoin a small window
  // only when it reconstructs a valid quantity × price = amount row.
  if (tableLines.length >= 2) {
    for (var start = 0; start < tableLines.length; start++) {
      for (var width = 2;
          width <= 5 && start + width <= tableLines.length;
          width++) {
        final joined = tableLines
            .skip(start)
            .take(width)
            .join(' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        final match = row.firstMatch(joined);
        if (match == null) continue;
        final q = double.tryParse(match.group(2)!);
        final p = parseMoney(match.group(3)!);
        final amount = parseMoney(match.group(4)!);
        if (q == null || q <= 0 || p == null || amount == null) continue;
        final exactPrice = (q * p - amount).abs() <= .02;
        final repairedScale = [10, 100].any(
          (scale) => (q * p / scale - amount).abs() <= .02,
        );
        if (!exactPrice && !repairedScale) continue;
        final description = match.group(1)!.replaceAll('|', '').trim();
        if (description.isEmpty) continue;
        final candidate = {
          'description': description,
          'quantity': fmtQty(q),
          'unit_price': exactPrice ? formatMoney(p) : '',
          if (!exactPrice) 'ocr_unit_price': match.group(3)!,
          'amount': formatMoney(amount),
        };
        final duplicateIndex = rows.indexWhere((existing) =>
            existing['description'] == candidate['description'] &&
            existing['quantity'] == candidate['quantity']);
        if (duplicateIndex < 0) {
          rows.add(candidate);
        } else if ((rows[duplicateIndex]['unit_price'] ?? '').isEmpty &&
            (candidate['unit_price'] ?? '').isNotEmpty) {
          rows[duplicateIndex] = candidate;
        }
      }
    }
    if (rows.isNotEmpty) detected = true;
  }
  final repaired = reconcileScan(rows, f, integerTotal);
  if (rows.isNotEmpty) f['items'] = jsonEncode(rows);
  if (repaired) {
    f['ocr_review_note'] =
        'Decimal points restored using item quantities and the invoice total. Verify prices and total before saving.';
  } else if (detected && (incomplete || rows.isEmpty))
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
