import 'package:flutter/foundation.dart' show kIsWeb;
import 'dart:ui' as ui;
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'engine.dart';
import 'invoice.dart';
import 'platform_native.dart'
    if (dart.library.js_interop) 'platform_web.dart'
    as platform;
import 'native_auth_stub.dart'
    if (dart.library.io) 'native_auth.dart'
    as nativeAuth;

const navy = Color(0xff242520),
    teal = Color(0xffc44915),
    pale = Color(0xffffeadb),
    muted = Color(0xff726e65),
    bg = Color(0xfff8f6f1);
void main() => runApp(const SmartExtractApp());

class ApiRequestFailure implements Exception {
  const ApiRequestFailure(this.statusCode, this.detail);
  final int statusCode;
  final String detail;
}

String cloudFailureMessage(Object error) {
  if (error is ApiRequestFailure) {
    if (error.statusCode == 401) {
      return 'Google session expired or rejected. Sign out, sign in again, then retry.';
    }
    if (error.statusCode == 503) return 'Cloud authentication is not configured.';
    return 'Cloud API returned ${error.statusCode}${error.detail.isEmpty ? '' : ': ${error.detail}'}';
  }
  if (error is TimeoutException) return 'Cloud request timed out. Retry when the connection is stable.';
  return 'Could not reach the cloud API. Check internet access and retry.';
}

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

class _WorkspaceState extends State<Workspace> with WidgetsBindingObserver {
  bool nativeSignedIn = false, nativeBusy = false, nativeNeedsProfile = false;
  static const _lockStorage = FlutterSecureStorage();
  static const _lockPinKey = 'smart_extract_app_lock_pin_v1';
  bool lockReady = false, appLockEnabled = false, appLocked = false;
  final lockPinController = TextEditingController();
  String nativeUserId = '', nativeEmail = '', nativeGoogleName = '', nativeError = '';
  final nativeName = TextEditingController();
  final nativeShop = TextEditingController();
  final nativePhone = TextEditingController();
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
      api = const String.fromEnvironment('API_BASE_URL'),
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
    WidgetsBinding.instance.addObserver(this);
    if (kIsWeb) {
      lockReady = true;
    } else {
      _loadAppLock();
    }
    connected = api.trim().isNotEmpty;
    final last = platform.read('se_currency');
    if (['INR', 'USD', 'EUR', 'GBP'].contains(last)) currency = last;
    try {
      final r = platform.read('se_records_v1');
      if (r.isNotEmpty)
        records = (jsonDecode(r) as List)
            .map((x) => Map<String, dynamic>.from(x))
            .toList();
      final d = platform.read('se_draft_v1');
      if (d.isNotEmpty) {
        final m = jsonDecode(d);
        editingScan = m['editingScan'];
        scannedSale = m['scannedSale'] ?? true;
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!kIsWeb &&
        appLockEnabled &&
        nativeSignedIn &&
        state != AppLifecycleState.resumed &&
        !appLocked) {
      setState(() => appLocked = true);
    }
  }

