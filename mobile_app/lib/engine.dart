import 'dart:math';
import 'invoice.dart';

Map<String, String> pairs(String text) {
  final result = <String, String>{};
  for (final line in text.split('\n')) {
    final m = RegExp(
      r'^\s*([^:=：]{2,65})\s*[:=：]\s*(\S.*?)\s*$',
    ).firstMatch(line);
    if (m != null)
      result[m.group(1)!.trim().toLowerCase()] = m.group(2)!.trim();
  }
  return result;
}

String canonical(dynamic v) =>
    v.toString().toLowerCase().trim().replaceAll(RegExp(r'\s+'), ' ');
Map<String, String> rules(String text, String language) {
  final fields = <String, String>{
    'document_type': 'general_document',
    'source_language': language,
    'output_language': 'en',
  };
  final low = text.toLowerCase();
  if (low.contains('gstin')) {
    fields['document_type'] = 'gst_invoice';
  } else if (low.contains('invoice') ||
      low.contains('चालान') ||
      low.contains('चलन')) {
    fields['document_type'] = 'invoice';
  } else if (low.contains('electricity') || low.contains('water bill')) {
    fields['document_type'] = 'utility_bill';
  } else if (low.contains('receipt')) {
    fields['document_type'] = 'receipt';
  }
  const alias = <String, String>{
    'invoice no': 'invoice_number',
    'invoice number': 'invoice_number',
    'bill no': 'invoice_number',
    'receipt no': 'invoice_number',
    'date': 'invoice_date',
    'invoice date': 'invoice_date',
    'vendor': 'vendor_name',
    'seller': 'vendor_name',
    'supplier': 'vendor_name',
    'company': 'vendor_name',
    'gstin': 'gstin',
    'subtotal': 'subtotal',
    'taxable value': 'subtotal',
    'tax': 'tax',
    'total tax': 'tax',
    'cgst': 'cgst',
    'sgst': 'sgst',
    'igst': 'igst',
    'discount': 'discount',
    'grand total': 'total',
    'total': 'total',
    'amount payable': 'total',
    'कुल राशि': 'total',
    'एकूण रक्कम': 'total',
    'दिनांक': 'invoice_date',
    'तारीख': 'invoice_date',
    'विक्रेता': 'vendor_name',
    'कर': 'tax',
    'चालान संख्या': 'invoice_number',
  };
  for (final p in pairs(text).entries) {
    final k = alias[p.key.replaceAll('.', '')];
    if (k != null) {
      fields[k] = p.value;
    }
  }
  if (RegExp(r'\bINR\b|₹|\bRs\.', caseSensitive: false).hasMatch(text))
    fields['currency'] = 'INR';
  if (!fields.containsKey('vendor_name')) {
    final lines = text
        .split('\n')
        .where(
          (l) =>
              l.trim().length > 3 &&
              l.trim().length < 100 &&
              !l.trim().endsWith('?') &&
              !RegExp(
                r'invoice|receipt|bill|date|gstin|:|\d{4}',
                caseSensitive: false,
              ).hasMatch(l),
        );
    if (lines.isNotEmpty) fields['vendor_name'] = lines.first.trim();
  }
  for (final key in [
    'subtotal',
    'tax',
    'cgst',
    'sgst',
    'igst',
    'discount',
    'total',
  ]) {
    if (fields[key] != null) {
      final n = money(fields[key]!);
      if (n != null) fields[key] = n.toStringAsFixed(2);
    }
  }
  if (fields['document_type'] == 'general_document' &&
      RegExp(
        r'inv[o0][i1l]ce|unit\s*price|\bqty\b|\bsubtotal\b|\btotal\b',
      ).hasMatch(low))
    fields['document_type'] = 'invoice';
  extractInvoiceDetails(text, fields);
  ensureInvoice(fields);
  return fields;
}

double? money(String v) => parseMoney(v);
List<String> validate(Map<String, String> fields, {bool acknowledge = false}) {
  final errs = <String>[];
  final missing = missingCalculation(fields);
  if (missing != null) errs.add(missing);
  if (!fields.entries.any(
    (e) =>
        ![
          'document_type',
          'source_language',
          'output_language',
          'items',
          'ocr_review_note',
        ].contains(e.key) &&
        e.value.trim().isNotEmpty,
  ))
    errs.add('Add at least one document field.');
  for (final k in [
    'subtotal',
    'tax',
    'cgst',
    'sgst',
    'igst',
    'total',
    'discount',
  ]) {
    if ((fields[k] ?? '').isNotEmpty && money(fields[k]!) == null)
      errs.add('Invalid amount: $k');
  }
  final a = money(fields['subtotal'] ?? ''), b = money(fields['total'] ?? '');
  if (a != null &&
      b != null &&
      ['tax', 'cgst', 'sgst', 'igst', 'discount'].any(fields.containsKey)) {
    final tax =
        money(fields['tax'] ?? '') ??
        [
          'cgst',
          'sgst',
          'igst',
        ].fold<double>(0, (sum, k) => sum + (money(fields[k] ?? '') ?? 0));
    if ((a + tax - (money(fields['discount'] ?? '') ?? 0) - b).abs() > .01 &&
        !acknowledge)
      errs.add('Subtotal, taxes and discount do not match the total.');
  }
  if ((fields['gstin'] ?? '').isNotEmpty &&
      !RegExp(
        r'^\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$',
      ).hasMatch(fields['gstin']!.toUpperCase()))
    errs.add('GSTIN format is invalid.');
  if ((fields['calculation_warning'] ?? '').isNotEmpty &&
      !acknowledge &&
      !errs.any((x) => x.contains('do not match')))
    errs.add('Review the calculation warning and confirm the document.');
  return errs;
}

