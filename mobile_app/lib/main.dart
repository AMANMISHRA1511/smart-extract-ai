import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'engine.dart';
import 'invoice.dart';
import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    as platform;

const navy = Color(0xff132b43),
    teal = Color(0xff087e77),
    pale = Color(0xffe9f5f2),
    muted = Color(0xff64768b),
    bg = Color(0xfff3f6fa);
void main() => runApp(const SmartExtractApp());

class SmartExtractApp extends StatelessWidget {
  const SmartExtractApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'SmartExtract AI',
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: teal,
        primary: teal,
        surface: Colors.white,
      ),
      scaffoldBackgroundColor: bg,
      fontFamily: 'Arial',
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xfff8fafc),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(9),
          borderSide: const BorderSide(color: Color(0xffd9e1e8)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(9),
          borderSide: const BorderSide(color: Color(0xffd9e1e8)),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 13,
          vertical: 13,
        ),
      ),
    ),
    home: const Workspace(),
  );
}

class Workspace extends StatefulWidget {
  const Workspace({super.key});
  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> {
  int page = 0, step = 0, revision = 1, learned = 0, retrieved = 0;
  bool busy = false,
      learn = false,
      confirm = false,
      allowCloud = false,
      connected = false;
  String fileName = '',
      image = '',
      raw = '',
      status = '',
      language = 'eng',
      quality = '',
      variant = '',
      provider = 'Local OCR + pattern decoder',
      query = '',
      api = '',
      token = '',
      draftId = '';
  final fields = <String, String>{};
  List<Map<String, dynamic>> records = [];
  final searchCtrl = TextEditingController();
  final rawCtrl = TextEditingController();
  final apiCtrl = TextEditingController();
  final tokenCtrl = TextEditingController();
  int editorVersion = 0;
  PatternModel get model => PatternModel(records);
  @override
  void initState() {
    super.initState();
    try {
      final r = platform.read('se_records_v1');
      if (r.isNotEmpty)
        records = (jsonDecode(r) as List)
            .map((x) => Map<String, dynamic>.from(x))
            .toList();
      final d = platform.read('se_draft_v1');
      if (d.isNotEmpty) {
        final m = jsonDecode(d);
        fileName = m['name'] ?? '';
        raw = m['raw'] ?? '';
        rawCtrl.text = raw;
        language = m['language'] ?? 'eng';
        fields.addAll(Map<String, String>.from(m['fields'] ?? {}));
        recalculate(fields);
        image = m['image'] ?? '';
        quality = m['quality'] ?? '';
        variant = m['variant'] ?? '';
        step = fields.isNotEmpty ? 2 : (image.isNotEmpty ? 1 : 0);
        if (step == 2) status = 'Recovered your unsaved draft.';
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    searchCtrl.dispose();
    rawCtrl.dispose();
    apiCtrl.dispose();
    tokenCtrl.dispose();
    super.dispose();
  }

  void toast(String s) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s), behavior: SnackBarBehavior.floating),
      );
  }

  void checkpoint() {
    final payload = jsonEncode({
      'name': fileName,
      'raw': raw,
      'fields': fields,
      'language': language,
      'quality': quality,
      'variant': variant,
      'image': image.length < 1600000 ? image : '',
    });
    if (!platform.save('se_draft_v1', payload))
      toast('Device storage is full. Export a backup before closing.');
  }

  void reset() {
    setState(() {
      fileName = '';
      image = '';
      raw = '';
      rawCtrl.clear();
      fields.clear();
      step = 0;
      status = '';
      confirm = false;
      draftId = '';
      editorVersion++;
    });
    platform.save('se_draft_v1', '');
  }

  Future<void> choose() async {
    if (busy) return;
    try {
      final s = await platform.pick();
      if (s.isEmpty) return;
      final data = jsonDecode(s);
      if (data['error'] != null) {
        toast(data['error']);
        return;
      }
      setState(() {
        fileName = data['name'];
        image = data['image'];
        step = 1;
        fields.clear();
        raw = '';
        rawCtrl.clear();
        status = 'Image ready to enhance and extract.';
        confirm = false;
        draftId = '';
      });
      checkpoint();
    } catch (e) {
      toast('Image picker unavailable: $e');
    }
  }

  Future<void> sample() async {
    final bytes = await rootBundle.load('assets/samples/invoice.png');
    setState(() {
      image =
          'data:image/png;base64,${base64Encode(bytes.buffer.asUint8List())}';
      fileName = 'sample-invoice.png';
      step = 1;
      raw = '';
      rawCtrl.clear();
      fields.clear();
      status = 'Sample invoice ready.';
      confirm = false;
      draftId = '';
    });
    checkpoint();
  }

  Future<Map<String, dynamic>> request(
    String path, {
    Map<String, dynamic>? body,
    String method = 'POST',
  }) async {
    final u = Uri.parse(api.replaceAll(RegExp(r'/+$'), '') + '/api/v1/' + path);
    final headers = {
      'Content-Type': 'application/json',
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
    final response =
        await (method == 'GET'
                ? http.get(u, headers: headers)
                : http.post(u, headers: headers, body: jsonEncode(body)))
            .timeout(const Duration(seconds: 40));
    if (response.statusCode >= 400)
      throw Exception('Backend returned ${response.statusCode}');
    return Map<String, dynamic>.from(jsonDecode(response.body));
  }

  Future<void> process() async {
    if (busy || image.isEmpty) return;
    setState(() {
      busy = true;
      status = 'Enhancing image and recognizing text…';
      step = 1;
      confirm = false;
    });
    checkpoint();
    try {
      Map<String, dynamic> recognized;
      try {
        recognized = Map<String, dynamic>.from(
          jsonDecode(
            await platform
                .ocr(image, language, model.preference())
                .timeout(const Duration(minutes: 3)),
          ),
        );
      } catch (e) {
        if (!connected) rethrow;
        final uri = Uri.parse(
          api.replaceAll(RegExp(r'/+$'), '') + '/api/v1/ocr',
        );
        final req = http.MultipartRequest('POST', uri)
          ..fields['language'] = language
          ..files.add(
            http.MultipartFile.fromBytes(
              'file',
              base64Decode(image.split(',').last),
              filename: fileName,
            ),
          );
        if (token.isNotEmpty) req.headers['Authorization'] = 'Bearer $token';
        final res = await http.Response.fromStream(
          await req.send().timeout(const Duration(seconds: 90)),
        );
        if (res.statusCode >= 400) throw Exception('Server OCR unavailable');
        recognized = Map<String, dynamic>.from(jsonDecode(res.body));
      }
      if (!mounted) return;
      raw = recognized['text'] ?? '';
      rawCtrl.text = raw;
      quality = recognized['quality'] ?? recognized['quality_bucket'] ?? '';
      variant = recognized['variant'] ?? recognized['ocr_variant'] ?? '';
      setState(
        () => status = 'Retrieving patterns and preparing editable fields…',
      );
      await extractText();
    } catch (e) {
      if (mounted) {
        setState(() {
          status =
              'OCR could not complete. You can paste the text or enter missing fields manually.';
          step = 2;
          fields['document_type'] = 'general_document';
          editorVersion++;
        });
        checkpoint();
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> extractText() async {
    raw = rawCtrl.text;
    final result = rules(raw, language);
    retrieved = model.retrieve(raw).length;
    learned = model.apply(raw, result);
    provider = 'Local OCR + pattern decoder';
    if (connected) {
      try {
        final r = await request(
          'extract',
          body: {'text': raw, 'language': language, 'allow_cloud': allowCloud},
        );
        final f = Map<String, dynamic>.from(r['fields']);
        for (final e in f.entries) {
          if (e.key != 'raw_text' && e.value != null)
            result[e.key] = e.value is Map || e.value is List
                ? jsonEncode(e.value)
                : e.value.toString();
        }
        provider = r['provider']?.toString() ?? provider;
        retrieved = r['retrieved_templates'] ?? retrieved;
        learned = (r['learned_suggestions'] as List?)?.length ?? learned;
      } catch (_) {
        status = 'Cloud unavailable — continued locally.';
      }
    }
    final translationWarnings = <String>[];
    if (language != 'eng') {
      final code = language.contains('hin') ? 'hi' : 'mr';
      for (final k in List<String>.from(result.keys)) {
        final v = result[k]!;
        if (RegExp(r'[\u0900-\u097f]').hasMatch(v) &&
            ![
              'gstin',
              'invoice_number',
              'invoice_date',
              'total',
              'subtotal',
              'tax',
              'currency',
            ].contains(k)) {
          try {
            result[k] = await platform
                .translate(v, code)
                .timeout(const Duration(seconds: 18));
          } catch (_) {
            translationWarnings.add(
              'Some original-language text needs manual English translation.',
            );
            break;
          }
        }
      }
    }
    recalculate(result);
    if (translationWarnings.isNotEmpty)
      result['output_language'] = 'en (review translation)';
    if (!mounted) return;
    setState(() {
      fields.clear();
      fields.addAll(result);
      step = 2;
      editorVersion++;
      confirm = false;
      status = raw.trim().isEmpty
          ? 'No OCR text found — enter fields manually.'
          : translationWarnings.isNotEmpty
          ? translationWarnings.first
          : 'Extraction complete. Review all values before saving.';
    });
    checkpoint();
    if (connected) {
      try {
        final d = await request(
          'documents/draft',
          body: {
            'fields': structuredFields(fields),
            'raw_text': raw,
            'stage': 'PENDING_REVIEW',
            'provider': provider,
            'proposed_fields': structuredFields(fields),
            'revision': revision,
          },
        );
        draftId = d['id']?.toString() ?? '';
      } catch (_) {
        toast(
          'Draft remains safely on this device; cloud connection unavailable.',
        );
      }
    }
  }

  Future<void> addField() async {
    final a = TextEditingController(), b = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add missing field'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: a,
              decoration: const InputDecoration(
                labelText: 'Field name',
                hintText: 'e.g. payment_method',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: b,
              decoration: const InputDecoration(labelText: 'Value'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final key = a.text.trim().toLowerCase().replaceAll(
                RegExp(r'[^a-z0-9_]'),
                '_',
              );
              if (key.isEmpty || fields.containsKey(key)) {
                toast('Choose a new field name.');
                return;
              }
              setState(() {
                fields[key] = b.text;
                recalculate(fields);
                confirm = false;
                editorVersion++;
              });
              checkpoint();
              Navigator.pop(ctx);
            },
            child: const Text('Add field'),
          ),
        ],
      ),
    );
    a.dispose();
    b.dispose();
  }

  Future<void> approve() async {
    if (!confirm || busy) return;
    recalculate(fields);
    final errors = validate(fields, acknowledge: confirm);
    if (errors.isNotEmpty) {
      toast(errors.first);
      return;
    }
    final doc = <String, dynamic>{
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'name': fileName.isEmpty ? 'Manual document' : fileName,
      'saved': DateTime.now().toIso8601String(),
      'fields': structuredFields(fields, acknowledged: confirm),
      'raw': raw,
      'learn': learn,
      'quality': quality,
      'variant': variant,
      'provider': provider,
    };
    final updated = [doc, ...records];
    if (!platform.save('se_records_v1', jsonEncode(updated))) {
      toast('Local storage is full. Export your data first.');
      return;
    }
    setState(() {
      records = updated;
      step = 3;
      confirm = false;
      status = 'Verified document saved to this device.';
    });
    platform.save('se_draft_v1', '');
    if (connected && draftId.isNotEmpty) {
      try {
        await request(
          'documents/$draftId/approve',
          body: {
            'fields': doc['fields'],
            'raw_text': raw,
            'revision': revision,
            'confirm_review': true,
            'learn_pattern': learn,
            'quality_bucket': quality,
            'ocr_variant': variant,
          },
        );
        toast('Verified document saved locally and to cloud.');
      } catch (_) {
        toast('Local save succeeded; cloud save needs retry.');
      }
    }
  }

  String value(Map<String, dynamic> d, String k) =>
      d['fields'][k]?.toString() ?? '';
  void export(Map<String, dynamic> d, String type) {
    final name = 'smart-extract-${d['id']}';
    final f = structuredFields(
      Map<String, dynamic>.from(d['fields']),
      acknowledged: d['fields']['calculation_acknowledged'] == true,
    );
    if (type == 'PDF') {
      platform.pdf(jsonEncode(d['fields']), '$name.pdf');
    } else {
      platform.download(
        const JsonEncoder.withIndent('  ').convert(f),
        '$name.json',
        'application/json',
      );
    }
    toast('$type export prepared.');
  }

  Future<void> detail(Map<String, dynamic> d) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          value(d, 'vendor_name').isEmpty ? d['name'] : value(d, 'vendor_name'),
        ),
        content: SizedBox(
          width: 580,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: Map<String, dynamic>.from(d['fields']).entries
                  .map(
                    (e) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Text('${e.key.replaceAll('_', ' ')}: ${e.value}'),
                    ),
                  )
                  .toList(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => export(d, 'JSON'),
            child: const Text('JSON'),
          ),
          TextButton(
            onPressed: () => export(d, 'PDF'),
            child: const Text('PDF'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> remove(Map<String, dynamic> d) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete verified document?'),
        content: const Text(
          'Its learned patterns will also be removed from this device. Cloud copies, if any, are not deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    final updated = records.where((x) => x['id'] != d['id']).toList();
    if (platform.save('se_records_v1', jsonEncode(updated)))
      setState(() => records = updated);
  }

  Widget heading(String title, String sub) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: const TextStyle(
          fontSize: 29,
          fontWeight: FontWeight.w800,
          color: navy,
          letterSpacing: -.7,
        ),
      ),
      const SizedBox(height: 5),
      Text(
        sub,
        style: const TextStyle(fontSize: 14, color: muted, height: 1.5),
      ),
    ],
  );
  Widget panel(
    Widget child, {
    EdgeInsetsGeometry padding = const EdgeInsets.all(22),
  }) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: const Color(0xffe1e7ee)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x080c2842),
          blurRadius: 12,
          offset: Offset(0, 3),
        ),
      ],
    ),
    child: child,
  );
  Widget stat(String label, String number, IconData icon) => panel(
    Row(
      children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: pale,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: teal),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(color: muted, fontSize: 12)),
              const SizedBox(height: 4),
              Text(
                number,
                style: const TextStyle(
                  color: navy,
                  fontSize: 25,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
    padding: const EdgeInsets.all(16),
  );
  Widget nav(int idx, String label, IconData icon) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
    child: Material(
      color: page == idx ? const Color(0xffe5f7f4) : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: ListTile(
        leading: Icon(
          icon,
          color: page == idx ? teal : const Color(0xffb1c4d8),
        ),
        title: Text(
          label,
          style: TextStyle(
            color: page == idx ? navy : Colors.white,
            fontWeight: page == idx ? FontWeight.bold : FontWeight.w500,
            fontSize: 14,
          ),
        ),
        selected: page == idx,
        selectedTileColor: const Color(0xffe5f7f4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        onTap: () => setState(() => page = idx),
      ),
    ),
  );
  Widget sidebar() => Container(
    width: 244,
    color: navy,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 25, 12, 32),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset(
                  'assets/branding/app_logo.png',
                  width: 42,
                  height: 42,
                ),
              ),
              const SizedBox(width: 10),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'SmartExtract AI',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    'DOCUMENT WORKSPACE',
                    style: TextStyle(
                      color: Color(0xffa9bfd1),
                      fontSize: 9,
                      letterSpacing: .8,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        nav(0, 'New scan', Icons.document_scanner_outlined),
        nav(1, 'Verified documents', Icons.folder_copy_outlined),
        nav(2, 'Learning centre', Icons.psychology_outlined),
        nav(3, 'Settings', Icons.settings_outlined),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              const Icon(Icons.shield_outlined, color: Color(0xff88dac9)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  connected ? 'Cloud connected' : 'On-device processing',
                  style: const TextStyle(
                    color: Color(0xffc4d4e6),
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
  Widget stepper() => Row(
    children: List.generate(
      3,
      (i) => Expanded(
        child: Row(
          children: [
            Container(
              width: 25,
              height: 25,
              decoration: BoxDecoration(
                color: step >= i ? teal : const Color(0xffe2e8ee),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: step > i
                    ? const Icon(Icons.check, size: 15, color: Colors.white)
                    : Text(
                        '${i + 1}',
                        style: TextStyle(
                          color: step >= i ? Colors.white : muted,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                ['Capture', 'Extract', 'Review'][i],
                style: TextStyle(
                  color: step >= i ? navy : muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (i < 2) const Expanded(child: Divider(indent: 6, endIndent: 8)),
          ],
        ),
      ),
    ),
  );
  Widget scan() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      heading(
        'New document',
        'Scan, enhance and extract information into structured English fields.',
      ),
      const SizedBox(height: 22),
      LayoutBuilder(
        builder: (context, c) => Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SizedBox(
              width: c.maxWidth > 650 ? (c.maxWidth - 24) / 3 : c.maxWidth,
              child: stat(
                'Verified documents',
                '${records.length}',
                Icons.verified_outlined,
              ),
            ),
            SizedBox(
              width: c.maxWidth > 650 ? (c.maxWidth - 24) / 3 : c.maxWidth,
              child: stat(
                'Learned labels',
                '${model.labels.length}',
                Icons.auto_awesome_outlined,
              ),
            ),
            SizedBox(
              width: c.maxWidth > 650 ? (c.maxWidth - 24) / 3 : c.maxWidth,
              child: stat(
                'Processing mode',
                connected ? 'Hybrid' : 'Local',
                Icons.shield_outlined,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 22),
      panel(stepper()),
      const SizedBox(height: 18),
      if (step == 3)
        panel(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.check_circle_rounded, size: 52, color: teal),
              const SizedBox(height: 12),
              const Text(
                'Document verified and saved',
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.bold,
                  color: navy,
                ),
              ),
              const SizedBox(height: 7),
              Text(status, style: const TextStyle(color: muted)),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: reset,
                    icon: const Icon(Icons.add),
                    label: const Text('New scan'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => export(records.first, 'PDF'),
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    label: const Text('PDF'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => export(records.first, 'JSON'),
                    icon: const Icon(Icons.data_object),
                    label: const Text('JSON'),
                  ),
                ],
              ),
            ],
          ),
        )
      else
        LayoutBuilder(
          builder: (context, c) {
            final a = uploadPanel(), b = reviewPanel();
            return c.maxWidth > 900
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 4, child: a),
                      const SizedBox(width: 16),
                      Expanded(flex: 5, child: b),
                    ],
                  )
                : Column(children: [a, const SizedBox(height: 15), b]);
          },
        ),
    ],
  );
  Widget uploadPanel() => panel(
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Source document',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: navy,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'JPG, PNG or WebP · up to 12 MB',
          style: TextStyle(color: muted, fontSize: 13),
        ),
        const SizedBox(height: 18),
        Container(
          width: double.infinity,
          height: image.isEmpty ? 220 : 290,
          decoration: BoxDecoration(
            color: const Color(0xfff5f9fb),
            border: Border.all(color: const Color(0xffd4e3e8)),
            borderRadius: BorderRadius.circular(12),
          ),
          child: image.isEmpty
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.cloud_upload_outlined,
                      size: 50,
                      color: teal,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Upload a document image',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: navy,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: busy ? null : choose,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('Choose image'),
                    ),
                    TextButton(
                      onPressed: busy ? null : sample,
                      child: const Text('Try sample invoice'),
                    ),
                  ],
                )
              : ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(
                    base64Decode(image.split(',').last),
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) =>
                        const Center(child: Text('Cannot preview image')),
                  ),
                ),
        ),
        if (image.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  fileName,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: muted),
                ),
              ),
              TextButton(
                onPressed: busy ? null : choose,
                child: const Text('Replace'),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: language,
          decoration: const InputDecoration(labelText: 'OCR language'),
          items: const [
            DropdownMenuItem(value: 'eng', child: Text('English')),
            DropdownMenuItem(value: 'eng+hin', child: Text('English + Hindi')),
            DropdownMenuItem(
              value: 'eng+mar',
              child: Text('English + Marathi'),
            ),
          ],
          onChanged: busy ? null : (v) => setState(() => language = v!),
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: image.isEmpty || busy ? null : process,
            icon: busy
                ? const SizedBox(
                    width: 19,
                    height: 19,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.auto_awesome),
            label: Text(busy ? 'Processing…' : 'Enhance & extract'),
          ),
        ),
        if (status.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            status,
            style: const TextStyle(color: muted, fontSize: 13, height: 1.4),
          ),
        ],
        const SizedBox(height: 13),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text(
            'OCR text / manual input',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          children: [
            TextField(
              controller: rawCtrl,
              maxLines: 7,
              decoration: const InputDecoration(
                hintText:
                    'OCR output appears here. Paste or edit source text if needed.',
              ),
              onChanged: (v) {
                raw = v;
                checkpoint();
              },
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () async {
                      setState(() => busy = true);
                      try {
                        await extractText();
                      } finally {
                        if (mounted) setState(() => busy = false);
                      }
                    },
              child: const Text('Extract from text'),
            ),
          ],
        ),
      ],
    ),
  );
  Widget reviewPanel() => panel(
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Review extracted data',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: navy,
                ),
              ),
            ),
            if (step == 2)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xfffff1dc),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: const Text(
                  'Needs review',
                  style: TextStyle(
                    color: Color(0xffa0661d),
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 7),
        const Text(
          'Correct values and add anything the extractor missed. Nothing is verified until you approve.',
          style: TextStyle(color: muted, fontSize: 13, height: 1.4),
        ),
        const SizedBox(height: 18),
        if (fields.isEmpty) ...[
          Container(
            padding: const EdgeInsets.all(30),
            width: double.infinity,
            decoration: BoxDecoration(
              color: const Color(0xfff5f9fb),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Column(
              children: [
                Icon(Icons.fact_check_outlined, color: muted, size: 44),
                SizedBox(height: 12),
                Text(
                  'Waiting for a document',
                  style: TextStyle(color: navy, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 5),
                Text(
                  'Upload an image or enter fields manually.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: muted, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => setState(() {
              fields['document_type'] = 'general_document';
              step = 2;
            }),
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Enter manually'),
          ),
        ] else ...[
          if (busy) const LinearProgressIndicator(),
          Row(
            children: [
              const Icon(Icons.hub_outlined, color: teal, size: 18),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '$provider · $retrieved retrieved patterns · $learned learned fields',
                  style: const TextStyle(fontSize: 12, color: muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (fields.containsKey('items')) ...[
            invoiceItemsEditor(),
            const SizedBox(height: 16),
          ],
          ...fields.keys
              .where(
                (k) =>
                    k != 'items' &&
                    !derivedKeys.contains(k) &&
                    k != 'ocr_review_note',
              )
              .toList()
              .map(
                (k) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          key: ValueKey('$editorVersion-$k'),
                          initialValue: fields[k],
                          decoration: InputDecoration(
                            labelText: k.replaceAll('_', ' '),
                          ),
                          onChanged: (v) {
                            fields[k] = v;
                            recalculate(fields);
                            confirm = false;
                            checkpoint();
                            setState(() {});
                          },
                        ),
                      ),
                      if (![
                        'document_type',
                        'source_language',
                        'output_language',
                      ].contains(k))
                        IconButton(
                          tooltip: 'Remove field',
                          onPressed: () => setState(() {
                            fields.remove(k);
                            recalculate(fields);
                            confirm = false;
                            checkpoint();
                          }),
                          icon: const Icon(
                            Icons.remove_circle_outline,
                            color: muted,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          if (fields.containsKey('items') || fields.containsKey('total')) ...[
            invoiceSummary(),
            const SizedBox(height: 16),
          ],
          OutlinedButton.icon(
            onPressed: addField,
            icon: const Icon(Icons.add),
            label: const Text('Add missing field'),
          ),
          const SizedBox(height: 15),
          if (validate(fields, acknowledge: confirm).isNotEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xffffefdf),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                validate(fields, acknowledge: confirm).join('\n'),
                style: const TextStyle(color: Color(0xff995718), fontSize: 12),
              ),
            ),
          const Divider(height: 28),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: learn,
            onChanged: (v) => setState(() => learn = v!),
            title: const Text(
              'Learn from verified corrections',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'Store pattern feedback on this device.',
              style: TextStyle(fontSize: 12),
            ),
            controlAffinity: ListTileControlAffinity.leading,
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: confirm,
            onChanged: (v) => setState(() => confirm = v!),
            title: const Text(
              'I checked the data against the document',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            controlAffinity: ListTileControlAffinity.leading,
          ),
          const SizedBox(height: 7),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed:
                  !confirm ||
                      busy ||
                      validate(fields, acknowledge: confirm).isNotEmpty
                  ? null
                  : approve,
              icon: const Icon(Icons.verified_outlined),
              label: const Text('Approve & save JSON'),
            ),
          ),
        ],
      ],
    ),
  );
  void setInvoiceItems(
    List<Map<String, String>> items, {
    bool rebuild = false,
  }) {
    fields['items'] = jsonEncode(items);
    recalculate(fields);
    confirm = false;
    if (rebuild) editorVersion++;
    checkpoint();
    setState(() {});
  }

  Widget invoiceItemsEditor() {
    final items = parseItems(fields['items']);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xffdce5ee)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Invoice line items',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: navy,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  items.add({
                    'description': '',
                    'quantity': '',
                    'unit_price': '',
                    'amount': '',
                  });
                  setInvoiceItems(items, rebuild: true);
                },
                icon: const Icon(Icons.add),
                label: const Text('Add item'),
              ),
            ],
          ),
          if (items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No reliable item rows yet. Add the missing items from the invoice.',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ),
          for (var i = 0; i < items.length; i++) ...[
            const Divider(height: 18),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    key: ValueKey('$editorVersion-item-$i-description'),
                    initialValue: items[i]['description'],
                    decoration: InputDecoration(
                      labelText: 'Item ${i + 1} description',
                    ),
                    onChanged: (v) {
                      items[i]['description'] = v;
                      setInvoiceItems(items);
                    },
                  ),
                ),
                IconButton(
                  tooltip: 'Remove item',
                  onPressed: () {
                    items.removeAt(i);
                    setInvoiceItems(items, rebuild: true);
                  },
                  icon: const Icon(Icons.remove_circle_outline, color: muted),
                ),
              ],
            ),
            const SizedBox(height: 9),
            for (final entry in {
              'quantity': 'Quantity',
              'unit_price': 'Unit price',
              'amount': 'Printed line total',
            }.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextFormField(
                  key: ValueKey('$editorVersion-item-$i-${entry.key}'),
                  initialValue: items[i][entry.key],
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(labelText: entry.value),
                  onChanged: (v) {
                    items[i][entry.key] = v;
                    setInvoiceItems(items);
                  },
                ),
              ),
            Text(
              'Calculated line total: ${items[i]['calculated_amount'] ?? '—'}',
              style: const TextStyle(fontWeight: FontWeight.w700, color: teal),
            ),
          ],
        ],
      ),
    );
  }

  Widget invoiceSummary() {
    final currency = fields['currency'] ?? '';
    String show(String k) => ((fields[k] ?? '').isEmpty
        ? 'Not extracted'
        : '$currency ${fields[k]}'.trim());
    Widget amountRow(String label, String key, {bool bold = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: navy,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ),
          Text(
            show(key),
            style: TextStyle(
              color: navy,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pale,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Invoice calculation',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: navy,
            ),
          ),
          const SizedBox(height: 8),
          if (fields.containsKey('total_quantity'))
            Text(
              'Total quantity: ${fields['total_quantity']}',
              style: const TextStyle(color: navy),
            ),
          if ((fields['subtotal'] ?? '').isNotEmpty)
            amountRow('Printed subtotal', 'subtotal'),
          amountRow('Calculated item subtotal', 'calculated_subtotal'),
          amountRow('Tax', 'tax'),
          if (fields.containsKey('tax_rate'))
            Text(
              'Effective tax rate: ${fields['tax_rate']}%',
              style: const TextStyle(color: muted, fontSize: 12),
            ),
          if ((fields['discount'] ?? '').isNotEmpty)
            amountRow('Discount', 'discount'),
          const Divider(),
          amountRow('Printed invoice total', 'total', bold: true),
          amountRow(
            'Calculated grand total',
            'calculated_grand_total',
            bold: true,
          ),
          if (fields.containsKey('total_difference'))
            amountRow('Difference (calculated − printed)', 'total_difference'),
          if ((fields['ocr_review_note'] ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                fields['ocr_review_note']!,
                style: const TextStyle(color: Color(0xff995718), fontSize: 12),
              ),
            ),
          if ((fields['calculation_warning'] ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                fields['calculation_warning']!,
                style: const TextStyle(
                  color: Color(0xff995718),
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget library() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      heading(
        'Verified documents',
        'Search, view and export the information you approved.',
      ),
      const SizedBox(height: 20),
      panel(
        Column(
          children: [
            TextField(
              controller: searchCtrl,
              onChanged: (v) => setState(() => query = v.toLowerCase()),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search vendor, invoice number or any field',
              ),
            ),
            const SizedBox(height: 18),
            if (records
                .where((d) => jsonEncode(d).toLowerCase().contains(query))
                .isEmpty)
              const Padding(
                padding: EdgeInsets.all(45),
                child: Column(
                  children: [
                    Icon(Icons.folder_open_outlined, size: 50, color: muted),
                    SizedBox(height: 12),
                    Text('No matching verified documents'),
                  ],
                ),
              ),
            ...records
                .where((d) => jsonEncode(d).toLowerCase().contains(query))
                .map(
                  (d) => ListTile(
                    contentPadding: const EdgeInsets.symmetric(vertical: 6),
                    leading: const CircleAvatar(
                      backgroundColor: pale,
                      child: Icon(Icons.description_outlined, color: teal),
                    ),
                    title: Text(
                      value(d, 'vendor_name').isEmpty
                          ? d['name']
                          : value(d, 'vendor_name'),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: navy,
                      ),
                    ),
                    subtitle: Text(
                      '${value(d, 'invoice_number')} · ${value(d, 'document_type').replaceAll('_', ' ')}',
                    ),
                    onTap: () => detail(d),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) {
                        if (v == 'Delete') {
                          remove(d);
                        } else {
                          export(d, v);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'PDF', child: Text('Export PDF')),
                        PopupMenuItem(
                          value: 'JSON',
                          child: Text('Export JSON'),
                        ),
                        PopupMenuItem(
                          value: 'Delete',
                          child: Text('Delete local copy'),
                        ),
                      ],
                    ),
                  ),
                ),
          ],
        ),
      ),
    ],
  );
  Widget learning() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      heading(
        'Learning centre',
        'The local student extractor improves through approved examples, not unverified AI guesses.',
      ),
      const SizedBox(height: 22),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          SizedBox(
            width: 250,
            child: stat(
              'Approved examples',
              '${model.examples}',
              Icons.school_outlined,
            ),
          ),
          SizedBox(
            width: 250,
            child: stat(
              'Learned labels',
              '${model.labels.length}',
              Icons.account_tree_outlined,
            ),
          ),
          SizedBox(
            width: 250,
            child: stat(
              'Retrievable layouts',
              '${model.templates.length}',
              Icons.hub_outlined,
            ),
          ),
        ],
      ),
      const SizedBox(height: 18),
      panel(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Student model · smart-pattern-1',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 19,
                color: navy,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Character-pattern encoder, cosine similarity retrieval and evidence-only field decoder. A new label mapping is used after at least two consistent verified examples. No historic invoice values are copied to a new document.',
              style: TextStyle(height: 1.5, color: muted),
            ),
            const SizedBox(height: 18),
            if (model.labels.isEmpty)
              const Text(
                'Approve two or more similar documents with learning enabled to start building patterns.',
                style: TextStyle(color: teal),
              ),
            ...model.labels.entries.map(
              (e) => ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(e.key),
                subtitle: Text(
                  e.value.entries
                      .map((p) => '${p.key}: ${p.value} examples')
                      .join(' · '),
                ),
                leading: const Icon(Icons.link, color: teal),
              ),
            ),
            const Divider(),
            const Text(
              'Image processing feedback',
              style: TextStyle(fontWeight: FontWeight.bold, color: navy),
            ),
            const SizedBox(height: 8),
            Text(
              model.vision.isEmpty
                  ? 'No verified image-quality profiles yet.'
                  : jsonEncode(model.vision),
              style: const TextStyle(color: muted),
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      panel(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Teacher AI routing',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: navy,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              connected
                  ? 'Optional cloud teachers are routed by the backend using approved feedback and quota cooldowns.'
                  : 'Local mode is active. Configure the Render backend to use eligible free cloud teachers.',
              style: const TextStyle(color: muted, height: 1.5),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => setState(() => page = 3),
              child: const Text('Connection settings'),
            ),
          ],
        ),
      ),
    ],
  );
  Widget settings() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      heading(
        'Settings',
        'Configure an optional backend. By default, images and documents stay on this device.',
      ),
      const SizedBox(height: 20),
      panel(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Backend connection',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: navy,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: apiCtrl,
              decoration: const InputDecoration(
                labelText: 'Render backend URL',
                hintText: 'https://your-backend.onrender.com',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: tokenCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Supabase access token (session only)',
              ),
            ),
            const SizedBox(height: 12),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: allowCloud,
              onChanged: (v) => setState(() => allowCloud = v!),
              title: const Text(
                'Allow configured free AI providers to process OCR text',
              ),
              subtitle: const Text(
                'Do not enable for sensitive documents unless you accept provider data handling.',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              children: [
                FilledButton(
                  onPressed: () async {
                    api = apiCtrl.text.trim();
                    token = tokenCtrl.text.trim();
                    if (Uri.tryParse(api)?.isAbsolute != true ||
                        !api.startsWith('https://')) {
                      toast('Enter an HTTPS backend URL.');
                      return;
                    }
                    try {
                      await request('health', method: 'GET');
                      setState(() => connected = true);
                      toast('Backend reachable.');
                    } catch (_) {
                      setState(() => connected = false);
                      toast(
                        'Could not connect. Local processing remains available.',
                      );
                    }
                  },
                  child: const Text('Test & connect'),
                ),
                OutlinedButton(
                  onPressed: () => setState(() {
                    connected = false;
                    token = '';
                    tokenCtrl.clear();
                    allowCloud = false;
                  }),
                  child: const Text('Disconnect'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              connected
                  ? 'Backend reachable; authentication required for protected endpoints.'
                  : 'Local mode active',
              style: TextStyle(color: connected ? teal : muted),
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      panel(
        const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Privacy & storage',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: navy,
              ),
            ),
            SizedBox(height: 10),
            Text(
              'Verified records and learned patterns are stored in this browser. Clearing browser storage removes them. Export JSON or PDF before clearing data. Native mobile and cloud deployment require additional setup.',
              style: TextStyle(color: muted, height: 1.5),
            ),
          ],
        ),
      ),
    ],
  );
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final wide = c.maxWidth >= 1000;
      return Scaffold(
        body: SafeArea(
          child: Row(
            children: [
              if (wide) sidebar(),
              Expanded(
                child: Column(
                  children: [
                    Container(
                      color: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 15,
                      ),
                      child: Row(
                        children: [
                          if (!wide) ...[
                            Image.asset(
                              'assets/branding/app_logo.png',
                              height: 30,
                            ),
                            const SizedBox(width: 8),
                          ],
                          const Expanded(
                            child: Text(
                              'SmartExtract AI',
                              style: TextStyle(
                                color: navy,
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          const Icon(Icons.circle, color: teal, size: 9),
                          const SizedBox(width: 7),
                          Text(
                            connected ? 'Backend reachable' : 'Local workspace',
                            style: const TextStyle(color: muted, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.all(wide ? 28 : 16),
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1440),
                            child: [scan, library, learning, settings][page](),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: page,
                onDestinationSelected: (v) => setState(() => page = v),
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.document_scanner_outlined),
                    label: 'Scan',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.folder_outlined),
                    label: 'Documents',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.psychology_outlined),
                    label: 'Learning',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.settings_outlined),
                    label: 'Settings',
                  ),
                ],
              ),
      );
    },
  );
}
