enum TranslationMode { automatic, offline, disabled }

class TranslationResult {
  const TranslationResult(
    this.text, {
    this.word,
    this.phonetic,
    this.offline = false,
  });

  final String text;
  final String? word;
  final String? phonetic;
  final bool offline;
}

class TranslationException implements Exception {
  const TranslationException(this.message, {this.retryable = true});
  final String message;
  final bool retryable;
}
