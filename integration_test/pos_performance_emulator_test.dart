import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:blue_thermal_printer/blue_thermal_printer.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:point_of_sales_app_v3/Classes/Inventory.dart';
import 'package:point_of_sales_app_v3/Classes/Menu.dart';
import 'package:point_of_sales_app_v3/Classes/Pesanan.dart';
import 'package:point_of_sales_app_v3/Controllers/HomeController.dart';
import 'package:point_of_sales_app_v3/Models/Member.dart';
import 'package:point_of_sales_app_v3/Services/DatabaseHelper.dart';
import 'package:point_of_sales_app_v3/Services/EditOrderService.dart';
import 'package:point_of_sales_app_v3/Services/MemberService.dart';

class _ReceiptPrinter extends Fake implements BlueThermalPrinter {
  final headers = <Uint8List>[];
  final textLines = <String>[];
  final firstHeader = Completer<void>();
  final continuePrinting = Completer<void>();

  @override
  Future<bool?> get isConnected async => true;

  @override
  Future<void> writeBytes(Uint8List message) async {
    headers.add(message);
    if (headers.length == 1) {
      firstHeader.complete();
      await continuePrinting.future;
    }
  }

  @override
  Future<void> printNewLine() async {}

  @override
  Future<void> printCustom(String message, int size, int align,
          {String? charset}) async =>
      textLines.add(message);
}

class _FirestoreProxy {
  _FirestoreProxy(this.server, this.upstreamHost) {
    server.listen((client) => unawaited(_relay(client)));
  }

  final ServerSocket server;
  final String upstreamHost;
  final _connections = <Socket>{};
  bool online = true;
  bool interruptNextRequest = false;

  Future<void> _relay(Socket client) async {
    Socket? upstream;
    try {
      if (!online) return;
      _connections.add(client);
      upstream = await Socket.connect(upstreamHost, 8185);
      if (!online || !_connections.contains(client)) return;
      _connections.add(upstream);
      final requests = client.map((bytes) {
        if (interruptNextRequest) {
          interruptNextRequest = false;
          scheduleMicrotask(disconnect);
        }
        return bytes;
      });
      await Future.any(
          [client.addStream(upstream), upstream.addStream(requests)]);
    } on SocketException {
      // Dropping either connection is how the test simulates lost Wi-Fi.
    } finally {
      _connections.remove(client);
      _connections.remove(upstream);
      client.destroy();
      upstream?.destroy();
    }
  }

  void disconnect() {
    online = false;
    for (final socket in _connections) {
      socket.destroy();
    }
    _connections.clear();
  }
}

