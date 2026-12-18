import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/canvas_models.dart';

typedef _OpenNative = Pointer<Void> Function(Pointer<Utf8> vaultPath);
typedef _OpenDart = Pointer<Void> Function(Pointer<Utf8> vaultPath);

typedef _CloseNative = Void Function(Pointer<Void> handle);
typedef _CloseDart = void Function(Pointer<Void> handle);

typedef _InvokeNative =
    Pointer<Utf8> Function(
      Pointer<Void> handle,
      Pointer<Utf8> method,
      Pointer<Utf8> argsJson,
    );
typedef _InvokeDart =
    Pointer<Utf8> Function(
      Pointer<Void> handle,
      Pointer<Utf8> method,
      Pointer<Utf8> argsJson,
    );

typedef _RenderTypstNative =
    Int32 Function(
      Pointer<Void> handle,
      Pointer<Utf8> reqJson,
      Pointer<Pointer<Utf8>> outMetaJson,
      Pointer<Pointer<Uint8>> outPixelsPtr,
      Pointer<Size> outPixelsLen,
    );
typedef _RenderTypstDart =
    int Function(
      Pointer<Void> handle,
      Pointer<Utf8> reqJson,
      Pointer<Pointer<Utf8>> outMetaJson,
      Pointer<Pointer<Uint8>> outPixelsPtr,
      Pointer<Size> outPixelsLen,
    );

typedef _PutImageNative =
    Pointer<Utf8> Function(
      Pointer<Void> handle,
      Pointer<Uint8> bytesPtr,
      Size bytesLen,
      Pointer<Utf8> extUtf8,
    );
typedef _PutImageDart =
    Pointer<Utf8> Function(
      Pointer<Void> handle,
      Pointer<Uint8> bytesPtr,
      int bytesLen,
      Pointer<Utf8> extUtf8,
    );

typedef _FreeStrNative = Void Function(Pointer<Utf8> ptr);
typedef _FreeStrDart = void Function(Pointer<Utf8> ptr);

typedef _FreeBytesNative = Void Function(Pointer<Uint8> ptr, Size len);
typedef _FreeBytesDart = void Function(Pointer<Uint8> ptr, int len);

class PasteFfiException implements Exception {
  PasteFfiException(this.message);
  final String message;

  @override
  String toString() => 'PasteFfiException: $message';
}

/// Low-level FFI binding to the Rust Core (`libpaste_ffi.so` / `.dll` / `.dylib`).
class PasteFfiService {
  PasteFfiService._(DynamicLibrary lib, this._handle)
    : _close = lib.lookupFunction<_CloseNative, _CloseDart>(
        'paste_engine_close',
      ),
      _invokePtr = lib.lookup<NativeFunction<_InvokeNative>>(
        'paste_engine_invoke',
      ),
      _renderTypst = lib.lookupFunction<_RenderTypstNative, _RenderTypstDart>(
        'paste_engine_render_typst',
      ),
      _putImage = lib.lookupFunction<_PutImageNative, _PutImageDart>(
        'paste_engine_put_image_bytes',
      ),
      _freeStrPtr = lib.lookup<NativeFunction<_FreeStrNative>>(
        'paste_string_free',
      ),
      _freeBytes = lib.lookupFunction<_FreeBytesNative, _FreeBytesDart>(
        'paste_bytes_free',
      );

  final Pointer<Void> _handle;
  bool _disposed = false;
  int _workers = 0;

  final _CloseDart _close;
  final Pointer<NativeFunction<_InvokeNative>> _invokePtr;
  final Pointer<NativeFunction<_FreeStrNative>> _freeStrPtr;
  late final _InvokeDart _invoke = _invokePtr.asFunction();
  late final _FreeStrDart _freeStr = _freeStrPtr.asFunction();
  final _RenderTypstDart _renderTypst;
  final _PutImageDart _putImage;
  final _FreeBytesDart _freeBytes;