  Future<void> _loadAppLock() async {
    try {
      final pin = await _lockStorage.read(key: _lockPinKey);
      if (mounted) {
        setState(() {
          appLockEnabled = pin != null && pin.isNotEmpty;
          appLocked = appLockEnabled;
          lockReady = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => lockReady = true);
    }
  }

  Future<void> _configureAppLock() async {
    final pin = TextEditingController();
    final enabled = appLockEnabled;
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(enabled ? 'Change app lock PIN' : 'Set up app lock'),
        content: TextField(
          controller: pin,
          autofocus: true,
          obscureText: true,
          keyboardType: TextInputType.number,
          maxLength: 6,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'Six-digit passcode',
            helperText: 'Stored securely on this device.',
          ),
        ),
        actions: [
          if (enabled)
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Remove lock'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (!RegExp(r'^\\d{6}    nativeShop.dispose();
    nativePhone.dispose();
    draftTimer?.cancel();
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

  Future<void> signInMobileWithGoogle() async {
    if (nativeBusy) return;
    setState(() { nativeBusy = true; nativeError = ''; });
    try {
      final account = await nativeAuth.signInWithGoogle();
      final rawProfile = platform.read('se_native_profile_v1');
      Map<String, dynamic> saved = {};
      if (rawProfile.isNotEmpty) {
        final value = jsonDecode(rawProfile);
        if (value is Map) saved = Map<String, dynamic>.from(value);
      }
      if ((saved['google_id'] ?? '').toString().isNotEmpty &&
          saved['google_id'] != account['id']) {
        throw StateError('Sign in with the Google account previously used on this device.');
      }
      nativeUserId = account['id']!;
      nativeEmail = account['email']!;
      nativeGoogleName = account['name']!;
      token = account['id_token']!;
      nativeName.text = (saved['name'] ?? nativeGoogleName).toString();
      nativeShop.text = (saved['shop'] ?? '').toString();
      nativePhone.text = (saved['phone'] ?? '').toString();
      setState(() {
        nativeNeedsProfile = saved['google_id'] != account['id'];
        nativeSignedIn = !nativeNeedsProfile;
      });
    } catch (e) {
      setState(() => nativeError = e.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (mounted) setState(() => nativeBusy = false);
    }
  }

  void saveMobileProfile() {
    final phone = nativePhone.text.replaceAll(RegExp(r'[^0-9]'), '');
    final number = phone.startsWith('91') && phone.length == 12
        ? phone.substring(2) : phone;
    if (nativeName.text.trim().isEmpty || nativeShop.text.trim().isEmpty) {
      setState(() => nativeError = 'Enter your full name and shop or business name.');
      return;
    }
    if (!RegExp(r'^[6-9]\d{9}$').hasMatch(number)) {
      setState(() => nativeError = 'Enter a valid 10-digit Indian mobile number.');
      return;
    }
    final profile = <String, String>{
      'google_id': nativeUserId,
      'email': nativeEmail,
      'name': nativeName.text.trim(),
      'shop': nativeShop.text.trim(),
      'phone': '+91$number',
    };
    if (!platform.save('se_native_profile_v1', jsonEncode(profile))) {
      setState(() => nativeError = 'Could not save the profile on this device.');
      return;
    }
    setState(() { nativeNeedsProfile = false; nativeSignedIn = true; nativeError = ''; });
  }

  Future<void> signOutMobileGoogle() async {
    try { await nativeAuth.signOutGoogle(); } catch (_) {}
    if (mounted) setState(() { nativeSignedIn = false; nativeNeedsProfile = false; nativeUserId = ''; token = ''; });
  }

  Widget mobileSignIn() => Scaffold(
    backgroundColor: bg,
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Card(
              color: Colors.white,
              elevation: 1,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.layers_rounded, size: 42, color: teal),
                    const SizedBox(height: 14),
                    Text(nativeNeedsProfile ? 'Set up your business profile' : 'Sign in to SmartExtract',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 25, fontWeight: FontWeight.bold, color: navy)),
                    const SizedBox(height: 8),
                    Text(nativeNeedsProfile ? 'Verified Google account · $nativeEmail' : 'Continue with your Google account to manage invoices.',
                      textAlign: TextAlign.center, style: const TextStyle(color: muted)),
                    const SizedBox(height: 24),
                    if (!nativeNeedsProfile) FilledButton.icon(
                      onPressed: nativeBusy ? null : signInMobileWithGoogle,
                      icon: nativeBusy ? const SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.account_circle_outlined),
                      label: Text(nativeBusy ? 'Connecting to Google…' : 'Continue with Google'),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    ),
                    if (nativeNeedsProfile) ...[
                      TextField(controller: nativeName, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Full name')),
                      const SizedBox(height: 12),
                      TextField(controller: nativeShop, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Shop or business name')),
                      const SizedBox(height: 12),
                      TextField(controller: nativePhone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Mobile number', prefixText: '+91 ')),
                      const SizedBox(height: 8),
                      const Text('Phone number is for customer contact. No SMS verification is sent.', style: TextStyle(color: muted, fontSize: 13)),
                      const SizedBox(height: 16),
                      FilledButton(onPressed: saveMobileProfile, child: const Text('Save profile and continue')),
                    ],
                    if (nativeError.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(nativeError, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xffaf3020))),
                    ],
                    const SizedBox(height: 12),
                    const Text('Your billing documents stay on this device.', textAlign: TextAlign.center, style: TextStyle(color: muted, fontSize: 12)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Timer? draftTimer;
  String previewSource = '';
  Uint8List? previewData;
  Uint8List preview() {
    if (previewSource != image || previewData == null) {
      previewData = base64Decode(image.split(',').last);
      previewSource = image;
    }
    return previewData!;
  }

  void checkpoint() {
    draftTimer?.cancel();
    if (step == 2) {
      draftTimer = Timer(const Duration(milliseconds: 350), saveDraft);
      return;
    }
    saveDraft();
  }

  void saveDraft() {
    if (step == 3) return;
    final payload = jsonEncode({
      'name': fileName,
      'editingScan': editingScan,
      'scannedSale': scannedSale,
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
    editingScan = null;
    scannedSale = true;
    draftTimer?.cancel();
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
      setState(() {
        busy = true;
        status = 'Opening document…';
      });
      final s = await platform.document(language);
      if (s.isEmpty) return;
      final data = jsonDecode(s);
      if (data['error'] != null) {
        toast(data['error']);
        return;
      }
      if (data['text'] != null) {
        reset();
        fileName = data['name'];
        rawCtrl.text = data['text'];
        await extractText();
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
      toast('Could not read this document.');
    } finally {
      if (mounted)
        setState(() {
          busy = false;
          if (status == 'Opening document…') status = '';
        });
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
    if (response.statusCode >= 400) {
      String detail = '';
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) detail = (decoded['detail'] ?? '').toString();
      } catch (_) {}
      throw ApiRequestFailure(response.statusCode, detail);
    }
    return Map<String, dynamic>.from(jsonDecode(response.body));
  }

  int scanId = 0;
  bool recognizing = false;
  void stopScan() {
    scanId++;
    platform.cancelScan();
    setState(() {
      recognizing = false;
      busy = false;
      status = 'Scan stopped. Retry or enter an invoice manually.';
    });
  }

  Future<void> process() async {
    if (busy || image.isEmpty) return;
    setState(() {
      busy = true;
      recognizing = true;
      status = 'Loading scanner…';
      step = 1;
      confirm = false;
    });
    final id = ++scanId;
    final timer = Timer.periodic(const Duration(milliseconds: 500), (t) {
      if (!mounted || id != scanId || !recognizing) {
        t.cancel();
        return;
      }
      final next = platform.scanProgress();
      if (next.isNotEmpty && status != next) setState(() => status = next);
    });
    try {
      Map<String, dynamic> recognized;
      try {
        recognized = Map<String, dynamic>.from(
          jsonDecode(
            await platform
                .ocr(image, language, model.preference())
                .timeout(
                  const Duration(seconds: 40),
                  onTimeout: () {
                    platform.cancelScan();
                    throw TimeoutException('Scan timed out');
                  },
                ),
          ),
        );
      } catch (e) {
        if (id != scanId) return;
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
      if (!mounted || id != scanId) return;
      recognizing = false;
      raw = recognized['text'] ?? '';
      if (raw.trim().isEmpty) throw StateError('Empty scan');
      rawCtrl.text = raw;
      quality = recognized['quality'] ?? recognized['quality_bucket'] ?? '';
      variant = recognized['variant'] ?? recognized['ocr_variant'] ?? '';
      setState(() => status = 'Preparing your invoice…');
      await extractText();
    } catch (e) {
      if (mounted && id == scanId)
        setState(() {
          status =
              'Scan incomplete. Retry, paste text below or use New invoice.';
        });
    } finally {
      timer.cancel();
      if (mounted && id == scanId)
        setState(() {
          busy = false;
          recognizing = false;
        });
    }
  }

  Future<void> extractText() async {
    raw = rawCtrl.text;
    final result = rules(raw, language);
    final patterns = model;
    learned = patterns.apply(raw, result);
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
      } catch (e) {
        status = cloudFailureMessage(e);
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
    if (invoiceMode && result['document_type'] == 'general_document')
      result['document_type'] = 'invoice';
    ensureInvoice(result);
    if (invoiceCandidate(result)) {
      result.putIfAbsent('paid', () => '');
      if ((result['currency'] ?? '').isEmpty) result['currency'] = currency;
    }
    if (invoiceCandidate(result)) result.putIfAbsent('discount', () => '');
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
          : status.startsWith('Cloud ')
          ? '$status Local extraction is ready; review it before saving.'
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
      } catch (e) {
        toast('Saved locally. Cloud draft failed: ${cloudFailureMessage(e)}');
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

  bool scannedSale = true;
  String? editingScan;
  void selectMoney(String code) {
    if (['INR', 'USD', 'EUR', 'GBP'].contains(code) &&
        cart.isEmpty &&
        price.isEmpty) {
      currency = code;
      platform.save('se_currency', code);
    }
  }

  Future<void> approve() async {
    if (!confirm || busy) return;
    recalculate(fields);
    final errors = validate(fields, acknowledge: confirm);
    if (errors.isNotEmpty) {
      toast(errors.first);
      return;
    }
    final output = structuredFields(fields, acknowledged: confirm);
    final sale = invoiceCandidate(fields) && scannedSale;
    if (sale) {
      if (!validPhone(fields['customer_phone'] ?? ''))
        return toast('Check the customer phone number.');
      final code = (fields['currency'] ?? '').trim().toUpperCase();
      if (!['INR', 'USD', 'GBP', 'EUR'].contains(code))
        return toast('Choose INR, USD, EUR or GBP in the currency field.');
      final total =
          parseMoney(fields['total'] ?? '') ??
          parseMoney(fields['calculated_grand_total'] ?? '');
      final paidText = (fields['paid'] ?? '').trim();
      final received = paidText.isEmpty ? 0.0 : parseMoney(paidText);
      if (total == null ||
          total < 0 ||
          received == null ||
          received < 0 ||
          received > total)
        return toast('Check the invoice total and amount received.');
      final id = (fields['invoice_number'] ?? '').trim();
      if (id.isNotEmpty &&
          records.any(
            (d) =>
                value(d, 'entry') == 'sale' &&
                value(d, 'invoice_number').toLowerCase() == id.toLowerCase() &&
                value(d, 'currency') == code &&
                value(d, 'vendor_name').trim().toLowerCase() ==
                    (fields['vendor_name'] ?? '').trim().toLowerCase() &&
                d['id'] != editingScan,
          ))
        return toast('This invoice is already in sales. Check its number.');
      output.addAll({
        'entry': 'sale',
        'currency': code,
        'total': formatMoney(total),
        'paid': formatMoney(received),
        'customer_name': (fields['customer_name'] ?? '').trim().isEmpty
            ? 'Walk-in'
            : fields['customer_name'],
      });
    } else {
      output.remove('entry');
    }
    final doc = <String, dynamic>{
      'id': editingScan ?? DateTime.now().microsecondsSinceEpoch.toString(),
      'name': fileName.isEmpty ? 'Manual document' : fileName,
      'saved': DateTime.now().toIso8601String(),
      'fields': output,
      'raw': raw,
      'learn': learn,
      'quality': quality,
      'variant': variant,
      'provider': provider,
    };
    final updated = [doc, ...records.where((d) => d["id"] != editingScan)];
    if (!platform.save('se_records_v1', jsonEncode(updated))) {
      toast('Local storage is full. Export your data first.');
      return;
    }
    setState(() {
      records = updated;
      step = 3;
      confirm = false;
      editingScan = null;
      if (sale) selectMoney(output['currency']);
      status = sale
          ? 'Added to sales · ${output["currency"]} ${output["total"]}'
          : 'Saved as a document only.';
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
    if (value(d, 'entry') == 'sale') f['tax_rate'] = value(d, 'tax_rate');
    if (type == 'PDF' && missingCalculation(f) != null) {
      repair(d);
      return;
    }
    if (type == 'PDF') {
      platform.pdf(jsonEncode(f), '$name.pdf');
    } else {
      platform.download(
        const JsonEncoder.withIndent('  ').convert(f),
        '$name.json',
        'application/json',
      );
    }
    toast('$type export prepared.');
  }

  void repair(Map<String, dynamic> d) {
    if (busy || step == 2 || image.isNotEmpty && step != 3) {
      toast('Finish the current scan first.');
      return;
    }
    reset();
    setState(() {
      editingScan = d['id'];
      raw = d['raw']?.toString() ?? '';
      rawCtrl.text = raw;
      fields.addAll(rules(raw, 'eng'));
      for (final e in (d['fields'] as Map).entries) {
        if (e.value != null &&
            e.value.toString().isNotEmpty &&
            e.key != 'items')
          fields[e.key] = e.value.toString();
      }
      final oldRows = parseItems(d['fields']['items']);
      if (oldRows.isNotEmpty) {
        for (final row in oldRows) {
          final p = parseMoney(row['unit_price'] ?? '') ?? 0;
          final q = parseMoney(row['quantity'] ?? '') ?? 0;
          final printed = parseMoney(row['amount'] ?? '');
          if (p >= 1000 &&
              p == p.roundToDouble() &&
              (printed == null || (p * q - printed).abs() > 0.01)) {
            row['ocr_unit_price'] = row['unit_price']!;
            row['unit_price'] = '';
            fields['ocr_review_note'] =
                'Check missing decimal points in the unit prices before approving.';
          }
        }
        fields['items'] = jsonEncode(oldRows);
      }
      fields['document_type'] = 'invoice';
      ensureInvoice(fields);
      fields.putIfAbsent('paid', () => '');
      fileName = 'Corrected ${d["name"]}';
      page = 1;
      step = 2;
      status =
          'Check the date and enter missing amounts. Approval updates this record.';
    });
    checkpoint();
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
              children: [
                if (invoiceCandidate(d['fields']) &&
                    value(d, 'entry') != 'sale')
                  TextButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      repair(d);
                    },
                    child: const Text('Review & add to sales'),
                  ),
                if (invoiceCandidate(d['fields']))
                  invoiceSummary({
                    for (final e in (d['fields'] as Map).entries)
                      e.key.toString(): e.value is List
                          ? jsonEncode(e.value)
                          : e.value?.toString() ?? '',
                  }),
                ...Map<String, dynamic>.from(d['fields']).entries
                    .where(
                      (e) =>
                          !invoiceCandidate(d['fields']) ||
                          (!derivedKeys.contains(e.key) && e.key != 'items'),
                    )
                    .map(
                      (e) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Text(
                          '${e.key.replaceAll('_', ' ')}: ${e.value}',
                        ),
                      ),
                    )
                    .toList(),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => export(d, 'JSON'),
            child: const Text('JSON'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              export(d, 'PDF');
            },
            child: Text(
              missingCalculation(d['fields']) == null ? 'PDF' : 'Fix invoice',
            ),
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
          'Linked payments and stock changes will also be reversed.',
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
    child: Material(type: MaterialType.transparency, child: child),
  );
  bool invoiceMode = true;
  Widget scan() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (step < 2)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('Invoice')),
              ButtonSegment(value: false, label: Text('Auto detect')),
            ],
            selected: {invoiceMode},
            onSelectionChanged: busy
                ? null
                : (v) => setState(() => invoiceMode = v.first),
          ),
        ),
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
          'PDF, DOCX, TXT, CSV or image · up to 12 MB',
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
                      'Import an invoice',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: navy,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: busy ? null : choose,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('Choose file'),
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
                    preview(),
                    cacheWidth: 900,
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
          isExpanded: true,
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
        if (recognizing)
          TextButton(onPressed: stopScan, child: const Text('Stop scan')),
        if (!busy && image.isNotEmpty && step != 3)
          TextButton(onPressed: () => go(5), child: const Text('New invoice')),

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
                  'Choose a file or enter fields manually.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: muted, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => setState(() {
              fields['document_type'] = invoiceMode
                  ? 'invoice'
                  : 'general_document';
              ensureInvoice(fields);
              step = 2;
            }),
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Enter manually'),
          ),
        ] else ...[
          if (busy) const LinearProgressIndicator(),
          if (!fields.containsKey('items'))
            OutlinedButton(
              onPressed: () => setState(() {
                fields['document_type'] = 'invoice';
                ensureInvoice(fields);
                confirm = false;
                editorVersion++;
              }),
              child: const Text('Calculate as invoice'),
            ),
          if (invoiceCandidate(fields))
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Add to sales dashboard'),
              subtitle: Text(
                scannedSale
                    ? 'Uses printed total when available. Blank payment means unpaid.'
                    : 'Document only. Use for supplier purchases.',
              ),
              value: scannedSale,
              onChanged: (v) => setState(() {
                scannedSale = v;
                checkpoint();
                confirm = false;
              }),
            ),
          if (fields.containsKey('items')) invoiceSummary(),
          if (missingCalculation(fields) != null)
            Text(
              missingCalculation(fields)!,
              style: const TextStyle(color: teal),
            ),
          if (fields.containsKey('items')) ...[
            invoiceItemsEditor(),
            const SizedBox(height: 16),
          ],
          ...[
                for (final k in [
                  'invoice_number',
                  'paid',
                  'tax',
                  'discount',
                  'total',
                  'subtotal',
                ])
                  if (fields.containsKey(k)) k,
                ...fields.keys.where(
                  (k) => ![
                    'invoice_number',
                    'paid',
                    'tax',
                    'discount',
                    'total',
                    'subtotal',
                  ].contains(k),
                ),
              ]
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
                            labelText: k == 'tax'
                                ? 'Tax amount (optional)'
                                : k == 'paid'
                                ? 'Amount received'
                                : k.replaceAll('_', ' '),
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
              'Remember corrections',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'For similar documents on this device.',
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
              label: const Text('Approve & save'),
            ),
          ),
          const SizedBox(height: 80),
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
            if (items[i].containsKey('ocr_unit_price'))
              Text(
                'Check price read as ${items[i]["ocr_unit_price"]}. Enter the correct amount below.',
              ),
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

  Widget invoiceSummary([Map<String, String>? data]) {
    final fields = data ?? this.fields;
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
          for (final item in parseItems(fields['items'])) ...[
            const Divider(height: 18),
            Text(
              item['description'] ?? '',
              style: const TextStyle(fontWeight: FontWeight.bold, color: navy),
            ),
            Text(
              "${item['quantity']} × ${(item['unit_price'] ?? '').isEmpty ? '?' : item['unit_price']} = ${item['calculated_amount'] ?? '—'}",
              style: const TextStyle(fontSize: 16, color: navy),
            ),
          ],
          const Divider(height: 18),
          if (fields.containsKey('total_quantity'))
            Text(
              'Total quantity: ${fields['total_quantity']}',
              style: const TextStyle(color: navy),
            ),
          if ((fields['subtotal'] ?? '').isNotEmpty)
            amountRow('Printed subtotal', 'subtotal'),
          amountRow('Calculated item subtotal', 'calculated_subtotal'),
          if ((fields['tax'] ?? '').isNotEmpty)
            amountRow('Tax', 'tax')
          else if ([
            'cgst',
            'sgst',
            'igst',
          ].any((k) => (fields[k] ?? '').isNotEmpty)) ...[
            for (final k in ['cgst', 'sgst', 'igst'])
              if ((fields[k] ?? '').isNotEmpty) amountRow(k.toUpperCase(), k),
          ] else
            const Text('No tax added'),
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
            (fields['tax'] ?? '').isEmpty
                ? 'Calculated total'
                : 'If tax is extra',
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

  void backup() {
    final images = <String, String>{};
    for (final k in stock.keys) {
      final bytes = platform.read(photoKey(k));
      if (bytes.isNotEmpty) images[k] = bytes;
    }
    final now = DateTime.now();
    platform.download(
      jsonEncode({
        'format': 'smart-extract-v1',
        'saved': now.toIso8601String(),
        'records': records,
        'photos': images,
        'currency': currency,
      }),
      'SmartExtract-backup-${now.millisecondsSinceEpoch}.json',
      'application/json',
    );
  }

  Future<void> restore() async {
    try {
      final raw = await platform.backupInput();
      if (raw.isEmpty) return;
      final data = jsonDecode(raw);
      if (data is! Map || data['format'] != 'smart-extract-v1')
        throw const FormatException();
      final ids = records.map((d) => d['id']).toSet();
      final extra = <Map<String, dynamic>>[];
      for (final d in data['records'] as List) {
        if (d is! Map<String, dynamic> ||
            d['id'] is! String ||
            d['name'] is! String ||
            d['fields'] is! Map ||
            DateTime.tryParse(d['saved'].toString()) == null)
          throw const FormatException();
        if (value(d, 'entry') == 'sale' &&
            (parseMoney(value(d, 'total')) == null || due(d) < 0))
          throw const FormatException();
        if (ids.add(d['id'])) extra.add(d);
      }
      final pics = <String, String>{};
      for (final e in (data['photos'] as Map).entries) {
        final key = photoKey(e.key);
        if (platform.read(key).isNotEmpty) continue;
        final bytes = base64Decode(e.value);
        if (bytes.length > 100000 ||
            bytes.length < 8 ||
            bytes[0] != 137 ||
            bytes[1] != 80)
          throw const FormatException();
        pics[key] = e.value;
      }
      if (!mounted) return;
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Restore backup?'),
          content: Text(
            'Add ${extra.length} records and ${pics.length} photos. Existing IDs and photos are kept. Only restore files you trust.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Restore'),
            ),
          ],
        ),
      );
      if (yes != true) return;
      final merged = [...records, ...extra]
        ..sort((a, b) => b['saved'].compareTo(a['saved']));
      if (!persist(merged)) return;
      var missed = 0;
      for (final e in pics.entries) {
        if (!platform.save(e.key, e.value)) missed++;
      }
      photos.clear();
      selectMoney(data['currency'] ?? currency);
      toast(
        missed == 0
            ? 'Restored ${extra.length} records and ${pics.length} photos.'
            : 'Records restored. Storage full for $missed photos.',
      );
    } on FormatException {
      toast('This file is not a valid SmartExtract JSON backup.');
    } catch (_) {
      toast('Could not read this backup. Select a SmartExtract JSON file and check device storage.');
    }
  }

  Widget library() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      heading(
        'Verified documents',
        'Backups contain unencrypted records and product photos. Keep them private.',
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: backup,
            icon: const Icon(Icons.download),
            label: const Text('Back up'),
          ),
          OutlinedButton.icon(
            onPressed: restore,
            icon: const Icon(Icons.restore),
            label: const Text('Restore'),
          ),
        ],
      ),
      const SizedBox(height: 12),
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
                    onTap: () => value(d, 'entry') == 'sale'
                        ? calculation(d)
                        : detail(d),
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
  final names = [
    'Overview',
    'Scan',
    'Invoices',
    'Ledger',
    'Stock',
    'New invoice',
  ];
  final icons = [
    Icons.space_dashboard_outlined,
    Icons.document_scanner_outlined,
    Icons.receipt_long_outlined,
    Icons.people_outline,
    Icons.inventory_2_outlined,
  ];
  String currency = 'INR',
      customer = '',
      product = '',
      qty = '1',
      price = '',
      taxPct = '0',
      discount = '0',
      paid = '';
  bool track = false;
  final cart = <Map<String, String>>[];
  int cents(dynamic v) => ((parseMoney('$v') ?? 0) * 100).round();
  String cash(int n) => (n / 100).toStringAsFixed(2);
  String moneyLabel(int n) =>
      '${currency == "INR" ? "₹" : currency + " "}${cash(n)}';
  List<Map<String, dynamic>>? indexed;
  String indexedCurrency = '';
  List<Map<String, dynamic>> localSales = [];
  Map<String, double> inventoryCache = {};
  Map<String, String> prices = {};
  final photos = <String, Uint8List?>{};
  String stockSearch = '';
  void indexBooks() {
    if (identical(indexed, records) && indexedCurrency == currency) return;
    indexed = records;
    indexedCurrency = currency;
    localSales = [];
    pendingSales = [];
    inventoryCache = {};
    prices = {};
    for (final d in records) {
      final same = value(d, 'currency') == currency;
      if (same && value(d, 'entry') == 'sale') {
        localSales.add(d);
        if (due(d) > 0) pendingSales.add(d);
      }
      final direction = value(d, 'stock_change');
      if (direction.isEmpty) continue;
      for (final i in parseItems(d['fields']['items'])) {
        final key = (i['description'] ?? '').trim().toLowerCase();
        if (key.isEmpty) continue;
        inventoryCache[key] =
            (inventoryCache[key] ?? 0) +
            (double.tryParse(i['quantity'] ?? '') ?? 0) *
                (direction == 'in' ? 1 : -1);
        if (same && value(d, 'selling_price').isNotEmpty)
          prices.putIfAbsent(key, () => value(d, 'selling_price'));
      }
    }
  }

  List<Map<String, dynamic>> get sales {
    indexBooks();
    return localSales;
  }

  int due(Map<String, dynamic> d) =>
      cents(value(d, 'total')) - cents(value(d, 'paid'));
  Map<String, double> get stock {
    indexBooks();
    return inventoryCache;
  }

  String photoKey(String k) => 'product_' + base64Url.encode(utf8.encode(k));
  Future<void> photo(String k) async {
    try {
      final picked = await platform.pick();
      if (picked.isEmpty) return;
      final bytes = base64Decode(
        jsonDecode(picked)['image'].toString().split(',').last,
      );
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 96,
        targetHeight: 96,
        allowUpscaling: false,
      );
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      final small = data!.buffer.asUint8List();
      if (!platform.save(photoKey(k), base64Encode(small)))
        return toast('No storage available for photo.');
      if (mounted) setState(() => photos[k] = small);
    } catch (_) {
      toast('Choose a smaller JPG or PNG.');
    }
  }

  Widget thumb(String name, {bool edit = false}) {
    final k = name.trim().toLowerCase();
    if (!photos.containsKey(k)) {
      final stored = platform.read(photoKey(k));
      photos[k] = stored.isEmpty ? null : base64Decode(stored);
    }
    final bytes = photos[k];
    final icon = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: bytes == null
          ? Container(
              width: 42,
              height: 42,
              color: pale,
              child: Icon(
                edit ? Icons.add_a_photo_outlined : Icons.inventory_2_outlined,
                color: teal,
                size: 21,
              ),
            )
          : Image.memory(bytes, width: 42, height: 42, fit: BoxFit.cover),
    );
    return edit
        ? Tooltip(
            message: 'Choose product photo',
            child: InkWell(
              onTap: () => photo(k),
              child: bytes == null ? icon : entrance(bytes, icon),
            ),
          )
        : icon;
  }

  Future<void> pickProduct() async {
    String filter = '';
    final key = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final keys = stock.keys.where((k) => k.contains(filter)).toList();
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: SizedBox(
              height: MediaQuery.sizeOf(ctx).height * .55,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: TextField(
                      decoration: const InputDecoration(
                        labelText: 'Find a product',
                      ),
                      onChanged: (v) => refresh(() => filter = v.toLowerCase()),
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: keys.length,
                      itemBuilder: (_, i) {
                        final k = keys[i];
                        return ListTile(
                          enabled: stock[k]! > 0,
                          leading: thumb(k),
                          title: Text(k),
                          subtitle: Text('${fmtQty(stock[k]!)} in stock'),
                          trailing: Text(
                            prices.containsKey(k)
                                ? moneyLabel(cents(prices[k]))
                                : 'Enter price',
                          ),
                          onTap: () => Navigator.pop(ctx, k),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (key != null && mounted)
      setState(() {
        product = key;
        price = prices[key] ?? '';
        qty = '1';
        track = true;
        editorVersion++;
      });
  }

  Widget today() {
    final day = DateTime.now().toIso8601String().split('T').first;
    final bills = sales
        .where((d) => d['saved'].toString().startsWith(day))
        .toList();
    final sum = bills.fold<int>(0, (a, d) => a + cents(value(d, 'total')));
    final left = bills.fold<int>(0, (a, d) => a + due(d));
    final low = stock.values.where((n) => n <= 5).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        titleLine('Today’s sales'),
        panel(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${bills.length} ${bills.length == 1 ? 'invoice' : 'invoices'}  ·  ${moneyLabel(sum)}',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                ),
              ),
              Text(
                'Received ${moneyLabel(sum - left)}   ·   Due ${moneyLabel(left)}',
              ),
              if (low > 0)
                TextButton(
                  onPressed: () => go(4),
                  child: Text('$low products at 5 units or less'),
                ),
            ],
          ),
        ),
      ],
    );
  }

  void go(int i) => setState(() => page = i);
  Widget titleLine(String label) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Text(
      label,
      style: const TextStyle(
        fontSize: 21,
        fontWeight: FontWeight.w700,
        letterSpacing: -.6,
        color: navy,
      ),
    ),
  );
  Widget entrance(Object id, Widget content, {double start = .95}) {
    if (MediaQuery.disableAnimationsOf(context)) return content;
    return TweenAnimationBuilder<double>(
      key: ValueKey(id),
      duration: const Duration(milliseconds: 190),
      tween: Tween(begin: start, end: 1),
      curve: Curves.easeOutCubic,
      child: RepaintBoundary(child: content),
      builder: (_, v, c) => Transform.translate(
        offset: Offset(0, (1 - v) * 90),
        child: Transform.scale(
          scale: v,
          alignment: Alignment.centerLeft,
          child: c,
        ),
      ),
    );
  }

  Widget animated(int n, {Color color = navy, double size = 30}) => entrance(
    'amount-$n',
    FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(
        moneyLabel(n),
        style: TextStyle(
          color: color,
          fontSize: size,
          fontWeight: FontWeight.w700,
          letterSpacing: -.7,
        ),
      ),
    ),
    start: .975,
  );
  Widget input(
    String name,
    String initial,
    ValueChanged<String> change, {
    bool numeric = false,
    bool phone = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      initialValue: initial,
      keyboardType: phone
          ? TextInputType.phone
          : numeric
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      decoration: InputDecoration(labelText: name),
      onChanged: (v) {
        if (!numeric || page == 4 || page == 3 || page == 0) {
          change(v);
        } else {
          setState(() => change(v));
        }
      },
    ),
  );
  Widget pair(Widget a, Widget b) => Row(
    children: [
      Expanded(child: a),
      const SizedBox(width: 12),
      Expanded(child: b),
    ],
  );
  Widget action(String text, IconData icon, VoidCallback fn) =>
      FilledButton.icon(
        onPressed: fn,
        icon: Icon(icon, size: 19),
        label: Text(text),
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 49),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      );
  bool persist(List<Map<String, dynamic>> next) {
    if (!platform.save('se_records_v1', jsonEncode(next))) {
      toast('Storage full. Changes were not saved.');
      return false;
    }
    setState(() => records = next);
    return true;
  }

  Map<String, dynamic> record(String name, Map<String, dynamic> f) => {
    'id': DateTime.now().microsecondsSinceEpoch.toString(),
    'saved': DateTime.now().toIso8601String(),
    'name': name,
    'fields': f,
    'raw': '',
    'learn': false,
  };
  Future<void> adjustment([Map<String, dynamic>? sale]) async {
    String item = '', units = '', rate = '', selling = '';
    bool incoming = true;
    final payment = sale != null;
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: Text(payment ? 'Receive payment' : 'Adjust stock'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!payment) ...[
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('Stock in')),
                      ButtonSegment(value: false, label: Text('Stock out')),
                    ],
                    selected: {incoming},
                    onSelectionChanged: (v) =>
                        refresh(() => incoming = v.first),
                  ),
                  const SizedBox(height: 16),
                  input('Product name', item, (v) => item = v.trim()),
                ] else
                  Text('Outstanding  ${moneyLabel(due(sale))}'),
                const SizedBox(height: 12),
                input(
                  payment ? 'Amount received' : 'Quantity',
                  units,
                  (v) => refresh(() => units = v),
                  numeric: true,
                ),
                if (!payment)
                  input(
                    'Unit cost ($currency)',
                    rate,
                    (v) => refresh(() => rate = v),
                    numeric: true,
                  ),
                if (!payment && incoming)
                  input(
                    'Selling price (optional)',
                    selling,
                    (v) => selling = v,
                    numeric: true,
                  ),
                if (!payment)
                  Text(
                    'Movement value  ${moneyLabel(((parseMoney(units) ?? 0) * cents(rate)).round())}',
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final n = double.tryParse(units);
                if (n == null || !n.isFinite || n <= 0 || n > 1e9)
                  return toast('Enter a positive amount.');
                if (payment) {
                  final x = cents(units);
                  if (x <= 0 || x > due(sale))
                    return toast('Check the outstanding amount.');
                  final f = {
                    ...sale['fields'] as Map,
                    'paid': cash(cents(value(sale, 'paid')) + x),
                    'payments': [
                      ...?sale['fields']['payments'] as List?,
                      {
                        'date': DateTime.now().toIso8601String(),
                        'amount': cash(x),
                      },
                    ],
                  };
                  if (!persist([
                    for (final d in records)
                      if (d == sale)
                        {...d, 'fields': Map<String, dynamic>.from(f)}
                      else
                        d,
                  ]))
                    return;
                } else {
                  if (incoming && selling.isNotEmpty && cents(selling) <= 0)
                    return toast('Check selling price.');
                  if (item.isEmpty ||
                      parseMoney(rate) == null ||
                      cents(rate) < 0)
                    return toast('Enter product and unit cost.');
                  if (!incoming && n > (stock[item.toLowerCase()] ?? 0))
                    return toast('Insufficient stock.');
                  if (!persist([
                    record(item, {
                      'document_type': 'stock',
                      if (incoming && selling.isNotEmpty)
                        'selling_price': cash(cents(selling)),
                      'currency': currency,
                      'stock_change': incoming ? 'in' : 'out',
                      'items': [
                        {
                          'description': item,
                          'quantity': units,
                          'unit_price': cash(cents(rate)),
                          'amount': cash((n * cents(rate)).round()),
                        },
                      ],
                    }),
                    ...records,
                  ]))
                    return;
                }
                Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  String customerPhone = '', ledgerQuery = '', ledgerFilter = 'All';
  String digits(String s) => s.replaceAll(RegExp(r'\D'), '');
  bool validPhone(String phone) =>
      phone.trim().isEmpty ||
      (RegExp(r'^\+?[\d ()-]+$').hasMatch(phone.trim()) &&
          digits(phone).length >= 7 &&
          digits(phone).length <= 15);
  String account(Map<String, dynamic> d) {
    final name = value(
      d,
      'customer_name',
    ).trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final phone = digits(value(d, 'customer_phone'));
    if ((name == 'walk-in' || name.isEmpty) && phone.isEmpty)
      return 'walk:${d["id"]}';
    return jsonEncode([name, phone]);
  }

  Future<void> editContact(List<Map<String, dynamic>> bills) async {
    var name = value(bills.first, 'customer_name'),
        phone = value(bills.first, 'customer_phone');
    String? error;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('Edit customer'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Updates ${bills.length} invoice(s) in $currency. Matching names and phone numbers share a ledger.',
                ),
                TextFormField(
                  initialValue: name,
                  decoration: const InputDecoration(labelText: 'Customer'),
                  onChanged: (v) => name = v,
                ),
                TextFormField(
                  initialValue: phone,
                  keyboardType: TextInputType.phone,
                  decoration: InputDecoration(
                    labelText: 'Phone (optional)',
                    errorText: error,
                  ),
                  onChanged: (v) => phone = v,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (name.trim().isEmpty || !validPhone(phone)) {
                  refresh(() => error = 'Check name and phone (7–15 digits)');
                  return;
                }
                final selected = bills.toSet();
                if (persist([
                  for (final d in records)
                    if (selected.contains(d))
                      {
                        ...d,
                        'fields': {
                          ...d['fields'],
                          'customer_name': name.trim(),
                          'customer_phone': phone.trim(),
                        },
                      }
                    else
                      d,
                ]))
                  Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  Widget customerList(Map<String, List<Map<String, dynamic>>> groups) {
    final query = ledgerQuery.trim().toLowerCase();
    final cards = <Widget>[];
    for (final entry in groups.entries) {
      final bills = entry.value, first = bills.first;
      final name = value(first, 'customer_name'),
          phone = value(first, 'customer_phone');
      if (!name.toLowerCase().contains(query) &&
          !(digits(query).isNotEmpty && digits(phone).contains(digits(query))))
        continue;
      final received = bills.fold<int>(
        0,
        (s, d) => s + cents(value(d, 'paid')),
      );
      final balance = bills.fold<int>(0, (s, d) => s + due(d));
      final status = balance == 0
          ? 'Paid'
          : received == 0
          ? 'Unpaid'
          : 'Part-paid';
      if (ledgerFilter != 'All' &&
          ledgerFilter != status &&
          !(ledgerFilter == 'Due' && balance > 0))
        continue;
      final color = balance == 0 ? const Color(0xff117747) : teal;
      cards.add(
        Card(
          color: Colors.white,
          elevation: 0,
          margin: const EdgeInsets.only(bottom: 12),
          child: ExpansionTile(
            key: PageStorageKey('$currency-${entry.key}'),
            title: Text(
              name.isEmpty ? 'Walk-in' : name,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (phone.isNotEmpty) Text(phone),
                Text(
                  '$status  ·  ${bills.length} ${bills.length == 1 ? "invoice" : "invoices"}',
                  style: TextStyle(color: color, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: balance + received == 0
                      ? 1
                      : received / (balance + received),
                  color: const Color(0xff117747),
                  backgroundColor: pale,
                ),
                const SizedBox(height: 8),
                Text('Billed  ${moneyLabel(received + balance)}'),
                Text('Received  ${moneyLabel(received)}'),
                Text(
                  'Due  ${moneyLabel(balance)}',
                  style: TextStyle(color: color, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            children: [
              Wrap(
                children: [
                  TextButton.icon(
                    onPressed: () => editContact(bills),
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('Edit contact'),
                  ),
                  if (phone.isNotEmpty)
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: phone));
                        toast('Number copied');
                      },
                      icon: const Icon(Icons.copy),
                      label: const Text('Copy number'),
                    ),
                  TextButton.icon(
                    onPressed: () {
                      if (cart.isNotEmpty ||
                          customer.isNotEmpty ||
                          customerPhone.isNotEmpty)
                        return toast('Finish the current invoice first.');
                      customer = name;
                      customerPhone = phone;
                      go(5);
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('New invoice'),
                  ),
                ],
              ),
              for (final d in bills) saleTile(d),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextFormField(
          initialValue: ledgerQuery,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: 'Search name or phone',
          ),
          onChanged: (v) => setState(() => ledgerQuery = v),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          children: [
            for (final label in ['All', 'Due', 'Unpaid', 'Part-paid', 'Paid'])
              ChoiceChip(
                label: Text(label),
                showCheckmark: false,
                selected: ledgerFilter == label,
                onSelected: (_) => setState(() => ledgerFilter = label),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (cards.isEmpty) const Text('No matching customers.'),
        ...cards,
      ],
    );
  }

  Widget book(bool home) {
    final total = sales.fold<int>(0, (s, d) => s + cents(value(d, 'total')));
    final outstanding = sales.fold<int>(0, (s, d) => s + due(d));
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final d in sales) {
      (groups[account(d)] ??= []).add(d);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: navy,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    home ? 'Total sales' : 'To collect',
                    style: const TextStyle(color: Colors.white70, fontSize: 16),
                  ),
                  const Spacer(),
                  const Icon(
                    Icons.trending_up_rounded,
                    color: Color(0xffffad70),
                    size: 32,
                  ),
                ],
              ),
              animated(
                home ? total : outstanding,
                color: Colors.white,
                size: 39,
              ),
              const SizedBox(height: 20),
              const Divider(color: Colors.white24),
              const SizedBox(height: 12),
              pair(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Received',
                      style: TextStyle(color: Colors.white70),
                    ),
                    animated(
                      total - outstanding,
                      color: const Color(0xff91e5bc),
                      size: 20,
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Outstanding',
                      style: TextStyle(color: Colors.white70),
                    ),
                    animated(
                      outstanding,
                      color: const Color(0xffffb985),
                      size: 20,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        pair(
          action('New invoice', Icons.add, () => go(5)),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 49),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            onPressed: () => go(1),
            icon: const Icon(Icons.document_scanner_outlined),
            label: const Text('Scan bill'),
          ),
        ),
        if (home) ...[
          for (final code in ['INR', 'USD', 'EUR', 'GBP'])
            if (code != currency &&
                records.any(
                  (d) =>
                      value(d, 'entry') == 'sale' &&
                      value(d, 'currency') == code,
                ))
              TextButton(
                onPressed: () => setState(() => selectMoney(code)),
                child: Text('View $code sales'),
              ),
          if (records.any(
            (d) => invoiceCandidate(d['fields']) && value(d, 'entry') != 'sale',
          ))
            TextButton(
              onPressed: () => go(2),
              child: const Text('Review saved invoices outside sales'),
            ),
          today(),
          titleLine('Quick access'),
          pair(
            panel(
              ListTile(
                contentPadding: EdgeInsets.zero,
                onTap: () => go(3),
                leading: const Icon(Icons.people_outline, color: teal),
                title: Text('${groups.length}'),
                subtitle: const Text('Customers'),
              ),
              padding: const EdgeInsets.all(10),
            ),
            panel(
              ListTile(
                contentPadding: EdgeInsets.zero,
                onTap: () => go(4),
                leading: const Icon(Icons.inventory_2_outlined, color: teal),
                title: Text('${stock.length}'),
                subtitle: const Text('Products'),
              ),
              padding: const EdgeInsets.all(10),
            ),
          ),
        ],
        titleLine(home ? 'Recent sales' : 'Customer balances'),
        if (sales.isEmpty)
          panel(
            const Column(
              children: [
                Icon(Icons.receipt_long_outlined, size: 38, color: muted),
                SizedBox(height: 10),
                Text('Your first sale will appear here.'),
              ],
            ),
          ),
        if (!home && sales.isNotEmpty) customerList(groups),
        if (home)
          for (final d in sales.take(6)) saleTile(d),
      ],
    );
  }

  List<Map<String, dynamic>> pendingSales = [];
  List<Map<String, dynamic>> get unpaid {
    indexBooks();
    return pendingSales;
  }

  void alerts() => showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(20),
        children: [
          titleLine('Payment reminders · $currency'),
          if (unpaid.isEmpty) const Text('No payments outstanding.'),
          for (final d in unpaid)
            ListTile(
              title: Text(value(d, 'customer_name')),
              subtitle: Text(
                [
                  value(d, 'invoice_number'),
                  value(d, 'customer_phone'),
                ].where((v) => v.isNotEmpty).join(' · '),
              ),
              trailing: Text(moneyLabel(due(d))),
              onTap: () {
                Navigator.pop(ctx);
                adjustment(d);
              },
            ),
        ],
      ),
    ),
  );
  Future<void> calculation(Map<String, dynamic> d) async {
    final f = Map<String, dynamic>.from(d['fields']);
    final rows = parseItems(f['items']);
    final code = value(d, 'currency');
    String display(int n) => '$code ${cash(n)}';
    final paid = cents(f['paid']);
    final original = cents(f['total']);
    final tax = parseMoney(value(d, 'tax')) != null
        ? cents(f['tax'])
        : ['cgst', 'sgst', 'igst'].fold<int>(0, (a, k) => a + cents(f[k]));
    final discount = cents(f['discount']);
    final editable = TextEditingController(text: cash(original));
    String mode = 'printed';
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, refresh) {
            final complete =
                rows.isNotEmpty &&
                rows.every(
                  (r) =>
                      parseMoney(r['unit_price'] ?? '') != null &&
                      parseMoney(r['quantity'] ?? '') != null,
                );
            final sub = complete
                ? rows.fold<int>(
                    0,
                    (a, r) =>
                        a +
                        (parseMoney(r['quantity']!)! * cents(r['unit_price']))
                            .round(),
                  )
                : cents(f['subtotal']);
            final base = sub - discount;
            final amount = mode == 'printed'
                ? cents(editable.text)
                : base + (mode == 'add' ? tax : 0);
            final valid =
                amount >= paid &&
                amount >= 0 &&
                (mode != 'printed' || parseMoney(editable.text) != null);
            Widget line(String label, int n, {bool strong = false}) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                children: [
                  Expanded(child: Text(label)),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        display(n),
                        style: TextStyle(
                          fontSize: strong ? 18 : 15,
                          fontWeight: strong
                              ? FontWeight.w800
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
            return Scaffold(
              backgroundColor: bg,
              appBar: AppBar(
                title: const Text('Invoice calculation'),
                actions: [
                  IconButton(
                    tooltip: 'Export saved PDF',
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    onPressed: () => export(d, 'PDF'),
                  ),
                ],
              ),
              body: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 660),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            value(d, 'customer_name'),
                            style: const TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            [
                              value(d, 'invoice_number'),
                              value(d, 'invoice_date'),
                            ].where((x) => x.isNotEmpty).join('  ·  '),
                            style: const TextStyle(color: muted),
                          ),
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: navy,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Balance due',
                                  style: TextStyle(color: Colors.white70),
                                ),
                                FittedBox(
                                  child: Text(
                                    valid
                                        ? display(amount - paid)
                                        : 'Check total',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 32,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(5),
                                  child: LinearProgressIndicator(
                                    value: amount > 0
                                        ? (paid / amount).clamp(0.0, 1.0)
                                        : 0,
                                    minHeight: 7,
                                    color: const Color(0xff92e0af),
                                    backgroundColor: Colors.white24,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Received ${display(paid)}  of  ${display(amount)}',
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ],
                            ),
                          ),
                          titleLine('Items'),
                          panel(
                            Column(
                              children: [
                                for (final r in rows) ...[
                                  Row(
                                    children: [
                                      thumb(r['description'] ?? ''),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              r['description'] ?? '',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            Text(
                                              '${r["quantity"]} × ${r["unit_price"]}',
                                              style: const TextStyle(
                                                color: muted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Text(
                                        complete
                                            ? cash(
                                                (parseMoney(r['quantity']!)! *
                                                        cents(r['unit_price']))
                                                    .round(),
                                              )
                                            : 'Check',
                                      ),
                                    ],
                                  ),
                                  const Divider(height: 24),
                                ],
                                if (!complete && rows.isNotEmpty)
                                  const Text('Some item amounts need review.'),
                                line('Subtotal', sub),
                                if (discount != 0) line('Discount', -discount),
                                line('Tax shown', tax),
                                line('Saved total', original, strong: true),
                                if ((complete || sub > 0) &&
                                    base + tax != original)
                                  Text(
                                    'Adding tax gives ${display(base + tax)}. Check whether the prices include tax.',
                                    style: const TextStyle(color: teal),
                                  ),
                              ],
                            ),
                          ),
                          titleLine('Confirm the amount'),
                          panel(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                DropdownButtonFormField<String>(
                                  initialValue: mode,
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                    labelText: 'Use for this sale',
                                  ),
                                  items: [
                                    const DropdownMenuItem(
                                      value: 'printed',
                                      child: Text('Invoice total'),
                                    ),
                                    if (complete || sub > 0) ...[
                                      const DropdownMenuItem(
                                        value: 'included',
                                        child: Text('Items • tax included'),
                                      ),
                                      const DropdownMenuItem(
                                        value: 'add',
                                        child: Text('Items + tax'),
                                      ),
                                    ],
                                  ],
                                  onChanged: (v) => refresh(() => mode = v!),
                                ),
                                if (mode == 'printed') ...[
                                  const SizedBox(height: 14),
                                  TextField(
                                    controller: editable,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                          decimal: true,
                                        ),
                                    decoration: InputDecoration(
                                      labelText: 'Invoice total ($code)',
                                    ),
                                    onChanged: (_) => refresh(() {}),
                                  ),
                                ],
                                line('Invoice total', amount),
                                line('Received', -paid),
                                const Divider(),
                                line(
                                  'Balance due',
                                  amount - paid,
                                  strong: true,
                                ),
                                if (!valid)
                                  const Text(
                                    'Enter a total at least equal to the amount received.',
                                  ),
                                FilledButton(
                                  onPressed: !valid || amount == original
                                      ? null
                                      : () {
                                          final next = {
                                            ...f,
                                            'total': cash(amount),
                                            'previous_total': cash(original),
                                            'total_basis': mode,
                                          };
                                          final updated = {
                                            ...d,
                                            'fields': structuredFields(
                                              next,
                                              acknowledged: true,
                                            ),
                                          };
                                          if (persist([
                                            for (final x in records)
                                              if (x['id'] == d['id'])
                                                updated
                                              else
                                                x,
                                          ])) {
                                            Navigator.pop(ctx);
                                            toast(
                                              'Invoice and balance updated.',
                                            );
                                          }
                                        },
                                  child: const Text('Save corrected total'),
                                ),
                                TextButton(
                                  onPressed: () => detail(d),
                                  child: const Text(
                                    'View saved details & exports',
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget saleTile(Map<String, dynamic> d) {
    final left = due(d), paid = cents(value(d, 'paid'));
    final state = left == 0
        ? 'Paid'
        : paid == 0
        ? 'Unpaid'
        : 'Part-paid';
    return Card(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => calculation(d),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      value(d, 'customer_name'),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                      ),
                    ),
                  ),
                  Text(
                    state,
                    style: TextStyle(
                      color: left == 0 ? const Color(0xff117747) : teal,
                    ),
                  ),
                ],
              ),
              Text(
                value(d, 'invoice_number'),
                style: const TextStyle(color: muted),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  for (final e in {
                    'Total': paid + left,
                    'Received': paid,
                    'Due': left,
                  }.entries)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              e.key,
                              style: const TextStyle(
                                color: muted,
                                fontSize: 12,
                              ),
                            ),
                            FittedBox(
                              child: Text(
                                moneyLabel(e.value),
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const Divider(height: 24),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => calculation(d),
                    child: const Text('Calculation'),
                  ),
                  if (left > 0)
                    TextButton(
                      onPressed: () => adjustment(d),
                      child: const Text('Record payment'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget bill() {
    final sub = cart.fold<int>(0, (s, r) => s + cents(r['amount']));
    final base = sub - cents(discount);
    final tax = (base * (parseMoney(taxPct) ?? 0) / 100).round();
    final total = base + tax;
    final q = double.tryParse(qty) ?? 0;
    final line = q.isFinite && q.abs() < 1e9 ? (q * cents(price)).round() : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        panel(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              input('Customer', customer, (v) => customer = v),
              input(
                'Phone (optional)',
                customerPhone,
                (v) => customerPhone = v,
                phone: true,
              ),
              if (stock.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: pickProduct,
                  icon: const Icon(Icons.inventory_2_outlined),
                  label: const Text('Choose from stock'),
                ),
              if (prices.containsKey(product))
                entrance(
                  'selected-$product',
                  ListTile(
                    leading: thumb(product),
                    title: Text(product),
                    subtitle: Text('${fmtQty(stock[product] ?? 0)} available'),
                  ),
                ),
              input('Product', product, (v) => product = v),
              pair(
                input('Quantity', qty, (v) => qty = v, numeric: true),
                input('Unit price', price, (v) => price = v, numeric: true),
              ),
              pair(
                animated(line, size: 21),
                action('Add item', Icons.add, () {
                  if (product.trim().isEmpty || q <= 0 || line <= 0)
                    return toast('Check product, quantity and price.');
                  setState(() {
                    cart.add({
                      'description': product.trim(),
                      'quantity': qty,
                      'unit_price': cash(cents(price)),
                      'amount': cash(line),
                    });
                    product = '';
                    qty = '1';
                    price = '';
                    editorVersion++;
                  });
                }),
              ),
              for (final r in cart)
                entrance(
                  r,
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: thumb(r['description']!),
                    title: Text(r['description']!),
                    subtitle: Text(
                      '${r["quantity"]} × ${r["unit_price"]} = ${r["amount"]}',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() => cart.remove(r)),
                    ),
                  ),
                ),
              const Divider(height: 32),
              pair(
                input('Discount', discount, (v) => discount = v, numeric: true),
                input('Tax %', taxPct, (v) => taxPct = v, numeric: true),
              ),
              input('Received', paid, (v) => paid = v, numeric: true),
              TextButton(
                onPressed: total > 0
                    ? () => setState(() {
                        paid = cash(total);
                        editorVersion++;
                      })
                    : null,
                child: const Text('Paid in full'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Deduct from stock'),
                value: track,
                onChanged: (v) => setState(() => track = v),
              ),
              Text('Subtotal  ${moneyLabel(sub)}     Tax  ${moneyLabel(tax)}'),
              const SizedBox(height: 10),
              const Text('Invoice total'),
              animated(total),
              Text('Balance  ${moneyLabel(total - cents(paid))}'),
              const SizedBox(height: 16),
              action('Approve sale', Icons.check, () {
                if (!validPhone(customerPhone))
                  return toast('Enter a phone number with 7–15 digits.');
                if ((customer.trim().isEmpty && cents(paid) != total) ||
                    cart.isEmpty ||
                    product.isNotEmpty ||
                    price.isNotEmpty)
                  return toast('Enter customer and add all items first.');
                if ([discount, taxPct, paid].any(
                      (v) =>
                          v.isNotEmpty &&
                          (parseMoney(v) == null || parseMoney(v)! < 0),
                    ) ||
                    base < 0 ||
                    cents(paid) > total)
                  return toast('Check discount, tax and payment.');
                if (track) {
                  final available = Map<String, double>.from(stock);
                  for (final r in cart) {
                    final k = r['description']!.toLowerCase();
                    available[k] =
                        (available[k] ?? 0) - double.parse(r['quantity']!);
                    if (available[k]! < -0.000001)
                      return toast('Insufficient stock for $k');
                  }
                }
                final id = 'INV-${DateTime.now().millisecondsSinceEpoch}';
                final f = structuredFields({
                  'entry': 'sale',
                  'document_type': 'invoice',
                  'customer_name': customer.trim().isEmpty
                      ? 'Walk-in'
                      : customer.trim(),
                  'customer_phone': customerPhone.trim(),
                  'invoice_number': id,
                  'invoice_date': DateTime.now()
                      .toIso8601String()
                      .split('T')
                      .first,
                  'currency': currency,
                  'items': cart,
                  'subtotal': cash(sub),
                  'discount': cash(cents(discount)),
                  'tax': cash(tax),
                  'total': cash(total),
                  'paid': cash(cents(paid)),
                  if (track) 'stock_change': 'out',
                });
                f['tax_rate'] = taxPct.isEmpty ? '0' : taxPct;
                if (persist([record(id, f), ...records])) {
                  cart.clear();
                  customer = customerPhone = paid = '';
                  discount = taxPct = '0';
                  track = false;
                  editorVersion++;
                  go(0);
                }
              }),
            ],
          ),
        ),
      ],
    );
  }

  Widget inventory() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      action('Adjust stock', Icons.add, () => adjustment()),
      titleLine('On hand'),
      const Text('Tap the camera or photo to choose a product image.'),
      const SizedBox(height: 12),
      TextField(
        decoration: const InputDecoration(labelText: 'Search stock'),
        onChanged: (v) => setState(() => stockSearch = v.toLowerCase()),
      ),
      if (stock.isEmpty)
        panel(const Text('Add opening stock to start tracking products.')),
      for (final e
          in stock.entries.where((e) => e.key.contains(stockSearch)).take(60))
        ListTile(
          leading: thumb(e.key, edit: true),
          title: Text(e.key),
          subtitle: Text(
            [
              if (prices.containsKey(e.key)) moneyLabel(cents(prices[e.key])),
              if (e.value <= 5) e.value <= 0 ? 'Out of stock' : 'Low stock',
            ].join(' · '),
          ),
          trailing: Text(fmtQty(double.parse(e.value.toStringAsFixed(6)))),
        ),
      titleLine('Recent stock movements'),
      for (final d
          in records.where((d) => value(d, 'stock_change').isNotEmpty).take(20))
        if (value(d, 'stock_change').isNotEmpty)
          ListTile(
            onTap: () =>
                value(d, 'entry') == 'sale' ? calculation(d) : detail(d),
            title: Text(d['name']),
            subtitle: Text(d['saved'].toString().split('T').first),
            trailing: Text(
              value(d, 'stock_change') == 'in' ? 'Stock in' : 'Stock out',
            ),
          ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    if (!kIsWeb && !lockReady) {
      return const Scaffold(
        backgroundColor: bg,
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (!kIsWeb && nativeSignedIn && appLocked) return mobileAppLock();
    if (!kIsWeb && !nativeSignedIn) return mobileSignIn();
    final wide = MediaQuery.sizeOf(context).width > 800;
    final idx = page == 5 ? 2 : page;
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.layers_rounded, color: teal),
              SizedBox(width: 8),
              Text(
                'SmartExtract',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.6,
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (!kIsWeb)
            IconButton(
              tooltip: 'App lock settings',
              onPressed: _configureAppLock,
              icon: const Icon(Icons.lock_outline_rounded),
            ),
          if (!kIsWeb)
            IconButton(
              tooltip: 'Sign out',
              onPressed: signOutMobileGoogle,
              icon: const Icon(Icons.logout_rounded),
            ),
          if (kIsWeb)
            IconButton(
              tooltip: 'App lock',
              onPressed: () => platform.lockSettings(),
              icon: const Icon(Icons.lock_outline),
            ),
          IconButton(
            tooltip: 'Payment reminders',
            onPressed: alerts,
            icon: Badge(
              isLabelVisible: unpaid.isNotEmpty,
              label: Text('${unpaid.length}'),
              child: const Icon(Icons.notifications_none_rounded),
            ),
          ),
          DropdownButton<String>(
            value: currency,
            underline: const SizedBox(),
            items: [
              for (final c in ['INR', 'USD', 'EUR', 'GBP'])
                DropdownMenuItem(value: c, child: Text(c)),
            ],
            onChanged: (v) {
              if (cart.isNotEmpty || price.isNotEmpty)
                return toast('Finish the current sale first.');
              setState(() => selectMoney(v!));
            },
          ),
          const SizedBox(width: 16),
        ],
      ),
      bottomSheet: page == 1 && step == 2 && fields.containsKey('items')
          ? Material(
              color: navy,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          fields['calculated_subtotal'] != null
                              ? 'Item subtotal'
                              : 'Check item prices',
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                      Text(
                        fields['calculated_subtotal'] == null
                            ? '—'
                            : "${fields['currency'] ?? ''} ${fields['calculated_subtotal']}",
                        style: const TextStyle(
                          fontSize: 18,
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              height: 68,
              backgroundColor: Colors.white,
              indicatorColor: pale,
              selectedIndex: idx,
              onDestinationSelected: go,
              destinations: [
                for (int i = 0; i < 5; i++)
                  NavigationDestination(
                    icon: Icon(icons[i]),
                    label: i == 0 ? 'Home' : names[i],
                  ),
              ],
            ),
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              extended: true,
              selectedIndex: idx,
              onDestinationSelected: go,
              indicatorColor: pale,
              destinations: [
                for (int i = 0; i < 5; i++)
                  NavigationRailDestination(
                    icon: Icon(icons[i]),
                    label: Text(names[i]),
                  ),
              ],
            ),
          Expanded(
            child: RepaintBoundary(
              child: SingleChildScrollView(
                key: ValueKey(page),
                padding: EdgeInsets.all(wide ? 32 : 16),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: page == 1 ? 1150 : 790,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (page != 2)
                          Row(
                            children: [
                              if (page == 5)
                                IconButton(
                                  onPressed: () => go(0),
                                  icon: const Icon(Icons.arrow_back),
                                ),
                              Flexible(
                                child: entrance(
                                  'heading-$page',
                                  titleLine(names[page]),
                                ),
                              ),
                            ],
                          ),
                        switch (page) {
                          0 => book(true),
                          1 => scan(),
                          2 => library(),
                          3 => book(false),
                          4 => inventory(),
                          _ => KeyedSubtree(
                            key: ValueKey(editorVersion),
                            child: bill(),
                          ),
                        },
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
).hasMatch(pin.text)) {
                toast('Enter a six-digit passcode.');
                return;
              }
              Navigator.pop(ctx, true);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (!mounted) {
      pin.dispose();
      return;
    }
    if (save == true) {
      await _lockStorage.write(key: _lockPinKey, value: pin.text);
      setState(() {
        appLockEnabled = true;
        appLocked = false;
      });
      toast('App lock enabled.');
    } else if (save == false && enabled) {
      await _lockStorage.delete(key: _lockPinKey);
      setState(() {
        appLockEnabled = false;
        appLocked = false;
      });
      toast('App lock removed.');
    }
    pin.dispose();
  }

  Future<void> _unlockWithPin() async {
    final expected = await _lockStorage.read(key: _lockPinKey);
    if (expected != null && lockPinController.text == expected) {
      lockPinController.clear();
      setState(() => appLocked = false);
    } else {
      lockPinController.clear();
      toast('Incorrect passcode.');
    }
  }

  Future<void> _unlockWithBiometrics() async {
    try {
      final auth = LocalAuthentication();
      if (!await auth.isDeviceSupported() || !await auth.canCheckBiometrics) {
        toast('Set up fingerprint or face unlock in Android settings first.');
        return;
      }
      final ok = await auth.authenticate(
        localizedReason: 'Unlock SmartExtract',
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );
      if (ok && mounted) setState(() => appLocked = false);
    } catch (_) {
      toast('Biometric unlock failed. Enter your passcode instead.');
    }
  }

  Widget mobileAppLock() => Scaffold(
    backgroundColor: bg,
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Card(
              color: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.lock_rounded, size: 46, color: teal),
                    const SizedBox(height: 16),
                    const Text('SmartExtract is locked',
                      style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: navy)),
                    const SizedBox(height: 8),
                    const Text('Unlock with your passcode or device biometrics.',
                      textAlign: TextAlign.center, style: TextStyle(color: muted)),
                    const SizedBox(height: 20),
                    TextField(
                      controller: lockPinController,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(labelText: 'Six-digit passcode'),
                      onSubmitted: (_) => _unlockWithPin(),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _unlockWithPin,
                      child: const Text('Unlock with passcode'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _unlockWithBiometrics,
                      icon: const Icon(Icons.fingerprint),
                      label: const Text('Use fingerprint or face unlock'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    lockPinController.dispose();
    nativeName.dispose();
    nativeShop.dispose();
    nativePhone.dispose();
    draftTimer?.cancel();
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

  Future<void> signInMobileWithGoogle() async {
    if (nativeBusy) return;
    setState(() { nativeBusy = true; nativeError = ''; });
    try {
      final account = await nativeAuth.signInWithGoogle();
      final rawProfile = platform.read('se_native_profile_v1');
      Map<String, dynamic> saved = {};
      if (rawProfile.isNotEmpty) {
        final value = jsonDecode(rawProfile);
        if (value is Map) saved = Map<String, dynamic>.from(value);
      }
      if ((saved['google_id'] ?? '').toString().isNotEmpty &&
          saved['google_id'] != account['id']) {
        throw StateError('Sign in with the Google account previously used on this device.');
      }
      nativeUserId = account['id']!;
      nativeEmail = account['email']!;
      nativeGoogleName = account['name']!;
      token = account['id_token']!;
      nativeName.text = (saved['name'] ?? nativeGoogleName).toString();
      nativeShop.text = (saved['shop'] ?? '').toString();
      nativePhone.text = (saved['phone'] ?? '').toString();
      setState(() {
        nativeNeedsProfile = saved['google_id'] != account['id'];
        nativeSignedIn = !nativeNeedsProfile;
      });
    } catch (e) {
      setState(() => nativeError = e.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (mounted) setState(() => nativeBusy = false);
    }
  }

  void saveMobileProfile() {
    final phone = nativePhone.text.replaceAll(RegExp(r'[^0-9]'), '');
    final number = phone.startsWith('91') && phone.length == 12
        ? phone.substring(2) : phone;
    if (nativeName.text.trim().isEmpty || nativeShop.text.trim().isEmpty) {
      setState(() => nativeError = 'Enter your full name and shop or business name.');
      return;
    }
    if (!RegExp(r'^[6-9]\d{9}$').hasMatch(number)) {
      setState(() => nativeError = 'Enter a valid 10-digit Indian mobile number.');
      return;
    }
    final profile = <String, String>{
      'google_id': nativeUserId,
      'email': nativeEmail,
      'name': nativeName.text.trim(),
      'shop': nativeShop.text.trim(),
      'phone': '+91$number',
    };
    if (!platform.save('se_native_profile_v1', jsonEncode(profile))) {
      setState(() => nativeError = 'Could not save the profile on this device.');
      return;
    }
    setState(() { nativeNeedsProfile = false; nativeSignedIn = true; nativeError = ''; });
  }

  Future<void> signOutMobileGoogle() async {
    try { await nativeAuth.signOutGoogle(); } catch (_) {}
    if (mounted) setState(() { nativeSignedIn = false; nativeNeedsProfile = false; nativeUserId = ''; token = ''; });
  }

  Widget mobileSignIn() => Scaffold(
    backgroundColor: bg,
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Card(
              color: Colors.white,
              elevation: 1,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.layers_rounded, size: 42, color: teal),
                    const SizedBox(height: 14),
                    Text(nativeNeedsProfile ? 'Set up your business profile' : 'Sign in to SmartExtract',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 25, fontWeight: FontWeight.bold, color: navy)),
                    const SizedBox(height: 8),
                    Text(nativeNeedsProfile ? 'Verified Google account · $nativeEmail' : 'Continue with your Google account to manage invoices.',
                      textAlign: TextAlign.center, style: const TextStyle(color: muted)),
                    const SizedBox(height: 24),
                    if (!nativeNeedsProfile) FilledButton.icon(
                      onPressed: nativeBusy ? null : signInMobileWithGoogle,
                      icon: nativeBusy ? const SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.account_circle_outlined),
                      label: Text(nativeBusy ? 'Connecting to Google…' : 'Continue with Google'),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    ),
                    if (nativeNeedsProfile) ...[
                      TextField(controller: nativeName, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Full name')),
                      const SizedBox(height: 12),
                      TextField(controller: nativeShop, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Shop or business name')),
                      const SizedBox(height: 12),
                      TextField(controller: nativePhone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Mobile number', prefixText: '+91 ')),
                      const SizedBox(height: 8),
                      const Text('Phone number is for customer contact. No SMS verification is sent.', style: TextStyle(color: muted, fontSize: 13)),
                      const SizedBox(height: 16),
                      FilledButton(onPressed: saveMobileProfile, child: const Text('Save profile and continue')),
                    ],
                    if (nativeError.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(nativeError, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xffaf3020))),
                    ],
                    const SizedBox(height: 12),
                    const Text('Your billing documents stay on this device.', textAlign: TextAlign.center, style: TextStyle(color: muted, fontSize: 12)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Timer? draftTimer;
  String previewSource = '';
  Uint8List? previewData;
  Uint8List preview() {
    if (previewSource != image || previewData == null) {
      previewData = base64Decode(image.split(',').last);
      previewSource = image;
    }
    return previewData!;
  }

  void checkpoint() {
    draftTimer?.cancel();
    if (step == 2) {
      draftTimer = Timer(const Duration(milliseconds: 350), saveDraft);
      return;
    }
    saveDraft();
  }

  void saveDraft() {
    if (step == 3) return;
    final payload = jsonEncode({
      'name': fileName,
      'editingScan': editingScan,
      'scannedSale': scannedSale,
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
    editingScan = null;
    scannedSale = true;
    draftTimer?.cancel();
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
      setState(() {
        busy = true;
        status = 'Opening document…';
      });
      final s = await platform.document(language);
      if (s.isEmpty) return;
      final data = jsonDecode(s);
      if (data['error'] != null) {
        toast(data['error']);
        return;
      }
      if (data['text'] != null) {
        reset();
        fileName = data['name'];
        rawCtrl.text = data['text'];
        await extractText();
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
      toast('Could not read this document.');
    } finally {
      if (mounted)
        setState(() {
          busy = false;
          if (status == 'Opening document…') status = '';
        });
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
    if (response.statusCode >= 400) {
      String detail = '';
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) detail = (decoded['detail'] ?? '').toString();
      } catch (_) {}
      throw ApiRequestFailure(response.statusCode, detail);
    }
    return Map<String, dynamic>.from(jsonDecode(response.body));
  }

  int scanId = 0;
  bool recognizing = false;
  void stopScan() {
    scanId++;
    platform.cancelScan();
    setState(() {
      recognizing = false;
      busy = false;
      status = 'Scan stopped. Retry or enter an invoice manually.';
    });
  }

  Future<void> process() async {
    if (busy || image.isEmpty) return;
    setState(() {
      busy = true;
      recognizing = true;
      status = 'Loading scanner…';
      step = 1;
      confirm = false;
    });
    final id = ++scanId;
    final timer = Timer.periodic(const Duration(milliseconds: 500), (t) {
      if (!mounted || id != scanId || !recognizing) {
        t.cancel();
        return;
      }
      final next = platform.scanProgress();
      if (next.isNotEmpty && status != next) setState(() => status = next);
    });
    try {
      Map<String, dynamic> recognized;
      try {
        recognized = Map<String, dynamic>.from(
          jsonDecode(
            await platform
                .ocr(image, language, model.preference())
                .timeout(
                  const Duration(seconds: 40),
                  onTimeout: () {
                    platform.cancelScan();
                    throw TimeoutException('Scan timed out');
                  },
                ),
          ),
        );
      } catch (e) {
        if (id != scanId) return;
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
      if (!mounted || id != scanId) return;
      recognizing = false;
      raw = recognized['text'] ?? '';
      if (raw.trim().isEmpty) throw StateError('Empty scan');
      rawCtrl.text = raw;
      quality = recognized['quality'] ?? recognized['quality_bucket'] ?? '';
      variant = recognized['variant'] ?? recognized['ocr_variant'] ?? '';
      setState(() => status = 'Preparing your invoice…');
      await extractText();
    } catch (e) {
      if (mounted && id == scanId)
        setState(() {
          status =
              'Scan incomplete. Retry, paste text below or use New invoice.';
        });
    } finally {
      timer.cancel();
      if (mounted && id == scanId)
        setState(() {
          busy = false;
          recognizing = false;
        });
    }
  }

  Future<void> extractText() async {
    raw = rawCtrl.text;
    final result = rules(raw, language);
    final patterns = model;
    learned = patterns.apply(raw, result);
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
      } catch (e) {
        status = cloudFailureMessage(e);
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
    if (invoiceMode && result['document_type'] == 'general_document')
      result['document_type'] = 'invoice';
    ensureInvoice(result);
    if (invoiceCandidate(result)) {
      result.putIfAbsent('paid', () => '');
      if ((result['currency'] ?? '').isEmpty) result['currency'] = currency;
    }
    if (invoiceCandidate(result)) result.putIfAbsent('discount', () => '');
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
          : status.startsWith('Cloud ')
          ? '$status Local extraction is ready; review it before saving.'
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
      } catch (e) {
        toast('Saved locally. Cloud draft failed: ${cloudFailureMessage(e)}');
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

  bool scannedSale = true;
  String? editingScan;
  void selectMoney(String code) {
    if (['INR', 'USD', 'EUR', 'GBP'].contains(code) &&
        cart.isEmpty &&
        price.isEmpty) {
      currency = code;
      platform.save('se_currency', code);
    }
  }

  Future<void> approve() async {
    if (!confirm || busy) return;
    recalculate(fields);
    final errors = validate(fields, acknowledge: confirm);
    if (errors.isNotEmpty) {
      toast(errors.first);
      return;
    }
    final output = structuredFields(fields, acknowledged: confirm);
    final sale = invoiceCandidate(fields) && scannedSale;
    if (sale) {
      if (!validPhone(fields['customer_phone'] ?? ''))
        return toast('Check the customer phone number.');
      final code = (fields['currency'] ?? '').trim().toUpperCase();
      if (!['INR', 'USD', 'GBP', 'EUR'].contains(code))
        return toast('Choose INR, USD, EUR or GBP in the currency field.');
      final total =
          parseMoney(fields['total'] ?? '') ??
          parseMoney(fields['calculated_grand_total'] ?? '');
      final paidText = (fields['paid'] ?? '').trim();
      final received = paidText.isEmpty ? 0.0 : parseMoney(paidText);
      if (total == null ||
          total < 0 ||
          received == null ||
          received < 0 ||
          received > total)
        return toast('Check the invoice total and amount received.');
      final id = (fields['invoice_number'] ?? '').trim();
      if (id.isNotEmpty &&
          records.any(
            (d) =>
                value(d, 'entry') == 'sale' &&
                value(d, 'invoice_number').toLowerCase() == id.toLowerCase() &&
                value(d, 'currency') == code &&
                value(d, 'vendor_name').trim().toLowerCase() ==
                    (fields['vendor_name'] ?? '').trim().toLowerCase() &&
                d['id'] != editingScan,
          ))
        return toast('This invoice is already in sales. Check its number.');
      output.addAll({
        'entry': 'sale',
        'currency': code,
        'total': formatMoney(total),
        'paid': formatMoney(received),
        'customer_name': (fields['customer_name'] ?? '').trim().isEmpty
            ? 'Walk-in'
            : fields['customer_name'],
      });
    } else {
      output.remove('entry');
    }
    final doc = <String, dynamic>{
      'id': editingScan ?? DateTime.now().microsecondsSinceEpoch.toString(),
      'name': fileName.isEmpty ? 'Manual document' : fileName,
      'saved': DateTime.now().toIso8601String(),
      'fields': output,
      'raw': raw,
      'learn': learn,
      'quality': quality,
      'variant': variant,
      'provider': provider,
    };
    final updated = [doc, ...records.where((d) => d["id"] != editingScan)];
    if (!platform.save('se_records_v1', jsonEncode(updated))) {
      toast('Local storage is full. Export your data first.');
      return;
    }
    setState(() {
      records = updated;
      step = 3;
      confirm = false;
      editingScan = null;
      if (sale) selectMoney(output['currency']);
      status = sale
          ? 'Added to sales · ${output["currency"]} ${output["total"]}'
          : 'Saved as a document only.';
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
    if (value(d, 'entry') == 'sale') f['tax_rate'] = value(d, 'tax_rate');
    if (type == 'PDF' && missingCalculation(f) != null) {
      repair(d);
      return;
    }
    if (type == 'PDF') {
      platform.pdf(jsonEncode(f), '$name.pdf');
    } else {
      platform.download(
        const JsonEncoder.withIndent('  ').convert(f),
        '$name.json',
        'application/json',
      );
    }
    toast('$type export prepared.');
  }

  void repair(Map<String, dynamic> d) {
    if (busy || step == 2 || image.isNotEmpty && step != 3) {
      toast('Finish the current scan first.');
      return;
    }
    reset();
    setState(() {
      editingScan = d['id'];
      raw = d['raw']?.toString() ?? '';
      rawCtrl.text = raw;
      fields.addAll(rules(raw, 'eng'));
      for (final e in (d['fields'] as Map).entries) {
        if (e.value != null &&
            e.value.toString().isNotEmpty &&
            e.key != 'items')
          fields[e.key] = e.value.toString();
      }
      final oldRows = parseItems(d['fields']['items']);
      if (oldRows.isNotEmpty) {
        for (final row in oldRows) {
          final p = parseMoney(row['unit_price'] ?? '') ?? 0;
          final q = parseMoney(row['quantity'] ?? '') ?? 0;
          final printed = parseMoney(row['amount'] ?? '');
          if (p >= 1000 &&
              p == p.roundToDouble() &&
              (printed == null || (p * q - printed).abs() > 0.01)) {
            row['ocr_unit_price'] = row['unit_price']!;
            row['unit_price'] = '';
            fields['ocr_review_note'] =
                'Check missing decimal points in the unit prices before approving.';
          }
        }
        fields['items'] = jsonEncode(oldRows);
      }
      fields['document_type'] = 'invoice';
      ensureInvoice(fields);
      fields.putIfAbsent('paid', () => '');
      fileName = 'Corrected ${d["name"]}';
      page = 1;
      step = 2;
      status =
          'Check the date and enter missing amounts. Approval updates this record.';
    });
    checkpoint();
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
              children: [
                if (invoiceCandidate(d['fields']) &&
                    value(d, 'entry') != 'sale')
                  TextButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      repair(d);
                    },
                    child: const Text('Review & add to sales'),
                  ),
                if (invoiceCandidate(d['fields']))
                  invoiceSummary({
                    for (final e in (d['fields'] as Map).entries)
                      e.key.toString(): e.value is List
                          ? jsonEncode(e.value)
                          : e.value?.toString() ?? '',
                  }),
                ...Map<String, dynamic>.from(d['fields']).entries
                    .where(
                      (e) =>
                          !invoiceCandidate(d['fields']) ||
                          (!derivedKeys.contains(e.key) && e.key != 'items'),
                    )
                    .map(
                      (e) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Text(
                          '${e.key.replaceAll('_', ' ')}: ${e.value}',
                        ),
                      ),
                    )
                    .toList(),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => export(d, 'JSON'),
            child: const Text('JSON'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              export(d, 'PDF');
            },
            child: Text(
              missingCalculation(d['fields']) == null ? 'PDF' : 'Fix invoice',
            ),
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
          'Linked payments and stock changes will also be reversed.',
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
    child: Material(type: MaterialType.transparency, child: child),
  );
  bool invoiceMode = true;
  Widget scan() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (step < 2)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('Invoice')),
              ButtonSegment(value: false, label: Text('Auto detect')),
            ],
            selected: {invoiceMode},
            onSelectionChanged: busy
                ? null
                : (v) => setState(() => invoiceMode = v.first),
          ),
        ),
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
          'PDF, DOCX, TXT, CSV or image · up to 12 MB',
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
                      'Import an invoice',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: navy,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: busy ? null : choose,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('Choose file'),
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
                    preview(),
                    cacheWidth: 900,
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
          isExpanded: true,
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
        if (recognizing)
          TextButton(onPressed: stopScan, child: const Text('Stop scan')),
        if (!busy && image.isNotEmpty && step != 3)
          TextButton(onPressed: () => go(5), child: const Text('New invoice')),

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
                  'Choose a file or enter fields manually.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: muted, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => setState(() {
              fields['document_type'] = invoiceMode
                  ? 'invoice'
                  : 'general_document';
              ensureInvoice(fields);
              step = 2;
            }),
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Enter manually'),
          ),
        ] else ...[
          if (busy) const LinearProgressIndicator(),
          if (!fields.containsKey('items'))
            OutlinedButton(
              onPressed: () => setState(() {
                fields['document_type'] = 'invoice';
                ensureInvoice(fields);
                confirm = false;
                editorVersion++;
              }),
              child: const Text('Calculate as invoice'),
            ),
          if (invoiceCandidate(fields))
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Add to sales dashboard'),
              subtitle: Text(
                scannedSale
                    ? 'Uses printed total when available. Blank payment means unpaid.'
                    : 'Document only. Use for supplier purchases.',
              ),
              value: scannedSale,
              onChanged: (v) => setState(() {
                scannedSale = v;
                checkpoint();
                confirm = false;
              }),
            ),
          if (fields.containsKey('items')) invoiceSummary(),
          if (missingCalculation(fields) != null)
            Text(
              missingCalculation(fields)!,
              style: const TextStyle(color: teal),
            ),
          if (fields.containsKey('items')) ...[
            invoiceItemsEditor(),
            const SizedBox(height: 16),
          ],
          ...[
                for (final k in [
                  'invoice_number',
                  'paid',
                  'tax',
                  'discount',
                  'total',
                  'subtotal',
                ])
                  if (fields.containsKey(k)) k,
                ...fields.keys.where(
                  (k) => ![
                    'invoice_number',
                    'paid',
                    'tax',
                    'discount',
                    'total',
                    'subtotal',
                  ].contains(k),
                ),
              ]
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
                            labelText: k == 'tax'
                                ? 'Tax amount (optional)'
                                : k == 'paid'
                                ? 'Amount received'
                                : k.replaceAll('_', ' '),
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
              'Remember corrections',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'For similar documents on this device.',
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
              label: const Text('Approve & save'),
            ),
          ),
          const SizedBox(height: 80),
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
            if (items[i].containsKey('ocr_unit_price'))
              Text(
                'Check price read as ${items[i]["ocr_unit_price"]}. Enter the correct amount below.',
              ),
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

  Widget invoiceSummary([Map<String, String>? data]) {
    final fields = data ?? this.fields;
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
          for (final item in parseItems(fields['items'])) ...[
            const Divider(height: 18),
            Text(
              item['description'] ?? '',
              style: const TextStyle(fontWeight: FontWeight.bold, color: navy),
            ),
            Text(
              "${item['quantity']} × ${(item['unit_price'] ?? '').isEmpty ? '?' : item['unit_price']} = ${item['calculated_amount'] ?? '—'}",
              style: const TextStyle(fontSize: 16, color: navy),
            ),
          ],
          const Divider(height: 18),
          if (fields.containsKey('total_quantity'))
            Text(
              'Total quantity: ${fields['total_quantity']}',
              style: const TextStyle(color: navy),
            ),
          if ((fields['subtotal'] ?? '').isNotEmpty)
            amountRow('Printed subtotal', 'subtotal'),
          amountRow('Calculated item subtotal', 'calculated_subtotal'),
          if ((fields['tax'] ?? '').isNotEmpty)
            amountRow('Tax', 'tax')
          else if ([
            'cgst',
            'sgst',
            'igst',
          ].any((k) => (fields[k] ?? '').isNotEmpty)) ...[
            for (final k in ['cgst', 'sgst', 'igst'])
              if ((fields[k] ?? '').isNotEmpty) amountRow(k.toUpperCase(), k),
          ] else
            const Text('No tax added'),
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
            (fields['tax'] ?? '').isEmpty
                ? 'Calculated total'
                : 'If tax is extra',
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

  void backup() {
    final images = <String, String>{};
    for (final k in stock.keys) {
      final bytes = platform.read(photoKey(k));
      if (bytes.isNotEmpty) images[k] = bytes;
    }
    final now = DateTime.now();
    platform.download(
      jsonEncode({
        'format': 'smart-extract-v1',
        'saved': now.toIso8601String(),
        'records': records,
        'photos': images,
        'currency': currency,
      }),
      'SmartExtract-backup-${now.millisecondsSinceEpoch}.json',
      'application/json',
    );
  }

  Future<void> restore() async {
    try {
      final raw = await platform.backupInput();
      if (raw.isEmpty) return;
      final data = jsonDecode(raw);
      if (data is! Map || data['format'] != 'smart-extract-v1')
        throw const FormatException();
      final ids = records.map((d) => d['id']).toSet();
      final extra = <Map<String, dynamic>>[];
      for (final d in data['records'] as List) {
        if (d is! Map<String, dynamic> ||
            d['id'] is! String ||
            d['name'] is! String ||
            d['fields'] is! Map ||
            DateTime.tryParse(d['saved'].toString()) == null)
          throw const FormatException();
        if (value(d, 'entry') == 'sale' &&
            (parseMoney(value(d, 'total')) == null || due(d) < 0))
          throw const FormatException();
        if (ids.add(d['id'])) extra.add(d);
      }
      final pics = <String, String>{};
      for (final e in (data['photos'] as Map).entries) {
        final key = photoKey(e.key);
        if (platform.read(key).isNotEmpty) continue;
        final bytes = base64Decode(e.value);
        if (bytes.length > 100000 ||
            bytes.length < 8 ||
            bytes[0] != 137 ||
            bytes[1] != 80)
          throw const FormatException();
        pics[key] = e.value;
      }
      if (!mounted) return;
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Restore backup?'),
          content: Text(
            'Add ${extra.length} records and ${pics.length} photos. Existing IDs and photos are kept. Only restore files you trust.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Restore'),
            ),
          ],
        ),
      );
      if (yes != true) return;
      final merged = [...records, ...extra]
        ..sort((a, b) => b['saved'].compareTo(a['saved']));
      if (!persist(merged)) return;
      var missed = 0;
      for (final e in pics.entries) {
        if (!platform.save(e.key, e.value)) missed++;
      }
      photos.clear();
      selectMoney(data['currency'] ?? currency);
      toast(
        missed == 0
            ? 'Restored ${extra.length} records and ${pics.length} photos.'
            : 'Records restored. Storage full for $missed photos.',
      );
    } catch (_) {
      toast(
        'Cannot restore. Choose a valid SmartExtract backup in the web app.',
      );
    }
  }

  Widget library() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      heading(
        'Verified documents',
        'Backups contain unencrypted records and product photos. Keep them private.',
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: backup,
            icon: const Icon(Icons.download),
            label: const Text('Back up'),
          ),
          OutlinedButton.icon(
            onPressed: restore,
            icon: const Icon(Icons.restore),
            label: const Text('Restore'),
          ),
        ],
      ),
      const SizedBox(height: 12),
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
                    onTap: () => value(d, 'entry') == 'sale'
                        ? calculation(d)
                        : detail(d),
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
  final names = [
    'Overview',
    'Scan',
    'Invoices',
    'Ledger',
    'Stock',
    'New invoice',
  ];
  final icons = [
    Icons.space_dashboard_outlined,
    Icons.document_scanner_outlined,
    Icons.receipt_long_outlined,
    Icons.people_outline,
    Icons.inventory_2_outlined,
  ];
  String currency = 'INR',
      customer = '',
      product = '',
      qty = '1',
      price = '',
      taxPct = '0',
      discount = '0',
      paid = '';
  bool track = false;
  final cart = <Map<String, String>>[];
  int cents(dynamic v) => ((parseMoney('$v') ?? 0) * 100).round();
  String cash(int n) => (n / 100).toStringAsFixed(2);
  String moneyLabel(int n) =>
      '${currency == "INR" ? "₹" : currency + " "}${cash(n)}';
  List<Map<String, dynamic>>? indexed;
  String indexedCurrency = '';
  List<Map<String, dynamic>> localSales = [];
  Map<String, double> inventoryCache = {};
  Map<String, String> prices = {};
  final photos = <String, Uint8List?>{};
  String stockSearch = '';
  void indexBooks() {
    if (identical(indexed, records) && indexedCurrency == currency) return;
    indexed = records;
    indexedCurrency = currency;
    localSales = [];
    pendingSales = [];
    inventoryCache = {};
    prices = {};
    for (final d in records) {
      final same = value(d, 'currency') == currency;
      if (same && value(d, 'entry') == 'sale') {
        localSales.add(d);
        if (due(d) > 0) pendingSales.add(d);
      }
      final direction = value(d, 'stock_change');
      if (direction.isEmpty) continue;
      for (final i in parseItems(d['fields']['items'])) {
        final key = (i['description'] ?? '').trim().toLowerCase();
        if (key.isEmpty) continue;
        inventoryCache[key] =
            (inventoryCache[key] ?? 0) +
            (double.tryParse(i['quantity'] ?? '') ?? 0) *
                (direction == 'in' ? 1 : -1);
        if (same && value(d, 'selling_price').isNotEmpty)
          prices.putIfAbsent(key, () => value(d, 'selling_price'));
      }
    }
  }

  List<Map<String, dynamic>> get sales {
    indexBooks();
    return localSales;
  }

  int due(Map<String, dynamic> d) =>
      cents(value(d, 'total')) - cents(value(d, 'paid'));
  Map<String, double> get stock {
    indexBooks();
    return inventoryCache;
  }

  String photoKey(String k) => 'product_' + base64Url.encode(utf8.encode(k));
  Future<void> photo(String k) async {
    try {
      final picked = await platform.pick();
      if (picked.isEmpty) return;
      final bytes = base64Decode(
        jsonDecode(picked)['image'].toString().split(',').last,
      );
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 96,
        targetHeight: 96,
        allowUpscaling: false,
      );
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      final small = data!.buffer.asUint8List();
      if (!platform.save(photoKey(k), base64Encode(small)))
        return toast('No storage available for photo.');
      if (mounted) setState(() => photos[k] = small);
    } catch (_) {
      toast('Choose a smaller JPG or PNG.');
    }
  }

  Widget thumb(String name, {bool edit = false}) {
    final k = name.trim().toLowerCase();
    if (!photos.containsKey(k)) {
      final stored = platform.read(photoKey(k));
      photos[k] = stored.isEmpty ? null : base64Decode(stored);
    }
    final bytes = photos[k];
    final icon = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: bytes == null
          ? Container(
              width: 42,
              height: 42,
              color: pale,
              child: Icon(
                edit ? Icons.add_a_photo_outlined : Icons.inventory_2_outlined,
                color: teal,
                size: 21,
              ),
            )
          : Image.memory(bytes, width: 42, height: 42, fit: BoxFit.cover),
    );
    return edit
        ? Tooltip(
            message: 'Choose product photo',
            child: InkWell(
              onTap: () => photo(k),
              child: bytes == null ? icon : entrance(bytes, icon),
            ),
          )
        : icon;
  }

  Future<void> pickProduct() async {
    String filter = '';
    final key = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final keys = stock.keys.where((k) => k.contains(filter)).toList();
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: SizedBox(
              height: MediaQuery.sizeOf(ctx).height * .55,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: TextField(
                      decoration: const InputDecoration(
                        labelText: 'Find a product',
                      ),
                      onChanged: (v) => refresh(() => filter = v.toLowerCase()),
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: keys.length,
                      itemBuilder: (_, i) {
                        final k = keys[i];
                        return ListTile(
                          enabled: stock[k]! > 0,
                          leading: thumb(k),
                          title: Text(k),
                          subtitle: Text('${fmtQty(stock[k]!)} in stock'),
                          trailing: Text(
                            prices.containsKey(k)
                                ? moneyLabel(cents(prices[k]))
                                : 'Enter price',
                          ),
                          onTap: () => Navigator.pop(ctx, k),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (key != null && mounted)
      setState(() {
        product = key;
        price = prices[key] ?? '';
        qty = '1';
        track = true;
        editorVersion++;
      });
  }

  Widget today() {
    final day = DateTime.now().toIso8601String().split('T').first;
    final bills = sales
        .where((d) => d['saved'].toString().startsWith(day))
        .toList();
    final sum = bills.fold<int>(0, (a, d) => a + cents(value(d, 'total')));
    final left = bills.fold<int>(0, (a, d) => a + due(d));
    final low = stock.values.where((n) => n <= 5).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        titleLine('Today’s sales'),
        panel(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${bills.length} ${bills.length == 1 ? 'invoice' : 'invoices'}  ·  ${moneyLabel(sum)}',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                ),
              ),
              Text(
                'Received ${moneyLabel(sum - left)}   ·   Due ${moneyLabel(left)}',
              ),
              if (low > 0)
                TextButton(
                  onPressed: () => go(4),
                  child: Text('$low products at 5 units or less'),
                ),
            ],
          ),
        ),
      ],
    );
  }

  void go(int i) => setState(() => page = i);
  Widget titleLine(String label) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Text(
      label,
      style: const TextStyle(
        fontSize: 21,
        fontWeight: FontWeight.w700,
        letterSpacing: -.6,
        color: navy,
      ),
    ),
  );
  Widget entrance(Object id, Widget content, {double start = .95}) {
    if (MediaQuery.disableAnimationsOf(context)) return content;
    return TweenAnimationBuilder<double>(
      key: ValueKey(id),
      duration: const Duration(milliseconds: 190),
      tween: Tween(begin: start, end: 1),
      curve: Curves.easeOutCubic,
      child: RepaintBoundary(child: content),
      builder: (_, v, c) => Transform.translate(
        offset: Offset(0, (1 - v) * 90),
        child: Transform.scale(
          scale: v,
          alignment: Alignment.centerLeft,
          child: c,
        ),
      ),
    );
  }

  Widget animated(int n, {Color color = navy, double size = 30}) => entrance(
    'amount-$n',
    FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(
        moneyLabel(n),
        style: TextStyle(
          color: color,
          fontSize: size,
          fontWeight: FontWeight.w700,
          letterSpacing: -.7,
        ),
      ),
    ),
    start: .975,
  );
  Widget input(
    String name,
    String initial,
    ValueChanged<String> change, {
    bool numeric = false,
    bool phone = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      initialValue: initial,
      keyboardType: phone
          ? TextInputType.phone
          : numeric
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      decoration: InputDecoration(labelText: name),
      onChanged: (v) {
        if (!numeric || page == 4 || page == 3 || page == 0) {
          change(v);
        } else {
          setState(() => change(v));
        }
      },
    ),
  );
  Widget pair(Widget a, Widget b) => Row(
    children: [
      Expanded(child: a),
      const SizedBox(width: 12),
      Expanded(child: b),
    ],
  );
  Widget action(String text, IconData icon, VoidCallback fn) =>
      FilledButton.icon(
        onPressed: fn,
        icon: Icon(icon, size: 19),
        label: Text(text),
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 49),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      );
  bool persist(List<Map<String, dynamic>> next) {
    if (!platform.save('se_records_v1', jsonEncode(next))) {
      toast('Storage full. Changes were not saved.');
      return false;
    }
    setState(() => records = next);
    return true;
  }

  Map<String, dynamic> record(String name, Map<String, dynamic> f) => {
    'id': DateTime.now().microsecondsSinceEpoch.toString(),
    'saved': DateTime.now().toIso8601String(),
    'name': name,
    'fields': f,
    'raw': '',
    'learn': false,
  };
  Future<void> adjustment([Map<String, dynamic>? sale]) async {
    String item = '', units = '', rate = '', selling = '';
    bool incoming = true;
    final payment = sale != null;
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: Text(payment ? 'Receive payment' : 'Adjust stock'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!payment) ...[
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('Stock in')),
                      ButtonSegment(value: false, label: Text('Stock out')),
                    ],
                    selected: {incoming},
                    onSelectionChanged: (v) =>
                        refresh(() => incoming = v.first),
                  ),
                  const SizedBox(height: 16),
                  input('Product name', item, (v) => item = v.trim()),
                ] else
                  Text('Outstanding  ${moneyLabel(due(sale))}'),
                const SizedBox(height: 12),
                input(
                  payment ? 'Amount received' : 'Quantity',
                  units,
                  (v) => refresh(() => units = v),
                  numeric: true,
                ),
                if (!payment)
                  input(
                    'Unit cost ($currency)',
                    rate,
                    (v) => refresh(() => rate = v),
                    numeric: true,
                  ),
                if (!payment && incoming)
                  input(
                    'Selling price (optional)',
                    selling,
                    (v) => selling = v,
                    numeric: true,
                  ),
                if (!payment)
                  Text(
                    'Movement value  ${moneyLabel(((parseMoney(units) ?? 0) * cents(rate)).round())}',
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final n = double.tryParse(units);
                if (n == null || !n.isFinite || n <= 0 || n > 1e9)
                  return toast('Enter a positive amount.');
                if (payment) {
                  final x = cents(units);
                  if (x <= 0 || x > due(sale))
                    return toast('Check the outstanding amount.');
                  final f = {
                    ...sale['fields'] as Map,
                    'paid': cash(cents(value(sale, 'paid')) + x),
                    'payments': [
                      ...?sale['fields']['payments'] as List?,
                      {
                        'date': DateTime.now().toIso8601String(),
                        'amount': cash(x),
                      },
                    ],
                  };
                  if (!persist([
                    for (final d in records)
                      if (d == sale)
                        {...d, 'fields': Map<String, dynamic>.from(f)}
                      else
                        d,
                  ]))
                    return;
                } else {
                  if (incoming && selling.isNotEmpty && cents(selling) <= 0)
                    return toast('Check selling price.');
                  if (item.isEmpty ||
                      parseMoney(rate) == null ||
                      cents(rate) < 0)
                    return toast('Enter product and unit cost.');
                  if (!incoming && n > (stock[item.toLowerCase()] ?? 0))
                    return toast('Insufficient stock.');
                  if (!persist([
                    record(item, {
                      'document_type': 'stock',
                      if (incoming && selling.isNotEmpty)
                        'selling_price': cash(cents(selling)),
                      'currency': currency,
                      'stock_change': incoming ? 'in' : 'out',
                      'items': [
                        {
                          'description': item,
                          'quantity': units,
                          'unit_price': cash(cents(rate)),
                          'amount': cash((n * cents(rate)).round()),
                        },
                      ],
                    }),
                    ...records,
                  ]))
                    return;
                }
                Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  String customerPhone = '', ledgerQuery = '', ledgerFilter = 'All';
  String digits(String s) => s.replaceAll(RegExp(r'\D'), '');
  bool validPhone(String phone) =>
      phone.trim().isEmpty ||
      (RegExp(r'^\+?[\d ()-]+$').hasMatch(phone.trim()) &&
          digits(phone).length >= 7 &&
          digits(phone).length <= 15);
  String account(Map<String, dynamic> d) {
    final name = value(
      d,
      'customer_name',
    ).trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final phone = digits(value(d, 'customer_phone'));
    if ((name == 'walk-in' || name.isEmpty) && phone.isEmpty)
      return 'walk:${d["id"]}';
    return jsonEncode([name, phone]);
  }

  Future<void> editContact(List<Map<String, dynamic>> bills) async {
    var name = value(bills.first, 'customer_name'),
        phone = value(bills.first, 'customer_phone');
    String? error;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          title: const Text('Edit customer'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Updates ${bills.length} invoice(s) in $currency. Matching names and phone numbers share a ledger.',
                ),
                TextFormField(
                  initialValue: name,
                  decoration: const InputDecoration(labelText: 'Customer'),
                  onChanged: (v) => name = v,
                ),
                TextFormField(
                  initialValue: phone,
                  keyboardType: TextInputType.phone,
                  decoration: InputDecoration(
                    labelText: 'Phone (optional)',
                    errorText: error,
                  ),
                  onChanged: (v) => phone = v,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (name.trim().isEmpty || !validPhone(phone)) {
                  refresh(() => error = 'Check name and phone (7–15 digits)');
                  return;
                }
                final selected = bills.toSet();
                if (persist([
                  for (final d in records)
                    if (selected.contains(d))
                      {
                        ...d,
                        'fields': {
                          ...d['fields'],
                          'customer_name': name.trim(),
                          'customer_phone': phone.trim(),
                        },
                      }
                    else
                      d,
                ]))
                  Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  Widget customerList(Map<String, List<Map<String, dynamic>>> groups) {
    final query = ledgerQuery.trim().toLowerCase();
    final cards = <Widget>[];
    for (final entry in groups.entries) {
      final bills = entry.value, first = bills.first;
      final name = value(first, 'customer_name'),
          phone = value(first, 'customer_phone');
      if (!name.toLowerCase().contains(query) &&
          !(digits(query).isNotEmpty && digits(phone).contains(digits(query))))
        continue;
      final received = bills.fold<int>(
        0,
        (s, d) => s + cents(value(d, 'paid')),
      );
      final balance = bills.fold<int>(0, (s, d) => s + due(d));
      final status = balance == 0
          ? 'Paid'
          : received == 0
          ? 'Unpaid'
          : 'Part-paid';
      if (ledgerFilter != 'All' &&
          ledgerFilter != status &&
          !(ledgerFilter == 'Due' && balance > 0))
        continue;
      final color = balance == 0 ? const Color(0xff117747) : teal;
      cards.add(
        Card(
          color: Colors.white,
          elevation: 0,
          margin: const EdgeInsets.only(bottom: 12),
          child: ExpansionTile(
            key: PageStorageKey('$currency-${entry.key}'),
            title: Text(
              name.isEmpty ? 'Walk-in' : name,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (phone.isNotEmpty) Text(phone),
                Text(
                  '$status  ·  ${bills.length} ${bills.length == 1 ? "invoice" : "invoices"}',
                  style: TextStyle(color: color, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: balance + received == 0
                      ? 1
                      : received / (balance + received),
                  color: const Color(0xff117747),
                  backgroundColor: pale,
                ),
                const SizedBox(height: 8),
                Text('Billed  ${moneyLabel(received + balance)}'),
                Text('Received  ${moneyLabel(received)}'),
                Text(
                  'Due  ${moneyLabel(balance)}',
                  style: TextStyle(color: color, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            children: [
              Wrap(
                children: [
                  TextButton.icon(
                    onPressed: () => editContact(bills),
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('Edit contact'),
                  ),
                  if (phone.isNotEmpty)
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: phone));
                        toast('Number copied');
                      },
                      icon: const Icon(Icons.copy),
                      label: const Text('Copy number'),
                    ),
                  TextButton.icon(
                    onPressed: () {
                      if (cart.isNotEmpty ||
                          customer.isNotEmpty ||
                          customerPhone.isNotEmpty)
                        return toast('Finish the current invoice first.');
                      customer = name;
                      customerPhone = phone;
                      go(5);
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('New invoice'),
                  ),
                ],
              ),
              for (final d in bills) saleTile(d),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextFormField(
          initialValue: ledgerQuery,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: 'Search name or phone',
          ),
          onChanged: (v) => setState(() => ledgerQuery = v),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          children: [
            for (final label in ['All', 'Due', 'Unpaid', 'Part-paid', 'Paid'])
              ChoiceChip(
                label: Text(label),
                showCheckmark: false,
                selected: ledgerFilter == label,
                onSelected: (_) => setState(() => ledgerFilter = label),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (cards.isEmpty) const Text('No matching customers.'),
        ...cards,
      ],
    );
  }

  Widget book(bool home) {
    final total = sales.fold<int>(0, (s, d) => s + cents(value(d, 'total')));
    final outstanding = sales.fold<int>(0, (s, d) => s + due(d));
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final d in sales) {
      (groups[account(d)] ??= []).add(d);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: navy,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    home ? 'Total sales' : 'To collect',
                    style: const TextStyle(color: Colors.white70, fontSize: 16),
                  ),
                  const Spacer(),
                  const Icon(
                    Icons.trending_up_rounded,
                    color: Color(0xffffad70),
                    size: 32,
                  ),
                ],
              ),
              animated(
                home ? total : outstanding,
                color: Colors.white,
                size: 39,
              ),
              const SizedBox(height: 20),
              const Divider(color: Colors.white24),
              const SizedBox(height: 12),
              pair(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Received',
                      style: TextStyle(color: Colors.white70),
                    ),
                    animated(
                      total - outstanding,
                      color: const Color(0xff91e5bc),
                      size: 20,
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Outstanding',
                      style: TextStyle(color: Colors.white70),
                    ),
                    animated(
                      outstanding,
                      color: const Color(0xffffb985),
                      size: 20,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        pair(
          action('New invoice', Icons.add, () => go(5)),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 49),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            onPressed: () => go(1),
            icon: const Icon(Icons.document_scanner_outlined),
            label: const Text('Scan bill'),
          ),
        ),
        if (home) ...[
          for (final code in ['INR', 'USD', 'EUR', 'GBP'])
            if (code != currency &&
                records.any(
                  (d) =>
                      value(d, 'entry') == 'sale' &&
                      value(d, 'currency') == code,
                ))
              TextButton(
                onPressed: () => setState(() => selectMoney(code)),
                child: Text('View $code sales'),
              ),
          if (records.any(
            (d) => invoiceCandidate(d['fields']) && value(d, 'entry') != 'sale',
          ))
            TextButton(
              onPressed: () => go(2),
              child: const Text('Review saved invoices outside sales'),
            ),
          today(),
          titleLine('Quick access'),
          pair(
            panel(
              ListTile(
                contentPadding: EdgeInsets.zero,
                onTap: () => go(3),
                leading: const Icon(Icons.people_outline, color: teal),
                title: Text('${groups.length}'),
                subtitle: const Text('Customers'),
              ),
              padding: const EdgeInsets.all(10),
            ),
            panel(
              ListTile(
                contentPadding: EdgeInsets.zero,
                onTap: () => go(4),
                leading: const Icon(Icons.inventory_2_outlined, color: teal),
                title: Text('${stock.length}'),
                subtitle: const Text('Products'),
              ),
              padding: const EdgeInsets.all(10),
            ),
          ),
        ],
        titleLine(home ? 'Recent sales' : 'Customer balances'),
        if (sales.isEmpty)
          panel(
            const Column(
              children: [
                Icon(Icons.receipt_long_outlined, size: 38, color: muted),
                SizedBox(height: 10),
                Text('Your first sale will appear here.'),
              ],
            ),
          ),
        if (!home && sales.isNotEmpty) customerList(groups),
        if (home)
          for (final d in sales.take(6)) saleTile(d),
      ],
    );
  }

  List<Map<String, dynamic>> pendingSales = [];
  List<Map<String, dynamic>> get unpaid {
    indexBooks();
    return pendingSales;
  }

  void alerts() => showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(20),
        children: [
          titleLine('Payment reminders · $currency'),
          if (unpaid.isEmpty) const Text('No payments outstanding.'),
          for (final d in unpaid)
            ListTile(
              title: Text(value(d, 'customer_name')),
              subtitle: Text(
                [
                  value(d, 'invoice_number'),
                  value(d, 'customer_phone'),
                ].where((v) => v.isNotEmpty).join(' · '),
              ),
              trailing: Text(moneyLabel(due(d))),
              onTap: () {
                Navigator.pop(ctx);
                adjustment(d);
              },
            ),
        ],
      ),
    ),
  );
  Future<void> calculation(Map<String, dynamic> d) async {
    final f = Map<String, dynamic>.from(d['fields']);
    final rows = parseItems(f['items']);
    final code = value(d, 'currency');
    String display(int n) => '$code ${cash(n)}';
    final paid = cents(f['paid']);
    final original = cents(f['total']);
    final tax = parseMoney(value(d, 'tax')) != null
        ? cents(f['tax'])
        : ['cgst', 'sgst', 'igst'].fold<int>(0, (a, k) => a + cents(f[k]));
    final discount = cents(f['discount']);
    final editable = TextEditingController(text: cash(original));
    String mode = 'printed';
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, refresh) {
            final complete =
                rows.isNotEmpty &&
                rows.every(
                  (r) =>
                      parseMoney(r['unit_price'] ?? '') != null &&
                      parseMoney(r['quantity'] ?? '') != null,
                );
            final sub = complete
                ? rows.fold<int>(
                    0,
                    (a, r) =>
                        a +
                        (parseMoney(r['quantity']!)! * cents(r['unit_price']))
                            .round(),
                  )
                : cents(f['subtotal']);
            final base = sub - discount;
            final amount = mode == 'printed'
                ? cents(editable.text)
                : base + (mode == 'add' ? tax : 0);
            final valid =
                amount >= paid &&
                amount >= 0 &&
                (mode != 'printed' || parseMoney(editable.text) != null);
            Widget line(String label, int n, {bool strong = false}) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                children: [
                  Expanded(child: Text(label)),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        display(n),
                        style: TextStyle(
                          fontSize: strong ? 18 : 15,
                          fontWeight: strong
                              ? FontWeight.w800
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
            return Scaffold(
              backgroundColor: bg,
              appBar: AppBar(
                title: const Text('Invoice calculation'),
                actions: [
                  IconButton(
                    tooltip: 'Export saved PDF',
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    onPressed: () => export(d, 'PDF'),
                  ),
                ],
              ),
              body: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 660),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            value(d, 'customer_name'),
                            style: const TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            [
                              value(d, 'invoice_number'),
                              value(d, 'invoice_date'),
                            ].where((x) => x.isNotEmpty).join('  ·  '),
                            style: const TextStyle(color: muted),
                          ),
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: navy,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Balance due',
                                  style: TextStyle(color: Colors.white70),
                                ),
                                FittedBox(
                                  child: Text(
                                    valid
                                        ? display(amount - paid)
                                        : 'Check total',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 32,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(5),
                                  child: LinearProgressIndicator(
                                    value: amount > 0
                                        ? (paid / amount).clamp(0.0, 1.0)
                                        : 0,
                                    minHeight: 7,
                                    color: const Color(0xff92e0af),
                                    backgroundColor: Colors.white24,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Received ${display(paid)}  of  ${display(amount)}',
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ],
                            ),
                          ),
                          titleLine('Items'),
                          panel(
                            Column(
                              children: [
                                for (final r in rows) ...[
                                  Row(
                                    children: [
                                      thumb(r['description'] ?? ''),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              r['description'] ?? '',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            Text(
                                              '${r["quantity"]} × ${r["unit_price"]}',
                                              style: const TextStyle(
                                                color: muted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Text(
                                        complete
                                            ? cash(
                                                (parseMoney(r['quantity']!)! *
                                                        cents(r['unit_price']))
                                                    .round(),
                                              )
                                            : 'Check',
                                      ),
                                    ],
                                  ),
                                  const Divider(height: 24),
                                ],
                                if (!complete && rows.isNotEmpty)
                                  const Text('Some item amounts need review.'),
                                line('Subtotal', sub),
                                if (discount != 0) line('Discount', -discount),
                                line('Tax shown', tax),
                                line('Saved total', original, strong: true),
                                if ((complete || sub > 0) &&
                                    base + tax != original)
                                  Text(
                                    'Adding tax gives ${display(base + tax)}. Check whether the prices include tax.',
                                    style: const TextStyle(color: teal),
                                  ),
                              ],
                            ),
                          ),
                          titleLine('Confirm the amount'),
                          panel(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                DropdownButtonFormField<String>(
                                  initialValue: mode,
                                  isExpanded: true,
                                  decoration: const InputDecoration(
                                    labelText: 'Use for this sale',
                                  ),
                                  items: [
                                    const DropdownMenuItem(
                                      value: 'printed',
                                      child: Text('Invoice total'),
                                    ),
                                    if (complete || sub > 0) ...[
                                      const DropdownMenuItem(
                                        value: 'included',
                                        child: Text('Items • tax included'),
                                      ),
                                      const DropdownMenuItem(
                                        value: 'add',
                                        child: Text('Items + tax'),
                                      ),
                                    ],
                                  ],
                                  onChanged: (v) => refresh(() => mode = v!),
                                ),
                                if (mode == 'printed') ...[
                                  const SizedBox(height: 14),
                                  TextField(
                                    controller: editable,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                          decimal: true,
                                        ),
                                    decoration: InputDecoration(
                                      labelText: 'Invoice total ($code)',
                                    ),
                                    onChanged: (_) => refresh(() {}),
                                  ),
                                ],
                                line('Invoice total', amount),
                                line('Received', -paid),
                                const Divider(),
                                line(
                                  'Balance due',
                                  amount - paid,
                                  strong: true,
                                ),
                                if (!valid)
                                  const Text(
                                    'Enter a total at least equal to the amount received.',
                                  ),
                                FilledButton(
                                  onPressed: !valid || amount == original
                                      ? null
                                      : () {
                                          final next = {
                                            ...f,
                                            'total': cash(amount),
                                            'previous_total': cash(original),
                                            'total_basis': mode,
                                          };
                                          final updated = {
                                            ...d,
                                            'fields': structuredFields(
                                              next,
                                              acknowledged: true,
                                            ),
                                          };
                                          if (persist([
                                            for (final x in records)
                                              if (x['id'] == d['id'])
                                                updated
                                              else
                                                x,
                                          ])) {
                                            Navigator.pop(ctx);
                                            toast(
                                              'Invoice and balance updated.',
                                            );
                                          }
                                        },
                                  child: const Text('Save corrected total'),
                                ),
                                TextButton(
                                  onPressed: () => detail(d),
                                  child: const Text(
                                    'View saved details & exports',
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget saleTile(Map<String, dynamic> d) {
    final left = due(d), paid = cents(value(d, 'paid'));
    final state = left == 0
        ? 'Paid'
        : paid == 0
        ? 'Unpaid'
        : 'Part-paid';
    return Card(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => calculation(d),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      value(d, 'customer_name'),
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 17,
                      ),
                    ),
                  ),
                  Text(
                    state,
                    style: TextStyle(
                      color: left == 0 ? const Color(0xff117747) : teal,
                    ),
                  ),
                ],
              ),
              Text(
                value(d, 'invoice_number'),
                style: const TextStyle(color: muted),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  for (final e in {
                    'Total': paid + left,
                    'Received': paid,
                    'Due': left,
                  }.entries)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              e.key,
                              style: const TextStyle(
                                color: muted,
                                fontSize: 12,
                              ),
                            ),
                            FittedBox(
                              child: Text(
                                moneyLabel(e.value),
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const Divider(height: 24),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => calculation(d),
                    child: const Text('Calculation'),
                  ),
                  if (left > 0)
                    TextButton(
                      onPressed: () => adjustment(d),
                      child: const Text('Record payment'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget bill() {
    final sub = cart.fold<int>(0, (s, r) => s + cents(r['amount']));
    final base = sub - cents(discount);
    final tax = (base * (parseMoney(taxPct) ?? 0) / 100).round();
    final total = base + tax;
    final q = double.tryParse(qty) ?? 0;
    final line = q.isFinite && q.abs() < 1e9 ? (q * cents(price)).round() : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        panel(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              input('Customer', customer, (v) => customer = v),
              input(
                'Phone (optional)',
                customerPhone,
                (v) => customerPhone = v,
                phone: true,
              ),
              if (stock.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: pickProduct,
                  icon: const Icon(Icons.inventory_2_outlined),
                  label: const Text('Choose from stock'),
                ),
              if (prices.containsKey(product))
                entrance(
                  'selected-$product',
                  ListTile(
                    leading: thumb(product),
                    title: Text(product),
                    subtitle: Text('${fmtQty(stock[product] ?? 0)} available'),
                  ),
                ),
              input('Product', product, (v) => product = v),
              pair(
                input('Quantity', qty, (v) => qty = v, numeric: true),
                input('Unit price', price, (v) => price = v, numeric: true),
              ),
              pair(
                animated(line, size: 21),
                action('Add item', Icons.add, () {
                  if (product.trim().isEmpty || q <= 0 || line <= 0)
                    return toast('Check product, quantity and price.');
                  setState(() {
                    cart.add({
                      'description': product.trim(),
                      'quantity': qty,
                      'unit_price': cash(cents(price)),
                      'amount': cash(line),
                    });
                    product = '';
                    qty = '1';
                    price = '';
                    editorVersion++;
                  });
                }),
              ),
              for (final r in cart)
                entrance(
                  r,
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: thumb(r['description']!),
                    title: Text(r['description']!),
                    subtitle: Text(
                      '${r["quantity"]} × ${r["unit_price"]} = ${r["amount"]}',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() => cart.remove(r)),
                    ),
                  ),
                ),
              const Divider(height: 32),
              pair(
                input('Discount', discount, (v) => discount = v, numeric: true),
                input('Tax %', taxPct, (v) => taxPct = v, numeric: true),
              ),
              input('Received', paid, (v) => paid = v, numeric: true),
              TextButton(
                onPressed: total > 0
                    ? () => setState(() {
                        paid = cash(total);
                        editorVersion++;
                      })
                    : null,
                child: const Text('Paid in full'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Deduct from stock'),
                value: track,
                onChanged: (v) => setState(() => track = v),
              ),
              Text('Subtotal  ${moneyLabel(sub)}     Tax  ${moneyLabel(tax)}'),
              const SizedBox(height: 10),
              const Text('Invoice total'),
              animated(total),
              Text('Balance  ${moneyLabel(total - cents(paid))}'),
              const SizedBox(height: 16),
              action('Approve sale', Icons.check, () {
                if (!validPhone(customerPhone))
                  return toast('Enter a phone number with 7–15 digits.');
                if ((customer.trim().isEmpty && cents(paid) != total) ||
                    cart.isEmpty ||
                    product.isNotEmpty ||
                    price.isNotEmpty)
                  return toast('Enter customer and add all items first.');
                if ([discount, taxPct, paid].any(
                      (v) =>
                          v.isNotEmpty &&
                          (parseMoney(v) == null || parseMoney(v)! < 0),
                    ) ||
                    base < 0 ||
                    cents(paid) > total)
                  return toast('Check discount, tax and payment.');
                if (track) {
                  final available = Map<String, double>.from(stock);
                  for (final r in cart) {
                    final k = r['description']!.toLowerCase();
                    available[k] =
                        (available[k] ?? 0) - double.parse(r['quantity']!);
                    if (available[k]! < -0.000001)
                      return toast('Insufficient stock for $k');
                  }
                }
                final id = 'INV-${DateTime.now().millisecondsSinceEpoch}';
                final f = structuredFields({
                  'entry': 'sale',
                  'document_type': 'invoice',
                  'customer_name': customer.trim().isEmpty
                      ? 'Walk-in'
                      : customer.trim(),
                  'customer_phone': customerPhone.trim(),
                  'invoice_number': id,
                  'invoice_date': DateTime.now()
                      .toIso8601String()
                      .split('T')
                      .first,
                  'currency': currency,
                  'items': cart,
                  'subtotal': cash(sub),
                  'discount': cash(cents(discount)),
                  'tax': cash(tax),
                  'total': cash(total),
                  'paid': cash(cents(paid)),
                  if (track) 'stock_change': 'out',
                });
                f['tax_rate'] = taxPct.isEmpty ? '0' : taxPct;
                if (persist([record(id, f), ...records])) {
                  cart.clear();
                  customer = customerPhone = paid = '';
                  discount = taxPct = '0';
                  track = false;
                  editorVersion++;
                  go(0);
                }
              }),
            ],
          ),
        ),
      ],
    );
  }

  Widget inventory() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      action('Adjust stock', Icons.add, () => adjustment()),
      titleLine('On hand'),
      const Text('Tap the camera or photo to choose a product image.'),
      const SizedBox(height: 12),
      TextField(
        decoration: const InputDecoration(labelText: 'Search stock'),
        onChanged: (v) => setState(() => stockSearch = v.toLowerCase()),
      ),
      if (stock.isEmpty)
        panel(const Text('Add opening stock to start tracking products.')),
      for (final e
          in stock.entries.where((e) => e.key.contains(stockSearch)).take(60))
        ListTile(
          leading: thumb(e.key, edit: true),
          title: Text(e.key),
          subtitle: Text(
            [
              if (prices.containsKey(e.key)) moneyLabel(cents(prices[e.key])),
              if (e.value <= 5) e.value <= 0 ? 'Out of stock' : 'Low stock',
            ].join(' · '),
          ),
          trailing: Text(fmtQty(double.parse(e.value.toStringAsFixed(6)))),
        ),
      titleLine('Recent stock movements'),
      for (final d
          in records.where((d) => value(d, 'stock_change').isNotEmpty).take(20))
        if (value(d, 'stock_change').isNotEmpty)
          ListTile(
            onTap: () =>
                value(d, 'entry') == 'sale' ? calculation(d) : detail(d),
            title: Text(d['name']),
            subtitle: Text(d['saved'].toString().split('T').first),
            trailing: Text(
              value(d, 'stock_change') == 'in' ? 'Stock in' : 'Stock out',
            ),
          ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    if (!kIsWeb && !nativeSignedIn) return mobileSignIn();
    final wide = MediaQuery.sizeOf(context).width > 800;
    final idx = page == 5 ? 2 : page;
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        title: const FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.layers_rounded, color: teal),
              SizedBox(width: 8),
              Text(
                'SmartExtract',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.6,
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (!kIsWeb)
            IconButton(
              tooltip: 'Sign out',
              onPressed: signOutMobileGoogle,
              icon: const Icon(Icons.logout_rounded),
            ),
          if (kIsWeb)
            IconButton(
              tooltip: 'App lock',
              onPressed: () => platform.lockSettings(),
              icon: const Icon(Icons.lock_outline),
            ),
          IconButton(
            tooltip: 'Payment reminders',
            onPressed: alerts,
            icon: Badge(
              isLabelVisible: unpaid.isNotEmpty,
              label: Text('${unpaid.length}'),
              child: const Icon(Icons.notifications_none_rounded),
            ),
          ),
          DropdownButton<String>(
            value: currency,
            underline: const SizedBox(),
            items: [
              for (final c in ['INR', 'USD', 'EUR', 'GBP'])
                DropdownMenuItem(value: c, child: Text(c)),
            ],
            onChanged: (v) {
              if (cart.isNotEmpty || price.isNotEmpty)
                return toast('Finish the current sale first.');
              setState(() => selectMoney(v!));
            },
          ),
          const SizedBox(width: 16),
        ],
      ),
      bottomSheet: page == 1 && step == 2 && fields.containsKey('items')
          ? Material(
              color: navy,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          fields['calculated_subtotal'] != null
                              ? 'Item subtotal'
                              : 'Check item prices',
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                      Text(
                        fields['calculated_subtotal'] == null
                            ? '—'
                            : "${fields['currency'] ?? ''} ${fields['calculated_subtotal']}",
                        style: const TextStyle(
                          fontSize: 18,
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              height: 68,
              backgroundColor: Colors.white,
              indicatorColor: pale,
              selectedIndex: idx,
              onDestinationSelected: go,
              destinations: [
                for (int i = 0; i < 5; i++)
                  NavigationDestination(
                    icon: Icon(icons[i]),
                    label: i == 0 ? 'Home' : names[i],
                  ),
              ],
            ),
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              extended: true,
              selectedIndex: idx,
              onDestinationSelected: go,
              indicatorColor: pale,
              destinations: [
                for (int i = 0; i < 5; i++)
                  NavigationRailDestination(
                    icon: Icon(icons[i]),
                    label: Text(names[i]),
                  ),
              ],
            ),
          Expanded(
            child: RepaintBoundary(
              child: SingleChildScrollView(
                key: ValueKey(page),
                padding: EdgeInsets.all(wide ? 32 : 16),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: page == 1 ? 1150 : 790,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (page != 2)
                          Row(
                            children: [
                              if (page == 5)
                                IconButton(
                                  onPressed: () => go(0),
                                  icon: const Icon(Icons.arrow_back),
                                ),
                              Flexible(
                                child: entrance(
                                  'heading-$page',
                                  titleLine(names[page]),
                                ),
                              ),
                            ],
                          ),
                        switch (page) {
                          0 => book(true),
                          1 => scan(),
                          2 => library(),
                          3 => book(false),
                          4 => inventory(),
                          _ => KeyedSubtree(
                            key: ValueKey(editorVersion),
                            child: bill(),
                          ),
                        },
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
