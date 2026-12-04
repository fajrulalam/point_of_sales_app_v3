import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart'
    show DocumentReference, DocumentSnapshot, Transaction;
// These FlutterFire test interfaces let inventory stall without a real network.
// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:point_of_sales_app_v3/Classes/Inventory.dart';
import 'package:point_of_sales_app_v3/Classes/Menu.dart';
import 'package:point_of_sales_app_v3/Classes/OptionGroup.dart';
import 'package:point_of_sales_app_v3/Classes/Pesanan.dart';
import 'package:point_of_sales_app_v3/Controllers/HomeController.dart';
import 'package:point_of_sales_app_v3/Services/InventoryService.dart';
import 'package:point_of_sales_app_v3/Widgets/MenuGridWidget.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Firestore extends FirebaseFirestorePlatform {
  final stalledInventory = Completer<QuerySnapshotPlatform>();
  final inventorySnapshots =
      StreamController<QuerySnapshotPlatform>.broadcast();
  int inventoryReads = 0;
  int inventoryListeners = 0;

  void sendInventory({int? stock, required bool fromCache}) {
    inventorySnapshots.add(QuerySnapshotPlatform(
      [
        if (stock != null)
          DocumentSnapshotPlatform(
            this,
            'Canteens/canteen375/Inventory/ingredient',
            {'name': 'Ingredient', 'stock': stock},
            PigeonSnapshotMetadata(
              hasPendingWrites: false,
              isFromCache: fromCache,
            ),
          ),
      ],
      [],
      SnapshotMetadataPlatform(false, fromCache),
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
  Future<QuerySnapshotPlatform> get([GetOptions options = const GetOptions()]) {
    expect(path, 'Canteens/canteen375/Inventory');
    client.inventoryReads++;
    return client.stalledInventory.future;
  }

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
    client.inventoryListeners++;
    return client.inventorySnapshots.stream;
  }
}

class _Document extends DocumentReferencePlatform {
  _Document(super.firestore, super.path);

  @override
  Future<DocumentSnapshotPlatform> get(
      [GetOptions options = const GetOptions()]) async {
    return DocumentSnapshotPlatform(
      firestore,
      path,
      {'name': 'Ingredient', 'stock': 10},
      PigeonSnapshotMetadata(hasPendingWrites: false, isFromCache: false),
    );
  }

  @override
  Stream<DocumentSnapshotPlatform> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) =>
      const Stream.empty();
}

class _DelayedStockTransaction extends Fake implements Transaction {
  final startedReads = <String>[];
  final releaseReads = Completer<void>();

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
      DocumentReference<T> reference) async {
    startedReads.add(reference.id);
    await releaseReads.future;
    return reference.get();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  final firestore = _Firestore();

  setUpAll(() async {
    await Firebase.initializeApp();
    FirebaseFirestorePlatform.instance = firestore;
    GoogleFonts.config.allowRuntimeFetching = false;
  });
  tearDownAll(firestore.inventorySnapshots.close);

  testWidgets('stock-linked menu taps do not wait for an inventory read',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = HomeController();
    var menuRebuilds = 0;
    var basketUpdates = 0;
    controller.addListener(() => menuRebuilds++);
    controller.basketChanges.addListener(() => basketUpdates++);
    final warnings = <String>[];
    controller.onShowMessage = (message, {isError = false}) {
      warnings.add(message);
    };
    controller.getMenu();
    addTearDown(controller.dispose);
    final linkedMenu = MenuObject(
      id: 'linked',
      namaMenu: 'Stock-linked menu',
      harga: 10000,
      isMakanan: true,
      imagePath: 'tidak ada',
      ingredients: [
        MenuIngredient(
          inventoryItemId: 'ingredient',
          inventoryItemName: 'Ingredient',
          quantityNeeded: 1,
        ),
      ],
    );
    final plainMenu = MenuObject(
      id: 'plain',
      namaMenu: 'Plain menu',
      harga: 10000,
      isMakanan: true,
      imagePath: 'tidak ada',
    );
    controller.menuObjectList = [linkedMenu, plainMenu];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => MenuGridWidget(
            menuObjectList: controller.menuObjectList,
            onMenuTap: (menu) => controller.addToOrder(menu, false),
          ),
        ),
      ),
    ));
    await tester.pump();

    expect(find.text(plainMenu.namaMenu), findsOneWidget);
    expect(find.text(linkedMenu.namaMenu), findsOneWidget,
        reason: 'The stock-linked card must be tappable before stock loads.');
    expect(find.text('—'), findsOneWidget);
    await tester.tap(find.text(linkedMenu.namaMenu));
    await tester.tap(find.text(linkedMenu.namaMenu));
    await tester.pump();
    expect(controller.pesananList.single.totalQuantity, 2);
    expect(menuRebuilds, 0);
    expect(basketUpdates, 2);
    expect(warnings, isEmpty);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('pos_basket_draft'), isNull,
        reason: 'A burst should not write a draft before its debounce period.');

    firestore.sendInventory(fromCache: true);
    await tester.pump();
    expect(find.text('—'), findsOneWidget);

    firestore.sendInventory(stock: 3, fromCache: false);
    await tester.pump();
    expect(find.text('3'), findsOneWidget);
    expect(find.text('—'), findsNothing);

    firestore.sendInventory(stock: 3, fromCache: true);
    await tester.pump();
    controller.incrementTakeAway(0);
    expect(warnings, isEmpty);
    controller.incrementDineIn(0);
    expect(controller.pesananList.single.dineInQuantity, 3);
    expect(controller.pesananList.single.takeAwayQuantity, 1);
    expect(warnings.single, contains('Stok kurang'));

    warnings.clear();
    controller.optionGroups = [
      OptionGroup(id: 'extras', name: 'Extras', options: [
        OptionItem(
          id: 'extra-ingredient',
          name: 'Extra ingredient',
          ingredients: linkedMenu.ingredients,
        ),
      ]),
    ];
    final extraIngredient = SelectedOption(
      groupId: 'extras',
      groupName: 'Extras',
      optionId: 'extra-ingredient',
      optionName: 'Extra ingredient',
    );
    controller.addToOrder(plainMenu, false,
        options: [extraIngredient], quantity: 4);
    expect(controller.pesananList.last.totalQuantity, 4);
    expect(warnings.single, contains('Stok kurang'));

    expect(firestore.inventoryListeners, 1);
    expect(firestore.inventoryReads, 0);
    expect(firestore.stalledInventory.isCompleted, isFalse);

    await tester.pump(const Duration(milliseconds: 250));
    expect(preferences.getString('pos_basket_draft'), isNotNull);

    controller.updateBasketNote(0, 'No ice');
    await controller.flushBasketDraft();
    expect(preferences.getString('pos_basket_draft'), contains('No ice'));
    controller.removeItem(1);
    controller.removeItem(0);
    await tester.pump(const Duration(milliseconds: 250));
    expect(preferences.getString('pos_basket_draft'), isNull);
  });

  test('starts all distinct stock reads before awaiting the first result',
      () async {
    final transaction = _DelayedStockTransaction();
    final preparation = InventoryService().prepareStockDeltasInTransaction(
      transaction,
      const [
        StockDelta(
            inventoryItemId: 'a', inventoryItemName: 'A', stockChange: -1),
        StockDelta(
            inventoryItemId: 'a', inventoryItemName: 'A', stockChange: -2),
        StockDelta(
            inventoryItemId: 'b', inventoryItemName: 'B', stockChange: -1),
      ],
    );
    try {
      expect(transaction.startedReads, ['a', 'b']);
    } finally {
      transaction.releaseReads.complete();
      await preparation;
    }
  });
}