class PatternModel {
  final Map<String, Map<String, int>> labels = {};
  final Map<String, Map<String, int>> vision = {};
  final List<Map<String, String>> templates = [];
  int examples = 0;
  PatternModel(List<Map<String, dynamic>> records) {
    for (final doc in records) {
      if (doc['learn'] != true) continue;
      examples++;
      final fields = Map<String, dynamic>.from(doc['fields'] ?? {});
      final layout = <String, String>{};
      for (final p in pairs(doc['raw']?.toString() ?? '').entries) {
        final candidates = fields.entries
            .where(
              (e) =>
                  ![
                    'document_type',
                    'source_language',
                    'output_language',
                    'currency',
                  ].contains(e.key) &&
                  canonical(e.value) == canonical(p.value),
            )
            .toList();
        if (candidates.length != 1 || RegExp(r'\d{3,}|@').hasMatch(p.key))
          continue;
        final k = candidates.first.key;
        final votes = labels.putIfAbsent(p.key, () => {});
        votes[k] = (votes[k] ?? 0) + 1;
        layout[p.key] = k;
      }
      if (layout.isNotEmpty) templates.add(layout);
      if (layout.length >= 2 &&
          doc['quality'] != null &&
          doc['variant'] != null) {
        final votes = vision.putIfAbsent(doc['quality'].toString(), () => {});
        final v = doc['variant'].toString();
        votes[v] = (votes[v] ?? 0) + 1;
      }
    }
  }
  String preference() {
    final votes = <String, int>{};
    for (final v in vision.values) {
      for (final e in v.entries) {
        votes[e.key] = (votes[e.key] ?? 0) + e.value;
      }
    }
    if (votes.isEmpty) return '';
    final sorted = votes.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.first.value >= 2 ? sorted.first.key : '';
  }

  List<double> embedding(Iterable<String> labels) {
    final v = List<double>.filled(128, 0);
    for (final l in labels) {
      final s = '^$l';
      for (var i = 0; i + 2 < s.length; i++) {
        var h = 0;
        for (final c in s.substring(i, i + 3).codeUnits) {
          h = (h * 31 + c) & 0x7fffffff;
        }
        v[h % 128] += 1;
      }
    }
    final norm = sqrt(v.fold<double>(0, (a, b) => a + b * b));
    return v.map((x) => norm == 0 ? 0.0 : x / norm).toList();
  }

  List<Map<String, String>> retrieve(String text) {
    final q = embedding(pairs(text).keys);
    final ranked =
        templates
            .map((t) {
              final v = embedding(t.keys);
              var sim = 0.0;
              for (var i = 0; i < v.length; i++) {
                sim += v[i] * q[i];
              }
              return (t, sim);
            })
            .where((r) => r.$2 > .3)
            .toList()
          ..sort((a, b) => b.$2.compareTo(a.$2));
    return ranked.take(4).map((r) => r.$1).toList();
  }

  int apply(String text, Map<String, String> fields) {
    var added = 0;
    final relevant = retrieve(text);
    for (final p in pairs(text).entries) {
      final votes = labels[p.key];
      if (votes == null || !relevant.any((t) => t.containsKey(p.key))) continue;
      final sorted = votes.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final first = sorted.first;
      if (first.value >= 2 &&
          (sorted.length == 1 || first.value > sorted[1].value * 2) &&
          !(fields[first.key]?.isNotEmpty ?? false)) {
        fields[first.key] = p.value;
        added++;
      }
    }
    return added;
  }
}

bool invoiceCandidate(Map f) =>
    ['invoice', 'gst_invoice'].contains(f['document_type']) ||
    (f['document_type'] == 'general_document' &&
        (f['invoice_number'] != null ||
            f['items'] != null ||
            (f['invoice_date'] != null && f['currency'] != null)));
void ensureInvoice(Map<String, String> f) {
  if (!invoiceCandidate(f)) return;
  if (f['document_type'] == 'general_document') f['document_type'] = 'invoice';
  for (final key in [
    'invoice_number',
    'invoice_date',
    'vendor_name',
    'currency',
    'subtotal',
    'tax',
    'total',
  ]) {
    f.putIfAbsent(key, () => '');
  }
  f.putIfAbsent('items', () => '[]');
  recalculate(f);
}

String? missingCalculation(Map f) {
  if (!invoiceCandidate(f)) return null;
  final rows = parseItems(f['items']);
  if (rows.isEmpty && parseMoney('${f['subtotal']}') == null)
    return 'No item amounts found. Add quantity and unit price, or enter the subtotal.';
  if (rows.isNotEmpty && f['calculated_subtotal'] == null)
    return 'Check quantity and price for every item.';
  if (f['calculated_grand_total'] == null)
    return 'Enter tax or GST amounts. Enter 0 for a tax-free invoice.';
  return null;
}
