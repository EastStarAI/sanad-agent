import 'dart:convert';

/// A provider answer that could not be decoded.
///
/// Wraps the [FormatException] raised while reading provider bytes so runtime
/// recovery can tell it from an exception raised by our own code. [toString]
/// keeps the provider's text, so the existing classification and retry apply
/// exactly as before: an HTTP 200 HTML page, a truncated body or a broken SSE
/// line is still a provider failure, never a local one.
class ProviderPayloadDecodeException implements Exception {
  final FormatException cause;

  const ProviderPayloadDecodeException(this.cause);

  @override
  String toString() => cause.toString();
}

/// Decodes one provider payload, marking a failure as provider-origin.
dynamic decodeProviderPayload(String text) {
  try {
    return jsonDecode(text);
  } on FormatException catch (error) {
    throw ProviderPayloadDecodeException(error);
  }
}
