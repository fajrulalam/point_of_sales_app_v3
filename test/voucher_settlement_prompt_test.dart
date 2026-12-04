import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:point_of_sales_app_v3/Services/VoucherProgramService.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The cashier switches to another app (e.g. a bank app) to check payments and
/// the OS may reclaim the POS; coming back rebuilds Home, which calls the
/// settlement prompt again.  Each "relaunch" below is simply another call to
/// [VoucherProgramService.promptForOutstandingPrograms] with the same stored
/// preferences, which is all a cold start has in common with the first launch.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const title = 'Voucher Belum Lunas';
  final monday = DateTime(2026, 11, 23, 9);
  final tuesday = DateTime(2026, 11, 24, 9);

  List<Map<String, dynamic>> programs() => [
        {
          'id': 'p1',
          'programName': 'Program Satu',
          'totalRedeemed': 100000,
          'totalSettled': 0,
        },
      ];

  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
  });

  Future<BuildContext> pumpHost(WidgetTester tester) async {
    late BuildContext hostContext;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        hostContext = context;
        return const Scaffold();
      }),
    ));
    return hostContext;
  }

  /// Runs one "app open" and returns how many prompts appeared.  Every prompt
  /// is answered with [answer] (then [thenAnswer] on the follow-up dialog), or
  /// closed without an answer when [answer] is null.  Unexpected extra prompts
  /// are dismissed too, so a regression fails the expectation instead of
  /// leaving a dialog open that nothing will ever answer.
  Future<int> launch(
    WidgetTester tester,
    BuildContext context,
    DateTime now, {
    List<Map<String, dynamic>>? withPrograms,
    String? answer,
    String? thenAnswer,
  }) async {
    final run = VoucherProgramService.promptForOutstandingPrograms(
        context, withPrograms ?? programs(),
        now: now);
    var shown = 0;
    await tester.pumpAndSettle();
    while (find.text(title).evaluate().isNotEmpty && shown < 10) {
      shown++;
      if (answer == null) {
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
      } else {
        await tester.tap(find.text(answer));
        await tester.pumpAndSettle();
        if (thenAnswer != null) await tester.tap(find.text(thenAnswer));
      }
      await tester.pumpAndSettle();
    }
    await run;
    return shown;
  }

  testWidgets('asks again on every launch only until the first answer',
      (tester) async {
    final context = await pumpHost(tester);

    expect(await launch(tester, context, monday, answer: 'Belum'), 1);

    // Later the same day: back from the other app, even after a cold start.
    expect(await launch(tester, context, monday), 0);
    expect(await launch(tester, context, monday), 0);
  });

  testWidgets('asks again the next day', (tester) async {
    final context = await pumpHost(tester);

    expect(await launch(tester, context, monday, answer: 'Belum'), 1);
    expect(await launch(tester, context, tuesday), 1);
  });

  testWidgets('cancelling at the payment-method step also counts as answered',
      (tester) async {
    final context = await pumpHost(tester);

    expect(
        await launch(tester, context, monday,
            answer: 'Sudah Lunas', thenAnswer: 'Batal'),
        1);
    expect(await launch(tester, context, monday), 0);
  });

  testWidgets('a dialog closed without an answer is asked again',
      (tester) async {
    final context = await pumpHost(tester);

    expect(await launch(tester, context, monday), 1); // closed, no answer
    expect(await launch(tester, context, monday, answer: 'Belum'), 1);
    expect(await launch(tester, context, monday), 0);
  });

  testWidgets('answering one program does not silence another', (tester) async {
    final context = await pumpHost(tester);
    final two = [
      ...programs(),
      {
        'id': 'p2',
        'programName': 'Program Dua',
        'totalRedeemed': 50000,
        'totalSettled': 0,
      },
    ];

    // First launch asks about both; answering one must not hide the other.
    expect(
        await launch(tester, context, monday,
            withPrograms: two, answer: 'Belum'),
        2);
    expect(await launch(tester, context, monday, withPrograms: two), 0);
  });

  test('the marker is per program and per day', () async {
    expect(await VoucherProgramService.wasPromptedToday('p1', '2026-11-23'),
        isFalse);
    await VoucherProgramService.markPromptedToday('p1', '2026-11-23');
    expect(await VoucherProgramService.wasPromptedToday('p1', '2026-11-23'),
        isTrue);
    expect(await VoucherProgramService.wasPromptedToday('p1', '2026-11-24'),
        isFalse);
    expect(await VoucherProgramService.wasPromptedToday('p2', '2026-11-23'),
        isFalse);
  });
}
