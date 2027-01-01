import 'dart:convert';

import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';

/// Generous provider source-picture limits for tests that are not about limits.
const ImageGenerationSourcePictureLimits testSourcePictureLimits =
    ImageGenerationSourcePictureLimits(
      mimeTypes: {'image/png', 'image/jpeg', 'image/webp'},
      maxEncodedDataUrlChars: 20 * 1024 * 1024,
    );

/// Shared no-op checkpoint store for image-generation permission fixtures.
class NoopSuspendedCheckpointStore extends SuspendedCheckpointStore {
  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {}

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async => null;

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {}

  @override
  Future<void> deleteByRequestId(String requestId) async {}
}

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
