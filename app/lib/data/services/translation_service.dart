import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../domain/models/pdf_text.dart';
import '../../domain/models/translation.dart';
import 'online_translation.dart';

typedef OnlineTranslator = Future<TranslationResult> Function(
  String query,
  Future<void> cancel,
);

/// One per application. Only the mode is persisted, outside the synced vault.
class TranslationService extends ValueNotifier<TranslationMode> {
  TranslationService({
    TranslationMode mode = TranslationMode.automatic,
    this._online = translateOnline,
    this._preferences,
  }) : super(mode);

  final OnlineTranslator _online;
  final File? _preferences;
  final _cache = <String, TranslationResult>{};
  late final _dictionary = rootBundle.load('assets/dictionary/en-zh.bin');

  static TranslationService open(File file) {
    TranslationMode mode = TranslationMode.automatic;
    try {
      if (file.existsSync()) {
        final name = file.readAsStringSync().trim();
        mode =
            TranslationMode.values.where((m) => m.name == name).firstOrNull ??
            TranslationMode.offline;
      }
    } on FileSystemException {
      mode = TranslationMode.offline;
    }
    return TranslationService(mode: mode, preferences: file);
  }

  void setMode(TranslationMode mode) {
    if (mode == value) return;
    _cache.clear();
    value = mode;
    _preferences?.writeAsStringSync(mode.name);
  }

  Future<TranslationResult> translate(String raw, Future<void> cancel) async {
    final text = normalizePdfText(raw);
    const disabled = TranslationException('已关闭划词翻译', retryable: false);
    if (value == TranslationMode.disabled || text.isEmpty) throw disabled;
    final cached = _cache[text];
    if (cached != null) return cached;

    final word = text
        .toLowerCase()
        .replaceAll('’', "'")
        .replaceAll(RegExp('[‐‑]'), '-');
    final isWord = RegExp(r"^[a-z]+(?:[-'][a-z]+)*$").hasMatch(word);
    if (isWord) {
      final entry = _lookup(await _dictionary, word);
      if (entry != null) return entry;
    }
    if (value == TranslationMode.disabled) throw disabled;
    if (value == TranslationMode.offline) {
      throw TranslationException(
        isWord ? '离线词典未收录此词' : '仅离线模式支持查询英文单词',
        retryable: false,
      );
    }
    if (text.length > 5000) {
      throw const TranslationException('选文超过 5000 个字符，请分段选择', retryable: false);
    }
    final result = await _online(text, cancel);
    if (value == TranslationMode.automatic) {
      if (_cache.length >= 64) _cache.remove(_cache.keys.first);
      _cache[text] = result;
    }
    return result;
  }

  // scripts/build_dictionary.py writes a small offset table followed by
  // independently gzipped TSV blocks. Decode only the requested prefix.
  TranslationResult? _lookup(ByteData data, String word, {bool follow = true}) {
    final letter = word.length > 1 ? word.codeUnitAt(1) - 96 : 0;
    final index =
        (word.codeUnitAt(0) - 97) * 27 +
        (letter >= 1 && letter <= 26 ? letter : 0);
    final start = data.getUint32(index * 4, Endian.little);
    final end = data.getUint32(index * 4 + 4, Endian.little);
    if (end == start) return null;
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes + start,
      end - start,
    );
    final block = utf8.decode(gzip.decode(bytes));
    final prefix = '$word\t';
    final offset = block.startsWith(prefix)
        ? 0
        : block.indexOf('\n$prefix') + 1;
    if (offset == 0 && !block.startsWith(prefix)) return null;
    final parts = block
        .substring(offset, block.indexOf('\n', offset))
        .split('\t');
    if (parts[2].isEmpty) {
      return follow ? _lookup(data, parts[1], follow: false) : null;
    }
    final phonetic = parts[1]
        .replaceAll("'", 'ˈ')
        .replaceAll(':', 'ː')
        .replaceAll('.', 'ˌ');
    return TranslationResult(
      parts[2].replaceAll(r'\n', '\n'),
      word: word,
      phonetic: phonetic.isEmpty ? null : phonetic,
      offline: true,
    );
  }
}
