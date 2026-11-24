import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:point_of_sales_app_v3/Services/TestingModeService.dart';

/// The "uang yang diterima" inputs (Cash / QRIS / Online) typed into the daily
/// financial report that have not been submitted via "Rekap Harian" yet.
///
/// A `null` amount means the field is empty.
class FinancialReportDraft {
  /// Report date this draft belongs to, formatted as `yyyy-MM-dd`.
  final String date;
  final int? cash;
  final int? qris;
  final int? online;

  const FinancialReportDraft({
    required this.date,
    this.cash,
    this.qris,
    this.online,
  });

  Map<String, dynamic> toMap() => {
        'date': date,
        'cash': cash,
        'qris': qris,
        'online': online,
      };

  factory FinancialReportDraft.fromMap(Map<String, dynamic> map) {
    int? asInt(dynamic v) => v is num ? v.toInt() : null;
    return FinancialReportDraft(
      date: map['date']?.toString() ?? '',
      cash: asInt(map['cash']),
      qris: asInt(map['qris']),
      online: asInt(map['online']),
    );
  }
}

/// Persists the in-progress daily financial report inputs to local storage so
/// they survive the bottom sheet being closed (or the app being restarted)
/// before "Rekap Harian" is tapped.
///
/// The draft is kept out of Firestore on purpose: `DailyFinancialReport`
/// `actual*` fields are diffed against the submitted values to build the
/// monthly/yearly increments, so writing unsubmitted values there would break
/// those totals.
class FinancialReportDraftService {
  static String _storageKey() => Col.testingMode.value
      ? 'testing_financial_report_draft'
      : 'financial_report_draft';

  /// Overwrites the stored draft for [date].
  static Future<void> save({
    required String date,
    int? cash,
    int? qris,
    int? online,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final draft = FinancialReportDraft(
        date: date,
        cash: cash,
        qris: qris,
        online: online,
      );
      await prefs.setString(_storageKey(), jsonEncode(draft.toMap()));
    } catch (e) {
      debugPrint('[FinancialReportDraftService] Failed to save draft: $e');
    }
  }

  /// Returns the stored draft only if it belongs to [date]. A draft left over
  /// from another day is discarded.
  static Future<FinancialReportDraft?> load(String date) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey());
      if (raw == null || raw.isEmpty) return null;

      final draft = FinancialReportDraft.fromMap(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
      if (draft.date != date) {
        await clear();
        return null;
      }
      return draft;
    } catch (e) {
      debugPrint('[FinancialReportDraftService] Failed to load draft: $e');
      return null;
    }
  }

  /// Removes the stored draft, e.g. once the report has been submitted.
  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_storageKey());
    } catch (e) {
      debugPrint('[FinancialReportDraftService] Failed to clear draft: $e');
    }
  }
}
