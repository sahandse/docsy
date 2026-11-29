import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _InspectNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _Inspect = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _Free = void Function(Pointer<Utf8>);

/// Owns the native ABI boundary. No native pointer escapes a worker isolate.
class NativeOffice {
  static DynamicLibrary _load() {
    final override = Platform.environment['DOCSY_OFFICE_LIBRARY'];
    if (override != null) return DynamicLibrary.open(override);
    if (Platform.isAndroid || Platform.isLinux) {
      return DynamicLibrary.open('libdocsy_office_bridge.so');
    }
    throw UnsupportedError('Office engine is unavailable on this platform');
  }

  static Future<Map<String, dynamic>> inspectWord(String path) =>
      Isolate.run(() => inspectWordSync(path));

  static Future<Map<String, dynamic>> request(Map<String, dynamic> request) =>
      Isolate.run(() => _invoke(jsonEncode(request), 'docsy_office_request'));

  static Map<String, dynamic> inspectWordSync(String path) =>
      _invoke(path, 'docsy_word_inspect');

  static Map<String, dynamic> _invoke(String path, String symbol) {
    if (path.contains('\u0000')) throw ArgumentError('Invalid document path');
    final library = _load();
    final abi = library.lookupFunction<Uint32 Function(), int Function()>(
      'docsy_office_abi_version',
    );
    if (abi() != 1) throw StateError('Incompatible Office engine');
    final inspect = library.lookupFunction<_InspectNative, _Inspect>(symbol);
    final release = library.lookupFunction<_FreeNative, _Free>(
      'docsy_office_free',
    );
    final input = path.toNativeUtf8();
    Pointer<Utf8> output = nullptr;
    try {
      output = inspect(input);
      if (output == nullptr) {
        throw StateError('Office engine returned no result');
      }
      final response =
          jsonDecode(output.toDartString()) as Map<String, dynamic>;
      if (response['ok'] != true) {
        throw FormatException(response['error'] as String? ?? 'Office error');
      }
      return response['data'] as Map<String, dynamic>;
    } finally {
      if (output != nullptr) release(output);
      malloc.free(input);
    }
  }
}
