import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/scripted_provider.dart';

void main() {
  late ScriptedProviderFixture fixture;

  setUp(() async {
    fixture = await ScriptedProviderFixture.start(rateLimitSummary: true);
  });

  tearDown(() => fixture.stop());

  Future<int> postSummary(HttpClient client) async {
    final request = await client.postUrl(
      Uri.parse('${fixture.baseUrl}/chat/completions'),
    );
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'model': 'scripted-model',
        'messages': [
          {
            'role': 'user',
            'content': 'Summarize this span. $summaryMarker. Use exactly these keys.',
          },
        ],
      }),
    );
    final response = await request.close();
    await response.drain<void>();
    return response.statusCode;
  }

  test('a summary is refused with 429 until the rate-limit file is removed', () async {
    final client = HttpClient();
    try {
      expect(await postSummary(client), HttpStatus.tooManyRequests);
      expect(fixture.requests.single, contains('rate_limit'));

      fixture.summaryRateLimitFile.deleteSync();

      expect(await postSummary(client), HttpStatus.ok);
      expect(fixture.requests.last, contains('answered'));
    } finally {
      client.close(force: true);
    }
  });
}