Future<DocumentSnapshot<Map<String, dynamic>>> _waitForServer(
    DocumentReference<Map<String, dynamic>> ref) async {
  for (var attempt = 0;; attempt++) {
    try {
      return await ref.get(const GetOptions(source: Source.server));
    } on FirebaseException catch (error) {
      if (error.code != 'unavailable' || attempt >= 39) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const host = String.fromEnvironment('POS_EMULATOR_HOST');
  const projectId = 'demo-pos-performance';
  if (host.isEmpty) {
    test('requires isolated Firestore and Auth emulators', () {},
        skip: 'Set POS_EMULATOR_HOST and use a disposable Android emulator.');
    return;
  }

  late FirebaseFirestore firestore;
  late FirebaseAuth auth;
  late _FirestoreProxy proxy;

  setUpAll(() async {
    final app = await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'demo-api-key',
        appId: '1:1234567890:android:pos-performance',
        messagingSenderId: '1234567890',
        projectId: projectId,
      ),
    );
    expect(app.options.projectId, projectId);
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    proxy = _FirestoreProxy(server, host);
    firestore = FirebaseFirestore.instance;
    firestore.useFirestoreEmulator(
      InternetAddress.loopbackIPv4.address,
      server.port,
      automaticHostMapping: false,
    );
    auth = FirebaseAuth.instance;
    await auth.useAuthEmulator(host, 9195);
    try {
      await auth.createUserWithEmailAndPassword(
        email: 'admin@canteen375.com',
        password: 'emulator-password-123',
      );
    } on FirebaseAuthException catch (error) {
      if (error.code != 'email-already-in-use') rethrow;
      await auth.signInWithEmailAndPassword(
        email: 'admin@canteen375.com',
        password: 'emulator-password-123',
      );
    }
  });

  tearDownAll(() async {
    proxy.disconnect();
    await proxy.server.close();
  });

  testWidgets('an interrupted edit retries and applies stock exactly once',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (viewContext) {
        context = viewContext;
        return const Scaffold(body: Text('Edit fixture'));
      }),
    ));
    final menu = MenuObject(
      id: 'menu-perf',
      namaMenu: 'Menu',
      harga: 10000,
      isMakanan: true,
      imagePath: 'tidak ada',
      ingredients: [
        MenuIngredient(
          inventoryItemId: 'perf-stock-a',
          inventoryItemName: 'Stock A',
          quantityNeeded: 2,
        ),
        MenuIngredient(
          inventoryItemId: 'perf-stock-b',
          inventoryItemName: 'Stock B',
          quantityNeeded: 3,
        ),
      ],
    );
    final item = PesananObject(
      menuItemId: menu.id,
      namaPesanan: menu.namaMenu,
      harga: menu.harga,
      dineInQuantity: 1,
    );
    final initial = <String, dynamic>{
      'transactionMethod': 'Open Bill',
      'isClosed': false,
      'orderItems': [item.toMap()],
      'orderRevision': 0,
      'total': item.subtotal,
      'subTotal': item.subtotal,
    };
    final canteen = firestore.collection('Canteens').doc('canteen375');
    final inventory = canteen.collection('Inventory');
    final stockA = inventory.doc('perf-stock-a');
    final stockB = inventory.doc('perf-stock-b');
    final status = firestore
        .collection('Status')
        .doc('perf-edit-${DateTime.now().microsecondsSinceEpoch}');
    await Future.wait([
      status.set(initial),
      stockA.set({'stock': 20, 'name': 'Stock A'}),
      stockB.set({'stock': 20, 'name': 'Stock B'}),
    ]);

    item.dineInQuantity = 2;
    Future<bool?> submit([Map<String, dynamic>? original]) async {
      final result = await EditOrderService.processEditOrder(
        context: context,
        statusDocId: status.id,
        originalStatusData: original ?? initial,
        newPesananList: [item],
        newTotalHarga: item.subtotal,
        newBiayaBungkus: 0,
        menuMap: {'__id__${menu.id}': menu},
        optionGroupLookup: const {},
      );
      return result?.wasAlreadyApplied;
    }

    proxy.interruptNextRequest = true;
    try {
      expect(await submit(), isNull);
      expect(proxy.online, isFalse);
    } finally {
      proxy.online = true;
      await firestore.disableNetwork();
      await firestore.enableNetwork();
    }
    await tester.pumpAndSettle();
    expect((await _waitForServer(stockA)).get('stock'), 20);
    expect((await _waitForServer(stockB)).get('stock'), 20);
    expect((await _waitForServer(status)).get('orderRevision'), 0);

    expect(await submit(), isFalse);
    expect(await submit(), isTrue);
    expect((await stockA.get()).get('stock'), 18);
    expect((await stockB.get()).get('stock'), 17);
    final saved = await status.get();
    expect(saved.get('orderRevision'), 1);

    // Older recipes without an inventory ID still resolve by a unique name.
    menu.ingredients.first.inventoryItemId = '';
    item.dineInQuantity = 3;
    expect(await submit(saved.data()), isFalse);
    expect((await stockA.get()).get('stock'), 16);
    expect((await stockB.get()).get('stock'), 14);
    expect((await status.get()).get('orderRevision'), 2);
    await tester.pumpAndSettle();
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('startup keeps a fresh SQLite cache and refreshes it when stale',
      () async {
    final serverMember = firestore.collection('Members').doc('perf-member');
    await serverMember.set({
      'fullName': 'Server member',
      'uid': auth.currentUser!.uid,
      'role': 'member',
    });
    final local = Member(
      id: serverMember.id,
      name: 'Cached member',
      phoneNumber: '',
    );
    await DatabaseHelper.instance
        .replaceMembers([local], syncedAt: DateTime.now());
    await MemberService.instance.initializeCache();
    expect((await MemberService.instance.getMemberById(local.id))?.name,
        'Cached member');

    await DatabaseHelper.instance.replaceMembers(
      [local],
      syncedAt: DateTime.now().subtract(const Duration(hours: 1)),
    );
    await MemberService.instance.initializeCache();
    expect((await MemberService.instance.getMemberById(local.id))?.name,
        'Server member');
  });

  test('back-to-back receipts serialize and reuse a 384-pixel raster',
      () async {
    final printer = _ReceiptPrinter();
    final controller = HomeController()..printer = printer;
    final nextController = HomeController()
      ..printer = printer
      ..totalHarga = 21000
      ..isTakeAway = true
      ..biayaBungkus = 1000
      ..jumlahItem = 2;
    addTearDown(controller.dispose);
    addTearDown(nextController.dispose);
    final first = controller.printReceipt();
    await printer.firstHeader.future;
    final next = nextController.printReceipt();
    nextController.totalHarga = 0;
    nextController.jumlahItem = 0;
    try {
      await Future<void>.delayed(Duration.zero);
      final header = printer.headers.single;
      expect(header.sublist(0, 11),
          [0x1b, 0x61, 1, 0x1d, 0x76, 0x30, 0, 48, 0, 140, 0]);
      expect(header.length, 11 + 48 * 140);
      expect(header.skip(11).any((value) => value != 0), isTrue);
    } finally {
      printer.continuePrinting.complete();
      await Future.wait([first, next]);
    }
    expect(printer.headers, hasLength(2));
    expect(printer.headers[1], same(printer.headers[0]));
    expect(printer.textLines, contains('TOTAL: Rp 21000'));
    expect(printer.textLines.any((line) => line.startsWith('Bungkus (2)')),
        isTrue);
  });
}
