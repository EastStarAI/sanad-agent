import 'dart:convert';

/// Synthetic Arabic/mixed Markdown document with a heading, Arabic paragraphs,
/// bullet and ordered lists, and a balanced fenced code block. All content is
/// generated for tests; no conversation text is embedded.
const String _syntheticArabicMarkdownBase64 =
    'IyDYudmG2YjYp9mGINix2KbZitiz2YoKCtmH2LDYpyDZhti1INi52LHYqNmKINiq2KzYsdmK2KjZiiDYotmF2YYg2YTYp9iu2KrYqNin2LEg2KfZhNi52LHYtiDYp9mE2KrYr9ix2YrYrNmKINmF2KrYudiv2K8g2KfZhNmD2KrZhC4g2YrYrdiq2YjZiiDYudmE2Ykg2YHZgtix2Kkg2YjYp9i22K3YqSDZiNmD2YTZhdin2Kog2YLYtdmK2LHYqSDZgdmC2LcuCgojIyDZgtin2KbZhdipINin2YTYudmG2KfYtdixCgotINin2YTYudmG2LXYsSDYp9mE2KPZiNmEINmK2K3YqtmI2Yog2LnZhNmJINmG2LUg2LnYsdio2Yog2YLYtdmK2LEg2YjZhdmB2YrYry4KLSDYp9mE2LnZhti12LEg2KfZhNir2KfZhtmKINmK2LbZitmBINiq2YHYp9i12YrZhCDYpdi22KfZgdmK2Kkg2K/ZiNmGINij2Yog2YXYrdiq2YjZiSDYrdmC2YrZgtmKLgotINin2YTYudmG2LXYsSDYp9mE2KvYp9mE2Ksg2YrYutmE2YIg2KfZhNmC2KfYptmF2Kkg2KjZh9iv2YjYoSDZiNmI2LbZiNitLgoKIyMg2YLYs9mFINin2YTZg9mI2K8KCmBgYGRhcnQKZmluYWwgdmFsdWUgPSAxOwpwcmludCh2YWx1ZSk7CmBgYAoK2YHZgtix2Kkg2K7Yqtin2YXZitipINmC2LXZitix2Kkg2KrYttmF2YYg2KfZg9iq2YXYp9mEINin2YTYqNmG2YrYqSDYp9mE2LnYsdio2YrYqSDZhdi5INmC2KfYptmF2Kkg2KPYrtix2Yk6CgoxLiDYrti32YjYqSDYo9mI2YTZiSDYqtis2LHZitio2YrYqS4KMi4g2K7Yt9mI2Kkg2KvYp9mG2YrYqSDYqtis2LHZitio2YrYqS4KCtmG2YfYp9mK2Kkg2KfZhNmG2LUg2KfZhNiq2KzYsdmK2KjZii4=';

String syntheticArabicMarkdown() =>
    utf8.decode(base64.decode(_syntheticArabicMarkdownBase64));

List<String> syntheticArabicMarkdownChunks({int chunkSize = 40}) {
  final source = syntheticArabicMarkdown();
  final chunks = <String>[];
  for (var start = 0; start < source.length; start += chunkSize) {
    final end = (start + chunkSize).clamp(0, source.length);
    chunks.add(source.substring(start, end));
  }
  return chunks;
}