  static PasteFfiService open(String vaultPath, {String? libraryPath}) {
    final lib = _loadLibrary(libraryPath);
    final openFn = lib.lookupFunction<_OpenNative, _OpenDart>(
      'paste_engine_open',
    );
    final pathPtr = vaultPath.toNativeUtf8();
    try {
      final handle = openFn(pathPtr);
      if (handle == nullptr) {
        throw PasteFfiException('Failed to open Paste vault at $vaultPath');
      }
      return PasteFfiService._(lib, handle);
    } finally {
      calloc.free(pathPtr);
    }
  }

  static DynamicLibrary _loadLibrary(String? explicitPath) {
    if (explicitPath == null && Platform.isAndroid) {
      return DynamicLibrary.open('libpaste_ffi.so');
    }

    final candidates = <String>[
      ?explicitPath,
      ?Platform.environment['PASTE_FFI_LIB'],
    ];

    final libFile = Platform.isWindows
        ? 'paste_ffi.dll'
        : Platform.isMacOS
        ? 'libpaste_ffi.dylib'
        : 'libpaste_ffi.so';

    final exeDir = p.dirname(Platform.resolvedExecutable);
    candidates.addAll([
      p.join(exeDir, 'lib', libFile),
      p.join(exeDir, libFile),
      p.join(Directory.current.path, '..', 'rust', 'target', 'release', libFile),
      p.join(Directory.current.path, '..', 'rust', 'target', 'debug', libFile),
      p.join(Directory.current.path, 'rust', 'target', 'release', libFile),
      p.join(Directory.current.path, 'rust', 'target', 'debug', libFile),
      libFile,
    ]);

    Object? lastError;
    for (final candidate in candidates) {
      if (candidate != libFile && !File(candidate).existsSync()) continue;
      try {
        return DynamicLibrary.open(candidate);
      } catch (e) {
        lastError = e;
      }
    }
    throw PasteFfiException(
      'Unable to load $libFile (tried ${candidates.join(', ')}): $lastError',
    );
  }

  dynamic invoke(String method, [Map<String, dynamic>? args]) {
    if (_disposed) throw PasteFfiException('Engine already disposed');
    return _call(_handle, _invoke, _freeStr, method, args);
  }

  /// Use the same thread-safe Rust engine for blocking network calls. Keep
  /// the handle alive through the worker's final native call, even on close.
  Future<dynamic> invokeInBackground(
    String method,
    Map<String, dynamic> args,
  ) async {
    if (_disposed) throw PasteFfiException('Engine already disposed');
    final handle = _handle.address;
    final invoke = _invokePtr.address;
    final free = _freeStrPtr.address;
    _workers++;
    try {
      return await Isolate.run(
        () => _call(
          Pointer<Void>.fromAddress(handle),
          Pointer<NativeFunction<_InvokeNative>>.fromAddress(invoke)
              .asFunction(),
          Pointer<NativeFunction<_FreeStrNative>>.fromAddress(free)
              .asFunction(),
          method,
          args,
        ),
        debugName: method,
      );
    } finally {
      _workers--;
      if (_disposed && _workers == 0) _close(_handle);
    }
  }

