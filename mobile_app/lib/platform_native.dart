// Native implementation uses a MethodChannel; Android/iOS platform setup is documented.
import 'package:flutter/services.dart';
import 'dart:io';
import 'dart:convert';

const bridge = MethodChannel('smart_extract/native');
String path(String k) {
  final base = Directory(
    Platform.isAndroid
        ? '${Directory.systemTemp.parent.path}/files/smartextract'
        : '${Directory.systemTemp.parent.path}/Documents/smartextract',
  );
  base.createSync(recursive: true);
  return '${base.path}/smart_extract_$k.json';
}

String read(String k) {
  try {
    return File(path(k)).readAsStringSync();
  } catch (_) {
    return '';
  }
}

bool save(String k, String v) {
  try {
    File(path(k)).writeAsStringSync(v);
    return true;
  } catch (_) {
    return false;
  }
}

Future<String> pick() async => await bridge.invokeMethod<String>('pick') ?? '';
Future<String> ocr(String data, String lang, String preferred) async =>
    await bridge.invokeMethod<String>('ocr', {
      'data': data,
      'language': lang,
      'preferred': preferred,
    }) ??
    '';
Future<String> translate(String text, String lang) async =>
    await bridge.invokeMethod<String>('translate', {
      'text': text,
      'language': lang,
    }) ??
    text;
void download(String data, String name, String type) {
  bridge.invokeMethod('download', {'data': data, 'name': name, 'type': type});
}

void pdf(String data, String name) {
  bridge.invokeMethod('pdf', {'data': jsonDecode(data), 'name': name});
}

void cancelScan() {}
String scanProgress() => "";
Future<String> document(String lang) => pick();
Future<String> backupInput() async =>
    await bridge.invokeMethod<String>('backupInput') ?? '';
Future<void> openUpdateUrl(String url) async =>
    bridge.invokeMethod<void>('openUpdateUrl', {'url': url});
void lockSettings() {}
