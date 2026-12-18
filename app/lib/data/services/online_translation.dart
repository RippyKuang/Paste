import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../domain/models/translation.dart';

/// The web endpoint is independent of the user's Google Drive account. Pass
/// only the selected text in the HTTPS request body and never in a URL.
Future<TranslationResult> translateOnline(
  String text,
  Future<void> cancel,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  unawaited(cancel.then((_) => client.close(force: true)));
  try {
    return await _request(client, text).timeout(const Duration(seconds: 12));
  } on TimeoutException {
    throw const TranslationException('翻译超时，请稍后重试');
  } on TranslationException {
    rethrow;
  } catch (_) {
    throw const TranslationException('暂时无法连接 Google 翻译');
  } finally {
    client.close(force: true);
  }
}

Future<TranslationResult> _request(HttpClient client, String text) async {
  final url = Uri.https('translate.googleapis.com', '/translate_a/single', {
    'client': 'gtx',
    'sl': 'auto',
    'tl': 'zh-CN',
    'dt': ['t', 'bd', 'rm'],
  });
  final request = await client.postUrl(url);
  request.followRedirects = false;
  request.headers.contentType = ContentType(
    'application',
    'x-www-form-urlencoded',
    charset: 'utf-8',
  );
  final bytes = utf8.encode('q=${Uri.encodeQueryComponent(text)}');
  request.contentLength = bytes.length;
  request.add(bytes);
  final response = await request.close();
  if (response.statusCode == 429) {
    throw const TranslationException('翻译请求频繁，请稍后重试');
  }
  if (response.statusCode != 200) {
    throw const TranslationException('Google 翻译暂时不可用');
  }
  return parseTranslation(await response.transform(utf8.decoder).join(), text);
}

TranslationResult parseTranslation(String body, String source) {
  const invalid = TranslationException('未收到有效译文');
  final data = jsonDecode(body);
  if (data is! List || data.firstOrNull is! List) throw invalid;
  final translation = StringBuffer();
  String? phonetic;
  for (final part in (data.first as List).whereType<List>()) {
    if (part.firstOrNull is String) {
      translation.write(part.first);
    } else if (part.elementAtOrNull(3) case final String value) {
      phonetic = value;
    }
  }
  final result = translation.toString().trim();
  if (result.isEmpty) throw invalid;
  final word = RegExp(r"^[A-Za-z]+(?:[-'’][A-Za-z]+)*$").hasMatch(source);
  final senses = <String>[];
  if (data.elementAtOrNull(1) case final List entries when word) {
    for (final entry in entries.whereType<List>()) {
      final meanings = entry.elementAtOrNull(1);
      if (meanings is! List || meanings.isEmpty) continue;
      final label = switch (entry.first) {
        'noun' => 'n.',
        'verb' => 'v.',
        'adjective' => 'adj.',
        'adverb' => 'adv.',
        'preposition' => 'prep.',
        _ => entry.first,
      };
      senses.add('$label ${meanings.whereType<String>().take(6).join('；')}');
    }
  }
  return TranslationResult(
    senses.isEmpty ? result : senses.join('\n'),
    word: word ? source : null,
    phonetic: phonetic,
  );
}