  static dynamic _call(
    Pointer<Void> handle,
    _InvokeDart invoke,
    _FreeStrDart free,
    String method,
    Map<String, dynamic>? args,
  ) {
    final methodPtr = method.toNativeUtf8();
    final argsPtr = jsonEncode(args ?? const <String, dynamic>{})
        .toNativeUtf8();
    Pointer<Utf8> respPtr = nullptr;
    try {
      respPtr = invoke(handle, methodPtr, argsPtr);
      if (respPtr == nullptr) {
        throw PasteFfiException('Null FFI response for $method');
      }
      final raw = respPtr.toDartString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['ok'] != true) {
        throw PasteFfiException(
          (decoded['error'] as String?) ?? 'Unknown Rust error in $method',
        );
      }
      return decoded['data'];
    } finally {
      calloc.free(methodPtr);
      calloc.free(argsPtr);
      if (respPtr != nullptr) {
        free(respPtr);
      }
    }
  }

  Map<String, dynamic> putImageBytes(Uint8List bytes, {String ext = 'png'}) {
    if (_disposed) throw PasteFfiException('Engine already disposed');
    final buf = calloc<Uint8>(bytes.length);
    final extPtr = ext.toNativeUtf8();
    Pointer<Utf8> respPtr = nullptr;
    try {
      buf.asTypedList(bytes.length).setAll(0, bytes);
      respPtr = _putImage(_handle, buf, bytes.length, extPtr);
      final decoded = jsonDecode(respPtr.toDartString()) as Map<String, dynamic>;
      if (decoded['ok'] != true) {
        throw PasteFfiException(
          (decoded['error'] as String?) ?? 'putImageBytes failed',
        );
      }
      return decoded['data'] as Map<String, dynamic>;
    } finally {
      calloc.free(buf);
      calloc.free(extPtr);
      if (respPtr != nullptr) _freeStr(respPtr);
    }
  }

  /// Renders a Typst or Markdown (+MiTeX) note block offline via Rust `typst-render`,
  /// returning straight RGBA8888 pixels decoded into a Flutter GPU `ui.Image`.
  Future<TypstRenderResult> renderTypstBlock({
    required NoteFormat format,
    required String source,
    String preamble = '',
    String bibliographyBib = '',
    required double widthPt,
    required double dpiScale,
    bool darkMode = false,
  }) async {
    if (_disposed) throw PasteFfiException('Engine already disposed');

    final reqJson = jsonEncode({
      'format': format.wireValue,
      'source': source,
      'preamble': preamble,
      'bibliographyBib': bibliographyBib,
      'widthPt': widthPt,
      'dpiScale': dpiScale,
      'darkMode': darkMode,
    });

    final reqPtr = reqJson.toNativeUtf8();
    final outMetaPtr = calloc<Pointer<Utf8>>();
    final outPixelsPtr = calloc<Pointer<Uint8>>();
    final outPixelsLen = calloc<Size>();

    try {
      final rc = _renderTypst(
        _handle,
        reqPtr,
        outMetaPtr,
        outPixelsPtr,
        outPixelsLen,
      );
      final metaStr = outMetaPtr.value != nullptr
          ? outMetaPtr.value.toDartString()
          : '{}';
      final meta = jsonDecode(metaStr) as Map<String, dynamic>;
      final diagnostics = ((meta['diagnostics'] as List<dynamic>?) ?? const [])
          .map((e) => TypstDiagnostic.fromJson(e as Map<String, dynamic>))
          .toList();

      final ok = rc == 0 && meta['ok'] == true;
      final widthPx = (meta['widthPx'] as num?)?.toInt() ?? 0;
      final heightPx = (meta['heightPx'] as num?)?.toInt() ?? 0;
      final outWidthPt = (meta['widthPt'] as num?)?.toDouble() ?? widthPt;
      final outHeightPt = (meta['heightPt'] as num?)?.toDouble() ?? 0.0;
      final elapsedMs = (meta['elapsedMs'] as num?)?.toInt() ?? 0;

      ui.Image? image;
      final pxPtr = outPixelsPtr.value;
      final pxLen = outPixelsLen.value;
      if (ok && pxPtr != nullptr && pxLen > 0 && widthPx > 0 && heightPx > 0) {
        final copy = Uint8List.fromList(pxPtr.asTypedList(pxLen));
        image = await _decodeRgba(copy, widthPx, heightPx);
      }

      return TypstRenderResult(
        ok: ok,
        widthPx: widthPx,
        heightPx: heightPx,
        widthPt: outWidthPt,
        heightPt: outHeightPt,
        image: image,
        diagnostics: diagnostics,
        elapsedMs: elapsedMs,
      );
    } finally {
      calloc.free(reqPtr);
      if (outMetaPtr.value != nullptr) _freeStr(outMetaPtr.value);
      if (outPixelsPtr.value != nullptr && outPixelsLen.value > 0) {
        _freeBytes(outPixelsPtr.value, outPixelsLen.value);
      }
      calloc.free(outMetaPtr);
      calloc.free(outPixelsPtr);
      calloc.free(outPixelsLen);
    }
  }

  static Future<ui.Image> _decodeRgba(Uint8List rgba, int width, int height) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_workers == 0) _close(_handle);
  }
}
