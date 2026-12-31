import 'dart:js_interop';

@JS('smartRead')
external JSString _read(JSString key);
@JS('smartSave')
external JSBoolean _save(JSString key, JSString value);
@JS('smartPick')
external JSPromise<JSString> _pick();
@JS('smartOcr')
external JSPromise<JSString> _ocr(
  JSString data,
  JSString lang,
  JSString preferred,
);
@JS('smartTranslate')
external JSPromise<JSString> _translate(JSString text, JSString lang);
@JS('smartDownload')
external void _download(JSString data, JSString name, JSString type);
@JS('smartPdf')
external void _pdf(JSString data, JSString name);
String read(String k) => _read(k.toJS).toDart;
bool save(String k, String v) => _save(k.toJS, v.toJS).toDart;
Future<String> pick() async => (await _pick().toDart).toDart;
Future<String> ocr(String data, String lang, String preferred) async =>
    (await _ocr(data.toJS, lang.toJS, preferred.toJS).toDart).toDart;
Future<String> translate(String text, String lang) async =>
    (await _translate(text.toJS, lang.toJS).toDart).toDart;
void download(String data, String name, String type) =>
    _download(data.toJS, name.toJS, type.toJS);
void pdf(String data, String name) => _pdf(data.toJS, name.toJS);

@JS('smartCancel')
external void cancelScan();
@JS('smartProgress')
external JSString _progress();
String scanProgress() => _progress().toDart;
@JS('pickDocument')
external JSPromise<JSString> _doc(JSString lang);
Future<String> document(String lang) async =>
    (await _doc(lang.toJS).toDart).toDart;
@JS('backupInput')
external JSPromise<JSString> _backupInput();
Future<String> backupInput() async => (await _backupInput().toDart).toDart;

Future<void> installUpdate(String url) async {}

@JS('smartLockSettings')
external void lockSettings();
