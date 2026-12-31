import 'dart:convert';

/// Clearly fake, unverified JWT-shaped tokens for image-generation tests.
///
/// The values are synthetic and never issued by any provider.
const String fakeCodexAccountId = 'acct-fake-image-0001';
const String fakeCodexResidency = 'residency-fake-image-0001';

String fakeUnverifiedJwt(Map<String, dynamic> claims) {
  String encode(Object value) => base64Url
      .encode(utf8.encode(jsonEncode(value)))
      .replaceAll('=', '');
  return '${encode({'alg': 'fake', 'typ': 'not-real'})}'
      '.${encode(claims)}.fake-signature-not-real';
}

String fakeCodexAccessToken({
  String accountId = fakeCodexAccountId,
  String? dataResidency = fakeCodexResidency,
  String? computeResidency,
  String subject = 'user-fake-image-0001',
}) {
  final auth = <String, dynamic>{};
  if (accountId.isNotEmpty) auth['chatgpt_account_id'] = accountId;
  if (dataResidency != null) auth['chatgpt_data_residency'] = dataResidency;
  if (computeResidency != null) {
    auth['chatgpt_compute_residency'] = computeResidency;
  }
  return fakeUnverifiedJwt({
    'sub': subject,
    'https://api.openai.com/auth': auth,
  });
}

/// A valid 1×1 PNG used as a generated-image fixture.
const String fakeGeneratedPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
