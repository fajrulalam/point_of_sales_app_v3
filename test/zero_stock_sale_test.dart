import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart'
    show DocumentReference, DocumentSnapshot, SetOptions, Transaction;
// These FlutterFire test interfaces let inventory run without a real network.
// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:point_of_sales_app_v3/Classes/Inventory.dart';
import 'package:point_of_sales_app_v3/Classes/Menu.dart';
import 'package:point_of_sales_app_v3/Controllers/HomeController.dart';
import 'package:point_of_sales_app_v3/Services/InventoryService.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Feeds one inventory document to the basket's live stock listener.
class _Firestore extends FirebaseFirestorePlatform {
  final inventorySnapshots =
      StreamController<QuerySnapshotPlatform>.broadcast();

  void sendInventory({required String id, required int stock}) {
    inventorySnapshots.add(QuerySnapshotPlatform(
      [
        DocumentSnapshotPlatform(
          this,
          'Canteens/canteen375/Inventory/$id',
          {'name': id, 'stock': stock, 'unit': 'pcs', 'isPerishable': false},
          PigeonSnapshotMetadata(hasPendingWrites: false, isFromCache: false),
        ),
      ],
      [],
      SnapshotMetadataPlatform(false, false),
    ));
  }

  @override
  FirebaseFirestorePlatform delegateFor({
    required FirebaseApp app,
    required String databaseId,
  }) =>
      this;

  @override
  CollectionReferencePlatform collection(String collectionPath) =>
      _Collection(this, collectionPath);

  @override
  DocumentReferencePlatform doc(String documentPath) =>
      _Document(this, documentPath);
}

class _Collection extends CollectionReferencePlatform {
  _Collection(this.client, String path) : super(client, path);

  final _Firestore client;

  @override
  DocumentReferencePlatform doc([String? id]) => client.doc('$path/$id');

  @override
  Future<QuerySnapshotPlatform> get([GetOptions options = const GetOptions()]) =>
      Future.value(
          QuerySnapshotPlatform([], [], SnapshotMetadataPlatform(false, false)));

  @override
  Map<String, dynamic> get parameters => {'orderBy': const <List<dynamic>>[]};

  @override
  QueryPlatform orderBy(Iterable<List<dynamic>> orders) => this;

  @override
  Stream<QuerySnapshotPlatform> snapshots({
    bool includeMetadataChanges = false,
    ServerTimestampBehavior serverTimestampBehavior =
        ServerTimestampBehavior.none,
    ListenSource source = ListenSource.defaultSource,
  }) {
    if (path != 'Canteens/canteen375/Inventory') return const Stream.empty();
    return client.inventorySnapshots.stream;
  }
}

class _Document extends DocumentReferencePlatform {
  _Document(super.firestore, super.path);

  @override
  Stream<DocumentSnapshotPlatform> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) =>
      const Stream.empty();
}

class _Snapshot<T> extends Fake implements DocumentSnapshot<T> {
  _Snapshot(this._data);

  final Map<String, dynamic>? _data;

  @override
  bool get exists => _data != null;

  @override
  T? data() => _data as T?;
}

/// Records the writes a sale or restock would queue, reading stock from [stockById].
class _RecordingTransaction extends Fake implements Transaction {
  _RecordingTransaction(this.stockById);

  final Map<String, int> stockById;
  final updates = <String, Map<String, dynamic>>{};
  final sets = <String, Map<String, dynamic>>{};

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
      DocumentReference<T> documentReference) async {
    final stock = stockById[documentReference.id];
    return _Snapshot<T>(stock == null
        ? null
        : {
            'name': documentReference.id,
            'stock': stock,
            'unit': 'pcs',
            'isPerishable': false,
          });
  }

  @override
  Transaction update(
    DocumentReference documentReference,
    Map<String, dynamic> data,
  ) {
    updates[documentReference.id] = data;
    return this;
  }

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) {
    sets[documentReference.id] = data as Map<String, dynamic>;
    return this;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();

  final firestore = _Firestore();

  setUpAll(() async {
    FirebaseFirestorePlatform.instance = firestore;
    await Firebase.initializeApp();
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('a menu item with 0 stock still goes into the basket, with a warning',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = HomeController();
    final messages = <String>[];
    final errors = <String>[];
    controller.onShowMessage = (message, {isError = false}) {
      (isError ? errors : messages).add(message);
    };
    controller.getMenu();
    addTearDown(controller.dispose);

    final risol = MenuObject(
      id: 'risol',
      namaMenu: 'Risol',
      harga: 5000,
      isMakanan: true,
      imagePath: 'tidak ada',
      ingredients: [
        MenuIngredient(
          inventoryItemId: 'risol',
          inventoryItemName: 'Risol',
          quantityNeeded: 1,
        ),
      ],
    );
    controller.menuObjectList = [risol];
    firestore.sendInventory(id: 'risol', stock: 0);
    await tester.pump();

    controller.addToOrder(risol, false);

    expect(errors, isEmpty, reason: 'A shortage must not block the tap.');
    expect(controller.pesananList.single.totalQuantity, 1);
    expect(messages.single, contains('Stok kurang'));
    expect(messages.single, contains('stok: 0'));

    // Let the basket's debounced publish and draft save finish.
    await tester.pump(const Duration(milliseconds: 300));
  });

  test('the sale step for a 0-stock item writes 0 and does not throw', () async {
    final transaction = _RecordingTransaction({'risol': 0});
    final preparation = await InventoryService().prepareStockDeltasInTransaction(
      transaction,
      const [
        StockDelta(
          inventoryItemId: 'risol',
          inventoryItemName: 'Risol',
          stockChange: -2,
          stockUsedChange: 2,
        ),
      ],
      businessDate: '2026-12-04',
      sourceType: 'order',
      sourceId: 'test-order',
    );
    InventoryService().queuePreparedStockDeltas(transaction, preparation);

    expect(preparation.auditFlags.map((flag) => flag.code), ['stock_shortage']);
    expect(transaction.updates['risol']!['stock'], 0);
    expect(transaction.sets.values.single, containsPair('inventoryItemId', 'risol'));
    expect(transaction.sets.values.single, contains('stockUsed'),
        reason: 'The sale is still logged with its full quantity.');
  });

  test('a restock after a 0-stock sale writes the restocked amount', () async {
    final transaction = _RecordingTransaction({'risol': 0});
    final preparation = await InventoryService().prepareStockDeltasInTransaction(
      transaction,
      const [
        StockDelta(
          inventoryItemId: 'risol',
          inventoryItemName: 'Risol',
          stockChange: 5,
          stockAddedChange: 5,
        ),
      ],
      businessDate: '2026-12-04',
    );
    InventoryService().queuePreparedStockDeltas(transaction, preparation);

    expect(preparation.auditFlags, isEmpty);
    expect(transaction.updates['risol']!['stock'], 5);
  });
}
