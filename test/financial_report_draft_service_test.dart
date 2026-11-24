import 'package:flutter_test/flutter_test.dart';
import 'package:point_of_sales_app_v3/Services/FinancialReportDraftService.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('returns null when nothing was saved', () async {
    expect(await FinancialReportDraftService.load('2026-11-24'), isNull);
  });

  test('restores saved amounts for the same day', () async {
    await FinancialReportDraftService.save(
      date: '2026-11-24',
      cash: 150000,
      qris: 0,
      online: null,
    );

    final draft = await FinancialReportDraftService.load('2026-11-24');
    expect(draft, isNotNull);
    expect(draft!.cash, 150000);
    expect(draft.qris, 0); // 0 is a real value, not "empty"
    expect(draft.online, isNull); // empty field stays empty
  });

  test('later saves overwrite earlier ones', () async {
    await FinancialReportDraftService.save(date: '2026-11-24', cash: 1);
    await FinancialReportDraftService.save(
        date: '2026-11-24', cash: 12, qris: 5);

    final draft = await FinancialReportDraftService.load('2026-11-24');
    expect(draft!.cash, 12);
    expect(draft.qris, 5);
  });

  test('discards a draft that belongs to another day', () async {
    await FinancialReportDraftService.save(date: '2026-11-23', cash: 99);

    expect(await FinancialReportDraftService.load('2026-11-24'), isNull);
    // The stale draft is removed, not just ignored.
    expect(await FinancialReportDraftService.load('2026-11-23'), isNull);
  });

  test('clear removes the draft', () async {
    await FinancialReportDraftService.save(date: '2026-11-24', cash: 10);
    await FinancialReportDraftService.clear();

    expect(await FinancialReportDraftService.load('2026-11-24'), isNull);
  });
}
