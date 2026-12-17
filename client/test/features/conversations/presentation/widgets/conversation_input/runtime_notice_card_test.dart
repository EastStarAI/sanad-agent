import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  Widget host(RuntimeNotice notice) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Builder(
        builder: (context) => RuntimeNoticeCard(
          notice: notice,
          borderColor: const Color(0xFF888888),
          inputBgColor: const Color(0xFFFFFFFF),
          dimTextColor: const Color(0xFF555555),
        ),
      ),
    ),
  );

  RuntimeNotice usageWindowNotice({
    required String status,
    DateTime? resumeAt,
  }) => RuntimeNotice(
    sessionId: 'session-1',
    status: status,
    reason: 'rate_limit',
    title: 'Usage limit reached',
    message: 'The ChatGPT usage limit is reached.',
    resumeAt: resumeAt,
    waitKind: RuntimeNotice.usageResetWaitKind,
  );

  /// Expected `HH:mm` in the display timezone, matching the card's formatter.
  String expectedTime(DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final sameDay =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    return sameDay ? '$hh:$mm' : '${local.day}/${local.month} $hh:$mm';
  }

  testWidgets('a waiting usage window shows the absolute reset time', (
    tester,
  ) async {
    final resetAt = DateTime.now().add(const Duration(hours: 5));
    await tester.pumpWidget(
      host(usageWindowNotice(status: 'waiting', resumeAt: resetAt)),
    );
    await tester.pump();

    expect(
      find.textContaining('Retry scheduled for ${expectedTime(resetAt)}'),
      findsOneWidget,
    );
    expect(find.textContaining('Continuing automatically'), findsNothing);
  });

  testWidgets('a blocked usage window says the limit resets at that time', (
    tester,
  ) async {
    final resetAt = DateTime.now().add(const Duration(hours: 5));
    await tester.pumpWidget(
      host(usageWindowNotice(status: 'blocked', resumeAt: resetAt)),
    );
    await tester.pump();

    expect(
      find.textContaining('Limit resets at ${expectedTime(resetAt)}'),
      findsOneWidget,
    );
    expect(find.textContaining('Continuing automatically'), findsNothing);
  });

  testWidgets('a rejected reset renders no fabricated deadline', (tester) async {
    await tester.pumpWidget(host(usageWindowNotice(status: 'blocked')));
    await tester.pump();

    expect(find.textContaining('Limit resets at'), findsNothing);
    expect(find.textContaining('Retry scheduled for'), findsNothing);
  });

  testWidgets('an ordinary retry wait keeps its continuing countdown', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'rate_limit',
          title: 'Too many requests',
          message: 'Wait or switch provider.',
          resumeAt: DateTime.now().add(const Duration(seconds: 45)),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Continuing automatically in'), findsOneWidget);
    expect(find.textContaining('Retry scheduled for'), findsNothing);
  });
}
