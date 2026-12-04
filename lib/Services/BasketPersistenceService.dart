import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:point_of_sales_app_v3/Classes/Pesanan.dart';
import 'package:point_of_sales_app_v3/Services/TestingModeService.dart';

/// Encapsulates the entire in-progress checkout session state.
class BasketDraft {
  final List<PesananObject> items;
  final bool isTakeAway;
  final String customerName;
  final String uangYangDiterima;
  final String? selectedMemberId;
  final bool isEditMode;
  final String? editDocumentId;
  final Map<String, dynamic>? editOriginalData;
  final bool isSelfOrderMode;
  final Map<String, dynamic>? currentSelfOrder;
  final DateTime savedAt;

  BasketDraft({
    required this.items,
    this.isTakeAway = false,
    this.customerName = '',
    this.uangYangDiterima = '',
    this.selectedMemberId,
    this.isEditMode = false,
    this.editDocumentId,
    this.editOriginalData,
    this.isSelfOrderMode = false,
    this.currentSelfOrder,
    required this.savedAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'items': items.map((i) => i.toMap()).toList(),
      'isTakeAway': isTakeAway,
      'customerName': customerName,
      'uangYangDiterima': uangYangDiterima,
      'selectedMemberId': selectedMemberId,
      'isEditMode': isEditMode,
      'editDocumentId': editDocumentId,
      'editOriginalData': editOriginalData,
      'isSelfOrderMode': isSelfOrderMode,
      'currentSelfOrder': currentSelfOrder,
      'savedAt': savedAt.toIso8601String(),
    };
  }

  factory BasketDraft.fromMap(Map<String, dynamic> map) {
    return BasketDraft(
      items: (map['items'] as List<dynamic>? ?? [])
          .map(
              (i) => PesananObject.fromMap(Map<String, dynamic>.from(i as Map)))
          .toList(),
      isTakeAway: map['isTakeAway'] == true,
      customerName: map['customerName']?.toString() ?? '',
      uangYangDiterima: map['uangYangDiterima']?.toString() ?? '',
      selectedMemberId: map['selectedMemberId']?.toString(),
      isEditMode: map['isEditMode'] == true,
      editDocumentId: map['editDocumentId']?.toString(),
      editOriginalData: map['editOriginalData'] != null
          ? Map<String, dynamic>.from(map['editOriginalData'] as Map)
          : null,
      isSelfOrderMode: map['isSelfOrderMode'] == true,
      currentSelfOrder: map['currentSelfOrder'] != null
          ? Map<String, dynamic>.from(map['currentSelfOrder'] as Map)
          : null,
      savedAt: map['savedAt'] != null
          ? DateTime.tryParse(map['savedAt'].toString()) ?? DateTime.now()
          : DateTime.now(),
    );
  }
}

/// Manages persisting and recovering in-progress basket drafts from local storage.
class BasketPersistenceService {
  static const int maxDraftAgeHours = 12;
  static const _saveDelay = Duration(milliseconds: 250);
  static final _pendingSaves =
      <String, ({Timer timer, BasketDraft Function() build})>{};
  static Future<void> _writes = Future.value();

  static String _storageKey([bool? testingMode]) {
    return (testingMode ?? Col.testingMode.value)
        ? 'testing_pos_basket_draft'
        : 'pos_basket_draft';
  }

  static void scheduleDraft(
    BasketDraft Function() build, {
    required bool testingMode,
  }) {
    final key = _storageKey(testingMode);
    _cancelPendingSave(key);
    _pendingSaves[key] = (
      timer: Timer(_saveDelay, () => unawaited(_flush(key))),
      build: build,
    );
  }

  static Future<void> flushDraft({required bool testingMode}) =>
      _flush(_storageKey(testingMode));

  static Future<void> _flush(String key) async {
    final save = _pendingSaves.remove(key);
    if (save == null) return;
    save.timer.cancel();
    await _writeDraft(key, save.build());
  }

  static void _cancelPendingSave(String key) {
    _pendingSaves.remove(key)?.timer.cancel();
  }

  /// Persist the given basket draft to local storage.
  static Future<void> saveDraft(BasketDraft draft) {
    final key = _storageKey();
    _cancelPendingSave(key);
    return _writeDraft(key, draft);
  }

  static Future<void> _writeDraft(String key, BasketDraft? draft) async {
    try {
      final value = draft == null ||
              (draft.items.isEmpty &&
                  !draft.isEditMode &&
                  !draft.isSelfOrderMode)
          ? null
          : jsonEncode(draft.toMap(), toEncodable: _encodeDraftValue);
      _writes = _writes.then((_) async {
        try {
          final prefs = await SharedPreferences.getInstance();
          if (value != null) {
            await prefs.setString(key, value);
          } else if (prefs.containsKey(key)) {
            await prefs.remove(key);
          }
        } catch (e) {
          print(
              '⚠️ [BasketPersistenceService] Failed to persist basket draft: $e');
        }
      });
      await _writes;
    } catch (e) {
      print('⚠️ [BasketPersistenceService] Failed to encode basket draft: $e');
    }
  }

  static Object? _encodeDraftValue(Object? value) {
    if (value is Timestamp) {
      return {
        '__basketTimestamp': [value.seconds, value.nanoseconds]
      };
    }
    return (value as dynamic).toJson();
  }

  static Object? _decodeDraftValue(Object? key, Object? value) {
    if (value is Map && value.length == 1) {
      final timestamp = value['__basketTimestamp'];
      if (timestamp is List &&
          timestamp.length == 2 &&
          timestamp[0] is int &&
          timestamp[1] is int) {
        return Timestamp(timestamp[0] as int, timestamp[1] as int);
      }
    }
    return value;
  }

  /// Recover any previously stored draft. Returns null if no draft exists
  /// or if the draft has exceeded the maximum expiration duration (12 hours).
  static Future<BasketDraft?> loadDraft() async {
    final key = _storageKey();
    try {
      await _writes;
      final prefs = await SharedPreferences.getInstance();
      final jsonString = prefs.getString(key);
      if (jsonString == null || jsonString.isEmpty) {
        return null;
      }

      final Map<String, dynamic> decoded =
          jsonDecode(jsonString, reviver: _decodeDraftValue);
      final draft = BasketDraft.fromMap(decoded);

      // Verify expiration
      final ageInHours = DateTime.now().difference(draft.savedAt).inHours;
      if (ageInHours >= maxDraftAgeHours) {
        print(
            '🕒 [BasketPersistenceService] Expired draft ($ageInHours hours old) discarded.');
        await _writeDraft(key, null);
        return null;
      }

      return draft;
    } catch (e) {
      print('⚠️ [BasketPersistenceService] Failed to load basket draft: $e');
      return null;
    }
  }

  /// Clear the persisted basket draft upon order completion or deliberate cancellation.
  static Future<void> clearDraft({bool? testingMode}) {
    final key = _storageKey(testingMode);
    _cancelPendingSave(key);
    return _writeDraft(key, null);
  }
}
