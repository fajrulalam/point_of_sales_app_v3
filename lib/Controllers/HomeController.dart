import 'dart:async';
import 'dart:ui' as ui;
import 'package:blue_thermal_printer/blue_thermal_printer.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:point_of_sales_app_v3/Classes/Assets.dart';
import 'package:point_of_sales_app_v3/Classes/Inventory.dart';
import 'package:point_of_sales_app_v3/Classes/Menu.dart';
import 'package:point_of_sales_app_v3/Classes/OptionGroup.dart';
import 'package:point_of_sales_app_v3/Classes/Pesanan.dart';
import 'package:point_of_sales_app_v3/Services/BasketPersistenceService.dart';
import 'package:point_of_sales_app_v3/Services/InventoryService.dart';
import 'package:point_of_sales_app_v3/Services/LiveBasketService.dart';
import 'package:point_of_sales_app_v3/Services/EndOfDayService.dart';
import 'package:point_of_sales_app_v3/Services/TestingModeService.dart';
import 'package:point_of_sales_app_v3/Models/SelfOrder.dart';
import 'package:point_of_sales_app_v3/Services/UserMessageService.dart';
import 'package:shared_preferences/shared_preferences.dart';

class HomeController extends ChangeNotifier {
  final List<StreamSubscription> _subscriptions = [];
  bool _disposed = false;

  // Callback for showing error messages (e.g., snackbars)
  Function(String message, {bool isError})? onShowMessage;
  // State variables

  int nomorBerikutnya = 0;

  // Edit mode state
  bool isEditMode = false;
  String? editDocumentId;
  Map<String, dynamic>? editOriginalData;

  // Self Order mode state
  bool isSelfOrderMode = false;
  SelfOrder? currentSelfOrder;

  List<MenuObject> menuObjectList = [];
  List<MenuObject> menuObjectList_makanan = [];
  List<MenuObject> menuObjectList_minuman = [];
  List<PesananObject> pesananList = [];
  List<AssetsObject> listGambar = [];
  List<String> categoryOrder = []; // Category display order from MenuConfig
  List<OptionGroup> optionGroups = []; // Cached option groups for quick lookup

  List<String> quoteKejujuran = [
    'Jujur itu menyenangkan',
    'Jujur itu menyehatkan',
    'Jujur itu menguntungkan',
    'Jujur itu membebaskan',
    'Jujur itu menyelamatkan',
    'Jujur itu menyatukan',
    'Jujur itu mempererat persaudaraan',
    'Jujur itu mempererat persahabatan',
    'Bukalah hatimu dan bertindaklah jujur',
    'Jujur itu kewajiban, bukan pilihan',
    'Jujur itu kebutuhan, bukan keinginan',
  ];

  int totalHarga = 0;
  int jumlahItem = 0;
  int biayaBungkus = 0;
  bool isUangKurang = false;
  bool isTakeAway = false;

  // Printer related
  BluetoothDevice? selectedDevice;
  BlueThermalPrinter printer = BlueThermalPrinter.instance;
  bool printerIsConnected = false;
  static Future<void> _receiptPrintQueue = Future<void>.value();
  static const _receiptHeaderWidth = 384;
  static const _receiptHeaderHeight = 140;
  static Future<Uint8List>? _receiptHeaderBytes;
  String wifiPassword = '';
  bool showWifiPasswordOnReceipt = false;

  Timer? timer;

  // Persisted Draft & Caches
  final _draftTestingMode = Col.testingMode.value;
  final _basketRevision = ValueNotifier<int>(0);
  ValueListenable<int> get basketChanges => _basketRevision;
  BasketDraft? restoredDraft;
  String _cachedCustomerName = '';
  String _cachedUangYangDiterima = '';
  String? _cachedSelectedMemberId;

  // Initialize controller
  Future<void> initialize() async {
    // Wait for authentication if not ready
    int authAttempts = 0;
    while (FirebaseAuth.instance.currentUser == null && authAttempts < 5) {
      await Future.delayed(const Duration(milliseconds: 1000));
      authAttempts++;
    }

    // Restore any draft basket that was in progress before the app was backgrounded/restarted
    if (_disposed) return;
    await restoreBasketDraft();
    if (_disposed) return;

    getMenu();
    getListGambar();

    // Check for missed perishable resets from previous days
    EndOfDayService.checkAndAutoResetPerishables();

    // Recalculate totals and publish to customer-facing tablet
    getTotal();

    // Attempt auto-reconnecting to thermal printer in background
    unawaited(autoReconnectPrinter());
  }

  Future<BasketDraft?> restoreBasketDraft() async {
    try {
      final draft = await BasketPersistenceService.loadDraft();
      if (_disposed) return null;
      if (draft != null) {
        restoredDraft = draft;
        pesananList = List<PesananObject>.from(draft.items);
        isTakeAway = draft.isTakeAway;
        isEditMode = draft.isEditMode;
        editDocumentId = draft.editDocumentId;
        editOriginalData = draft.editOriginalData;
        isSelfOrderMode = draft.isSelfOrderMode;
        _cachedCustomerName = draft.customerName;
        _cachedUangYangDiterima = draft.uangYangDiterima;
        _cachedSelectedMemberId = draft.selectedMemberId;

        if (draft.currentSelfOrder != null) {
          currentSelfOrder = SelfOrder.fromMap(draft.currentSelfOrder!);
        }
        notifyListeners();
        return draft;
      }
    } catch (e) {
      print('⚠️ Error restoring basket draft: $e');
    }
    return null;
  }

  void saveCurrentBasketDraft({
    required String customerName,
    required String uangYangDiterima,
    required String? selectedMemberId,
  }) {
    if (customerName != _cachedCustomerName ||
        uangYangDiterima != _cachedUangYangDiterima ||
        selectedMemberId != _cachedSelectedMemberId) {
      _cachedCustomerName = customerName;
      _cachedUangYangDiterima = uangYangDiterima;
      _cachedSelectedMemberId = selectedMemberId;
      _persistBasketDraft();
    }
  }

  Future<void> flushBasketDraft() =>
      BasketPersistenceService.flushDraft(testingMode: _draftTestingMode);

  void _persistBasketDraft() {
    if (pesananList.isEmpty && !isEditMode && !isSelfOrderMode) {
      unawaited(BasketPersistenceService.clearDraft(testingMode: _draftTestingMode));
      return;
    }
    BasketPersistenceService.scheduleDraft(
      () => BasketDraft(
        items: pesananList,
        isTakeAway: isTakeAway,
        customerName: _cachedCustomerName,
        uangYangDiterima: _cachedUangYangDiterima,
        selectedMemberId: _cachedSelectedMemberId,
        isEditMode: isEditMode,
        editDocumentId: editDocumentId,
        editOriginalData: editOriginalData,
        isSelfOrderMode: isSelfOrderMode,
        currentSelfOrder: currentSelfOrder?.toMap(),
        savedAt: DateTime.now(),
      ),
      testingMode: _draftTestingMode,
    );
  }

  // Menu Management
  void getMenu() {
    // Clear existing subscriptions if any
    for (var sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();

    DocumentReference customerNumber = FirebaseFirestore.instance
        .collection(Col.name('Canteens'))
        .doc('canteen375')
        .collection('Metadata')
        .doc('customerNumber');

    _subscriptions.add(customerNumber.snapshots().listen((event) {
      if (_disposed) return;
      Map map = event.data() as Map<String, dynamic>;
      nomorBerikutnya = map['customerNumber'] + 1;
      notifyListeners();
    }));

    CollectionReference menuCollection = FirebaseFirestore.instance
        .collection(Col.name('Canteens'))
        .doc('canteen375')
        .collection('MenuCollection');

    _subscriptions.add(menuCollection.snapshots().listen((snapshot) {
      if (_disposed) return;
      menuObjectList = MenuClass.getAllMenus(snapshot);
      menuObjectList_makanan =
          menuObjectList.where((element) => element.isMakanan == true).toList();
      menuObjectList_minuman = menuObjectList
          .where((element) => element.isMakanan == false)
          .toList();
      notifyListeners();
    }));

    // Fetch category order from MenuConfig
    _subscriptions.add(FirebaseFirestore.instance
        .collection(Col.name('Canteens'))
        .doc('canteen375')
        .collection('Metadata')
        .doc('MenuConfig')
        .snapshots()
        .listen((snapshot) {
      if (_disposed) return;
      if (snapshot.exists) {
        final data = snapshot.data() as Map<String, dynamic>;
        categoryOrder = List<String>.from(data['categoryOrder'] ?? []);
        notifyListeners();
      }
    }));

    // Stream shared canteen settings (e.g. customer WiFi password on receipts)
    _subscriptions.add(FirebaseFirestore.instance
        .collection(Col.name('Canteens'))
        .doc('canteen375')
        .collection('Metadata')
        .doc('Settings')
        .snapshots()
        .listen((snapshot) {
      if (_disposed) return;
      applyWifiSettingsFromMap(snapshot.data());
    }));

    // Stream option groups for use in ordering flow
    _subscriptions
        .add(OptionGroupService().getOptionGroupsStream().listen((groups) {
      if (_disposed) return;
      optionGroups = groups;
      notifyListeners();
    }));

    _subscriptions.add(InventoryService().watchOrderingInventory());
  }

  void getListGambar() {
    _subscriptions.add(FirebaseFirestore.instance
        .collection(Col.name('assets'))
        .snapshots()
        .listen((value) {
      if (_disposed) return;
      listGambar = AssetsClass.getImageAssets(value);
      notifyListeners();
    }));
  }

  Future<void> deleteCatalogImage(AssetsObject asset) async {
    try {
      final firestore = FirebaseFirestore.instance;
      final batch = firestore.batch();

      // 1. Update all menu items using this image
      final menuQuery = await firestore
          .collection(Col.name('Canteens'))
          .doc('canteen375')
          .collection('MenuCollection')
          .where('imagePath', isEqualTo: asset.path)
          .get();

      for (var doc in menuQuery.docs) {
        batch.update(doc.reference, {'imagePath': 'tidak ada'});
      }

      // 2. Delete the asset document
      batch.delete(firestore.collection(Col.name('assets')).doc(asset.id));

      await batch.commit();
      onShowMessage?.call('Gambar berhasil dihapus dari katalog',
          isError: false);
    } catch (e) {
      onShowMessage?.call(
        'Gagal menghapus gambar: ${UserMessageService.fromError(e)}',
        isError: true,
      );
    }
  }

  /// Returns all OptionGroups linked to the given menu item ID.
  List<OptionGroup> getLinkedOptionGroups(String menuItemId) {
    return optionGroups
        .where((g) => g.linkedMenuItems.contains(menuItemId))
        .toList();
  }

  /// Resolve selected options into a flat list of MenuIngredients
  /// using the cached optionGroups data.
  List<MenuIngredient> _resolveOptionIngredients(
      List<SelectedOption> selectedOptions) {
    final ingredients = <MenuIngredient>[];
    for (var selected in selectedOptions) {
      final group = optionGroups.firstWhere(
        (g) => g.id == selected.groupId,
        orElse: () => OptionGroup(id: '', name: ''),
      );
      if (group.id.isEmpty) continue;
      final optionItem = group.options.firstWhere(
        (o) => o.id == selected.optionId,
        orElse: () => OptionItem(id: '', name: ''),
      );
      if (optionItem.id.isEmpty) continue;
      ingredients.addAll(optionItem.ingredients);
    }
    return ingredients;
  }

  // --- Edit Order Mode ---
  void loadOrderForEdit(Map<String, dynamic> statusData, String documentId) {
    isEditMode = true;
    editDocumentId = documentId;
    editOriginalData = statusData;

    pesananList.clear();
    final List<dynamic> orderItems = statusData['orderItems'] ?? [];
    for (var item in orderItems) {
      final selectedOptsRaw = item['selectedOptions'] as List<dynamic>? ?? [];
      final selectedOpts = selectedOptsRaw
          .map((e) => SelectedOption.fromMap(e as Map<String, dynamic>))
          .toList();

      pesananList.add(PesananObject(
        menuItemId: item['menuItemId'] ?? '',
        namaPesanan: item['namaPesanan'] ?? '',
        harga: item['harga'] ?? 0,
        dineInQuantity: item['dineInQuantity'] ?? 0,
        takeAwayQuantity: item['takeAwayQuantity'] ?? 0,
        selectedOptions: selectedOpts,
      )..customerNote = item['customerNote']);
    }

    getTotal();
    notifyListeners();
  }

  void clearEditMode() {
    isEditMode = false;
    editDocumentId = null;
    editOriginalData = null;
    pesananList.clear();
    getTotal();
    notifyListeners();
  }

  // --- Self Order Mode ---
  void loadSelfOrder(SelfOrder order) {
    // If there's an existing order, clear it first
    if (isEditMode) clearEditMode();

    isSelfOrderMode = true;
    currentSelfOrder = order;

    pesananList.clear();
    for (var item in order.orderItems) {
      pesananList.add(PesananObject(
        menuItemId: item.menuItemId,
        namaPesanan: item.namaPesanan,
        harga: item.harga,
        dineInQuantity: item.dineInQuantity,
        takeAwayQuantity: item.takeAwayQuantity,
        selectedOptions: item.selectedOptions,
      ));
    }

    // Set takeaway global flag if any item is takeaway
    isTakeAway = order.directTakeAwayFee > 0 ||
        order.orderItems.any((it) => it.takeAwayQuantity > 0);

    getTotal();
    notifyListeners();
  }

  void clearSelfOrderMode() {
    isSelfOrderMode = false;
    currentSelfOrder = null;
    pesananList.clear();
    getTotal();
    notifyListeners();
  }
  // -----------------------
  // -----------------------

  // Order Management
  void addToOrder(MenuObject menu, bool isTakeAway,
      {List<SelectedOption>? options, int quantity = 1}) {
    final selectedOpts = options ?? const [];
    final matchKey = PesananObject(
      menuItemId: menu.id,
      namaPesanan: menu.namaMenu,
      harga: menu.harga,
      selectedOptions: selectedOpts,
    ).orderKey;
    final orderIndex =
        pesananList.indexWhere((element) => element.orderKey == matchKey);
    final existingOrder = orderIndex == -1 ? null : pesananList[orderIndex];
    final newQuantity = (existingOrder?.totalQuantity ?? 0) + quantity;

    final availability = InventoryService().checkCachedOrderAvailability(
      menu,
      _resolveOptionIngredients(selectedOpts),
      newQuantity,
    );

    if (!availability.isAvailable) {
      onShowMessage?.call(
        'Tidak bisa menambah ${menu.namaMenu}: ${availability.message}',
        isError: true,
      );
      return;
    }

    if (availability.hasWarning) {
      onShowMessage?.call(
        'Peringatan: ${availability.message}',
        isError: false,
      );
    }

    if (existingOrder == null) {
      pesananList.add(PesananObject(
        menuItemId: menu.id,
        namaPesanan: menu.namaMenu,
        harga: menu.harga,
        dineInQuantity: isTakeAway ? 0 : quantity,
        takeAwayQuantity: isTakeAway ? quantity : 0,
        selectedOptions: selectedOpts,
      ));
    } else if (isTakeAway) {
      existingOrder.takeAwayQuantity += quantity;
    } else {
      existingOrder.dineInQuantity += quantity;
    }
    getTotal();
  }

  MenuObject _menuForBasketItem(PesananObject item) {
    return menuObjectList.firstWhere(
      (menu) => menu.id == item.menuItemId,
      orElse: () => menuObjectList.firstWhere(
        (menu) => menu.namaMenu == item.namaPesanan,
        orElse: () => MenuObject(
          id: item.menuItemId,
          namaMenu: item.namaPesanan,
          harga: item.harga,
          isMakanan: true,
          imagePath: '',
        ),
      ),
    );
  }

  void incrementDineIn(int index) =>
      _incrementBasketQuantity(index, isTakeAway: false);

  void incrementTakeAway(int index) =>
      _incrementBasketQuantity(index, isTakeAway: true);

  void _incrementBasketQuantity(int index, {required bool isTakeAway}) {
    final order = pesananList[index];
    final menu = _menuForBasketItem(order);
    final availability = InventoryService().checkCachedOrderAvailability(
      menu,
      _resolveOptionIngredients(order.selectedOptions),
      order.totalQuantity + 1,
    );

    if (!availability.isAvailable) {
      onShowMessage?.call(
        'Tidak bisa menambah ${menu.namaMenu}: ${availability.message}',
        isError: true,
      );
      return;
    }

    if (availability.hasWarning) {
      onShowMessage?.call(
        'Peringatan: ${availability.message}',
        isError: false,
      );
    }

    if (isTakeAway) {
      order.takeAwayQuantity++;
    } else {
      order.dineInQuantity++;
    }
    getTotal();
  }

  void decrementDineIn(int index) {
    if (pesananList[index].dineInQuantity > 0) {
      pesananList[index].dineInQuantity--;
    }
    getTotal();
  }

  void decrementTakeAway(int index) {
    if (pesananList[index].takeAwayQuantity > 0) {
      pesananList[index].takeAwayQuantity--;
    }
    getTotal();
  }

  void removeItem(int index) {
    if (index >= 0 && index < pesananList.length) {
      pesananList.removeAt(index);
      getTotal();
    }
  }

  void updateBasketNote(int index, String? note) {
    if (index < 0 || index >= pesananList.length) return;
    pesananList[index].customerNote = note;
    getTotal();
  }

  void updateOrderOptions(
      int index, List<SelectedOption> newOptions, int newQuantity) {
    if (index < 0 || index >= pesananList.length) return;

    final order = pesananList[index];
    final menu = _menuForBasketItem(order);

    // Check availability
    final inventoryService = InventoryService();
    final optionIngredients = _resolveOptionIngredients(newOptions);
    final availability = inventoryService.checkCachedOrderAvailability(
      menu,
      optionIngredients,
      newQuantity,
    );

    if (!availability.isAvailable) {
      onShowMessage?.call(
        'Tidak bisa mengubah opsi: ${availability.message}',
        isError: true,
      );
      return;
    }

    if (availability.hasWarning) {
      onShowMessage?.call(
        'Peringatan: ${availability.message}',
        isError: false,
      );
    }

    // Determine the target item's key if we update it
    final tempOrder = PesananObject(
      menuItemId: menu.id,
      namaPesanan: menu.namaMenu,
      harga: menu.harga,
      selectedOptions: newOptions,
    );

    // Check if another item in cart matches the new orderKey
    int matchIndex = pesananList
        .indexWhere((element) => element.orderKey == tempOrder.orderKey);

    if (matchIndex != -1 && matchIndex != index) {
      // Merge this item's new quantity into the existing matched item
      final matchedOrder = pesananList[matchIndex];
      // Keep original order's choice of Dine In / Take Away if possible
      if (order.dineInQuantity > 0 && order.takeAwayQuantity == 0) {
        matchedOrder.dineInQuantity += newQuantity;
      } else if (order.takeAwayQuantity > 0 && order.dineInQuantity == 0) {
        matchedOrder.takeAwayQuantity += newQuantity;
      } else {
        if (isTakeAway) {
          matchedOrder.takeAwayQuantity += newQuantity;
        } else {
          matchedOrder.dineInQuantity += newQuantity;
        }
      }
      // Remove the edited item from the list since it's merged
      pesananList.removeAt(index);
    } else {
      // Replace/overwrite in place
      order.selectedOptions = newOptions;
      if (order.dineInQuantity > 0 && order.takeAwayQuantity == 0) {
        order.dineInQuantity = newQuantity;
        order.takeAwayQuantity = 0;
      } else if (order.takeAwayQuantity > 0 && order.dineInQuantity == 0) {
        order.takeAwayQuantity = newQuantity;
        order.dineInQuantity = 0;
      } else {
        if (isTakeAway) {
          order.takeAwayQuantity = newQuantity;
          order.dineInQuantity = 0;
        } else {
          order.dineInQuantity = newQuantity;
          order.takeAwayQuantity = 0;
        }
      }
    }

    getTotal();
    notifyListeners();
  }

  void toggleTakeAway() {
    isTakeAway = !isTakeAway;
    notifyListeners();
  }

  void setTakeAway(bool value) {
    isTakeAway = value;
    _persistBasketDraft();
    notifyListeners();
  }

  // Add recommended item (kept for potential future use)
  void addRecommendedItem(String itemName, int quantity) {
    // Find the menu item by name (case-insensitive)
    final menuItem = menuObjectList.firstWhere(
      (menu) => menu.namaMenu.toLowerCase() == itemName.toLowerCase(),
      orElse: () => menuObjectList.first,
    );

    // Check if item already exists in order
    final orderIndex = pesananList.indexWhere((element) =>
        element.namaPesanan.toLowerCase() == itemName.toLowerCase());

    if (orderIndex == -1) {
      if (isTakeAway) {
        pesananList.add(PesananObject(
          menuItemId: menuItem.id,
          namaPesanan: menuItem.namaMenu,
          harga: menuItem.harga,
          dineInQuantity: 0,
          takeAwayQuantity: quantity,
        ));
      } else {
        pesananList.add(PesananObject(
          menuItemId: menuItem.id,
          namaPesanan: menuItem.namaMenu,
          harga: menuItem.harga,
          dineInQuantity: quantity,
          takeAwayQuantity: 0,
        ));
      }
    } else {
      if (isTakeAway) {
        pesananList[orderIndex].takeAwayQuantity += quantity;
      } else {
        pesananList[orderIndex].dineInQuantity += quantity;
      }
    }

    getTotal();
    notifyListeners();
  }

  // Price Calculations
  void getTotal() {
    int subtotal = pesananList.fold(0, (acc, order) => acc + order.subtotal);

    int totalPackages = 0;
    for (var order in pesananList) {
      if (order.takeAwayQuantity > 0) {
        // Find corresponding MenuObject to get its unitsPerPackage
        final menu = menuObjectList.firstWhere(
          (m) => m.namaMenu == order.namaPesanan,
          orElse: () => MenuObject(
              id: '',
              namaMenu: order.namaPesanan,
              harga: order.harga,
              isMakanan: true,
              imagePath: '',
              unitsPerPackage: 1),
        );

        // Calculate packages for this item: ceil(quantity / unitsPerPackage)
        int packagesNeeded =
            (order.takeAwayQuantity / menu.unitsPerPackage).ceil();
        totalPackages += packagesNeeded;
      }
    }

    jumlahItem =
        totalPackages; // Use this to track total physical packages for takeaway
    biayaBungkus = (totalPackages ~/ 4) * 1000;
    totalHarga = subtotal + biayaBungkus;

    // Mirror the in-progress basket to the customer-facing tablet so the
    // customer can cross-check their order while the cashier is building it.
    LiveBasketService.instance.publish(
      items: pesananList,
      menuList: menuObjectList,
      total: totalHarga,
      packagingFee: biayaBungkus,
      isTakeAway: isTakeAway,
    );

    _persistBasketDraft();

    _basketRevision.value++;
  }

  // Printer Management
  Future<void> checkIfPrinterIsConnected() async {
    final connected = (await printer.isConnected) ?? false;
    if (printerIsConnected == connected) return;
    printerIsConnected = connected;
    if (!_disposed) notifyListeners();
  }

  Future<void> connectPrinter(BluetoothDevice device) async {
    try {
      selectedDevice = device;
      await printer.connect(device);
      await checkIfPrinterIsConnected();
      if (printerIsConnected) {
        await savePrinterPreference(device);
      }
    } catch (e) {
      print('Error connecting to printer: $e');
      rethrow;
    }
  }

  Future<void> savePrinterPreference(BluetoothDevice device) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('saved_printer_address', device.address ?? '');
      await prefs.setString('saved_printer_name', device.name ?? '');
    } catch (e) {
      print('⚠️ Failed to save printer preference: $e');
    }
  }

  Future<void> clearPrinterPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('saved_printer_address');
      await prefs.remove('saved_printer_name');
    } catch (e) {
      print('⚠️ Failed to clear printer preference: $e');
    }
  }

  bool _isAutoReconnecting = false;

  Future<bool> autoReconnectPrinter() async {
    if (_isAutoReconnecting) return false;
    _isAutoReconnecting = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedAddress = prefs.getString('saved_printer_address');
      final savedName = prefs.getString('saved_printer_name');

      if (savedAddress == null || savedAddress.isEmpty) {
        return false;
      }

      final isAlreadyConnected = (await printer.isConnected) ?? false;
      if (isAlreadyConnected) {
        printerIsConnected = true;
        if (selectedDevice == null) {
          selectedDevice = BluetoothDevice(savedName, savedAddress);
        }
        if (!_disposed) notifyListeners();
        return true;
      }

      List<BluetoothDevice> bondedDevices = [];
      try {
        bondedDevices = await printer.getBondedDevices();
      } catch (e) {
        print('⚠️ Error getting bonded devices for auto-reconnect: $e');
        return false;
      }

      final match = bondedDevices.cast<BluetoothDevice?>().firstWhere(
            (d) => d?.address == savedAddress,
            orElse: () => null,
          );

      if (match != null) {
        print('🔄 Auto-reconnecting to thermal printer ${match.name} ($savedAddress)...');
        try {
          await printer.disconnect();
        } catch (_) {}
        await Future.delayed(const Duration(milliseconds: 300));
        await printer.connect(match);
        final connected = (await printer.isConnected) ?? false;
        printerIsConnected = connected;
        selectedDevice = connected ? match : null;
        if (!_disposed) notifyListeners();
        if (connected) {
          print('✅ Successfully auto-reconnected to thermal printer: ${match.name}');
        }
        return connected;
      }
    } catch (e) {
      print('⚠️ Failed to auto-reconnect to printer: $e');
      printerIsConnected = false;
      if (!_disposed) notifyListeners();
    } finally {
      _isAutoReconnecting = false;
    }
    return false;
  }

  static Future<Uint8List> _prepareReceiptHeader() async {
    const logoSize = 110.0;
    const textLeft = logoSize + 10;
    final logoBytes = await rootBundle.load('assets/Logo Canteen375 (PNG).png');
    final codec = await ui.instantiateImageCodec(
      logoBytes.buffer.asUint8List(logoBytes.offsetInBytes, logoBytes.lengthInBytes),
      targetWidth: logoSize.toInt(),
      allowUpscaling: false,
    );
    late final ui.Image logo;
    try {
      logo = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(Colors.white, BlendMode.src);
    final title = TextPainter(
      text: const TextSpan(
        text: 'Canteen 375',
        style: TextStyle(
          color: Colors.black,
          fontFamily: 'Montserrat',
          fontSize: 41,
          fontWeight: FontWeight.bold,
          letterSpacing: -1.5,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
    );
    final tagline = TextPainter(
      text: const TextSpan(
        text: 'Sehat · Bersih · Nikmat',
        style: TextStyle(
          color: Color(0xFF333333),
          fontSize: 24,
          fontWeight: FontWeight.w500,
          fontFamily: 'Montserrat',
          letterSpacing: -1.0,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
    );
    late final ui.Picture picture;
    try {
      canvas.drawImageRect(
        logo,
        ui.Rect.fromLTWH(
            0, 0, logo.width.toDouble(), logo.height.toDouble()),
        const ui.Rect.fromLTWH(0, 15, logoSize, logoSize),
        ui.Paint(),
      );
      title.layout();
      tagline.layout();
      title.paint(canvas, const Offset(textLeft, 25));
      tagline.paint(canvas, const Offset(textLeft, 85));
      picture = recorder.endRecording();
    } finally {
      title.dispose();
      tagline.dispose();
      logo.dispose();
    }

    late final ui.Image raster;
    try {
      raster = await picture.toImage(_receiptHeaderWidth, _receiptHeaderHeight);
    } finally {
      picture.dispose();
    }
    try {
      final pixels = await raster.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (pixels == null) throw StateError('Cannot read receipt header pixels');
      return await compute(
        _encodeReceiptRaster,
        pixels.buffer.asUint8List(pixels.offsetInBytes, pixels.lengthInBytes),
      );
    } finally {
      raster.dispose();
    }
  }

  static Uint8List _encodeReceiptRaster(Uint8List pixels) {
    const bytesPerRow = _receiptHeaderWidth ~/ 8;
    // The same ESC/POS center and GS v 0 raster commands as printImage.
    const prefix = [
      0x1b, 0x61, 0x01, // ESC a: center alignment.
      0x1d, 0x76, 0x30, 0x00, // GS v 0: raster image at normal scale.
      bytesPerRow, 0, _receiptHeaderHeight, 0,
    ];
    final command =
        Uint8List(prefix.length + bytesPerRow * _receiptHeaderHeight)
          ..setAll(0, prefix);
    for (var y = 0; y < _receiptHeaderHeight; y++) {
      final row = prefix.length + y * bytesPerRow;
      for (var x = 0; x < _receiptHeaderWidth; x++) {
        final pixel = (y * _receiptHeaderWidth + x) * 4;
        final luminance = 299 * pixels[pixel] +
            587 * pixels[pixel + 1] +
            114 * pixels[pixel + 2];
        if (luminance < 161000) command[row + x ~/ 8] |= 0x80 >> (x % 8);
      }
    }
    return command;
  }

  Future<void> _printReceiptHeader({
    bool isReprint = false,
    bool isSettled = false,
    bool isTest = false,
  }) async {
    final preparation = _receiptHeaderBytes ??= _prepareReceiptHeader();
    Uint8List? header;
    try {
      header = await preparation;
    } catch (e) {
      if (identical(_receiptHeaderBytes, preparation)) _receiptHeaderBytes = null;
      print('❌ Advanced Header Error: $e');
    }
    if (header != null) {
      await printer.writeBytes(header);
      await printer.printNewLine();
    } else {
      await printer.printCustom("================================", 0, 1);
      await printer.printCustom("Canteen 375", 3, 1);
      await printer.printCustom("Sehat.Bersih.Nikmat", 0, 1);
      await printer.printCustom("UNIPDU PLAZA AREA", 0, 1);
      await printer.printCustom("================================", 0, 1);
    }

    if (isTest) {
      await printer.printNewLine();
      await printer.printCustom("--- TES PRINTER ---", 1, 1);
    }
    if (isReprint) {
      await printer.printNewLine();
      await printer.printCustom("*** CETAK ULANG ***", 1, 1);
    }
    if (isSettled) {
      await printer.printCustom("*** TAGIHAN SELESAI ***", 1, 1);
    }
  }

  Future<void> printReceipt({
    List<PesananObject>? customPesananList,
    int? overrideNomorBerikutnya,
    int? overrideTotalHarga,
    bool? overrideIsTakeAway,
    int discountAmount = 0,
    int originalTotal = 0,
    int? overrideBiayaBungkus,
    int? overrideJumlahItem,
    String? customerName,
    int? voucherRemaining, // Added for multi-use vouchers
  }) {
    final receiptItems = List<PesananObject>.unmodifiable(
      (customPesananList ?? pesananList)
          .map((item) => PesananObject.fromMap(item.toMap())),
    );
    final receiptNumber = overrideNomorBerikutnya ?? nomorBerikutnya;
    final receiptTotal = overrideTotalHarga ?? totalHarga;
    final receiptTakeAway = overrideIsTakeAway ?? isTakeAway;
    final packagingFee = overrideBiayaBungkus ?? biayaBungkus;
    final packageCount = overrideJumlahItem ??
        (overrideBiayaBungkus == null
            ? jumlahItem
            : receiptItems.fold<int>(
                0, (quantity, item) => quantity + item.takeAwayQuantity));

    // The cashier can clear the live basket as soon as a sale commits.
    final showWifi = showWifiPasswordOnReceipt;
    final wifiPwd = wifiPassword;
    return _queuePrint(
      () => _printReceiptNow(
        displayPesananList: receiptItems,
        displayNomor: receiptNumber,
        displayTotal: receiptTotal,
        displayTakeAway: receiptTakeAway,
        discountAmount: discountAmount,
        originalTotal: originalTotal,
        displayBiayaBungkus: packagingFee,
        displayJumlahItem: packageCount,
        customerName: customerName,
        voucherRemaining: voucherRemaining,
        showWifi: showWifi,
        wifiPwd: wifiPwd,
      ),
    );
  }

  /// Applies WiFi receipt fields from a Firestore `Metadata/Settings` snapshot.
  void applyWifiSettingsFromMap(Map<String, dynamic>? data) {
    final nextPassword = (data?['wifiPassword'] as String?)?.trim() ?? '';
    final nextShow = data?['showWifiPasswordOnReceipt'] as bool? ?? false;
    if (nextPassword == wifiPassword && nextShow == showWifiPasswordOnReceipt) {
      return;
    }
    wifiPassword = nextPassword;
    showWifiPasswordOnReceipt = nextShow;
    if (!_disposed) notifyListeners();
  }

  /// Persists customer WiFi receipt settings to `Canteens/canteen375/Metadata/Settings`.
  Future<void> saveWifiSettings({
    required String password,
    required bool showOnReceipt,
    FirebaseFirestore? firestore,
  }) async {
    final trimmed = password.trim();
    final fs = firestore ?? FirebaseFirestore.instance;
    await fs
        .collection(Col.name('Canteens'))
        .doc('canteen375')
        .collection('Metadata')
        .doc('Settings')
        .set({
          'wifiPassword': trimmed,
          'showWifiPasswordOnReceipt': showOnReceipt,
          'wifiUpdatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true))
        .timeout(const Duration(seconds: 10));

    wifiPassword = trimmed;
    showWifiPasswordOnReceipt = showOnReceipt;
    if (!_disposed) notifyListeners();
  }

  /// Formats the customer WiFi password footer for 58 mm thermal receipts (32 chars/line).
  /// Never truncates the password; wraps across [maxChars]-character lines if needed.
  static List<String> formatWifiFooterLines(
    String password, {
    int maxChars = 32,
  }) {
    final trimmed = password.trim();
    if (trimmed.isEmpty || maxChars <= 0) return const [];

    final divider = '-' * maxChars;
    final passwordLines = <String>[];
    for (var i = 0; i < trimmed.length; i += maxChars) {
      final end =
          (i + maxChars < trimmed.length) ? i + maxChars : trimmed.length;
      passwordLines.add(trimmed.substring(i, end));
    }

    return <String>[
      divider,
      'Password WiFi',
      ...passwordLines,
      divider,
    ];
  }

  Future<void> _printWifiFooter({
    required bool showWifi,
    required String wifiPwd,
  }) async {
    if (!showWifi) return;
    final lines = formatWifiFooterLines(wifiPwd);
    if (lines.isEmpty) return;

    await printer.printNewLine();
    for (var i = 0; i < lines.length; i++) {
      final isPasswordLine = i >= 2 && i < lines.length - 1;
      await printer.printCustom(lines[i], isPasswordLine ? 1 : 0, 1);
    }
  }

  Future<void> _queuePrint(Future<void> Function() printJob) {
    final queuedPrint = _receiptPrintQueue.then((_) => printJob());
    // One failed print must not prevent later receipts from being attempted.
    _receiptPrintQueue = queuedPrint.catchError((_) {});
    return queuedPrint;
  }

  Future<void> _printReceiptNow({
    required List<PesananObject> displayPesananList,
    required int displayNomor,
    required int displayTotal,
    required bool displayTakeAway,
    required int displayBiayaBungkus,
    required int displayJumlahItem,
    int discountAmount = 0,
    int originalTotal = 0,
    String? customerName,
    int? voucherRemaining,
    bool showWifi = false,
    String wifiPwd = '',
  }) async {
    // Check actual printer connection status dynamically
    await checkIfPrinterIsConnected();

    if (!printerIsConnected) {
      await autoReconnectPrinter();
    }

    if (!printerIsConnected) {
      print('⚠️ Printer not connected - skipping receipt print');
      return;
    }

    try {
      await _printReceiptHeader();
      await printer.printNewLine();
      DateTime now = DateTime.now();
      String formattedDate = DateFormat('dd-MM-yy HH:mm').format(now);

      // Date and Queue Number - Small font
      await print2ColumnSmall(formattedDate, "No. $displayNomor");

      // Customer Name - Small font
      if (customerName != null && customerName.isNotEmpty) {
        await printer.printCustom("$customerName", 1, 0);
      }

      await printer.printNewLine();
      await print2ColumnSmall('(QTY) ITEM', 'SUBTOTAL');

      // Sort items: Food (isMakanan: true) first, then Drinks
      final List<PesananObject> sortedPesananList =
          List<PesananObject>.from(displayPesananList);
      sortedPesananList.sort((a, b) {
        final menuA = menuObjectList.firstWhere(
          (m) => m.id == a.menuItemId,
          orElse: () => MenuObject(
              id: '', namaMenu: '', harga: 0, isMakanan: true, imagePath: ''),
        );
        final menuB = menuObjectList.firstWhere(
          (m) => m.id == b.menuItemId,
          orElse: () => MenuObject(
              id: '', namaMenu: '', harga: 0, isMakanan: true, imagePath: ''),
        );
        if (menuA.isMakanan && !menuB.isMakanan) return -1;
        if (!menuA.isMakanan && menuB.isMakanan) return 1;
        return 0;
      });

      for (var element in sortedPesananList) {
        int optionsAdj = 0;
        for (var opt in element.selectedOptions) {
          optionsAdj += opt.priceAdjustment;
        }
        int effectivePrice = element.harga + optionsAdj;

        Future<void> printItemLine(String name, int qty, int sub) async {
          await print2ColumnSmall("($qty) $name", sub.toString());
          for (var opt in element.selectedOptions) {
            String optLine = '  + ${opt.optionName}';
            String optPrice = '+${opt.priceAdjustment}';
            await print2ColumnSmall(optLine, optPrice);
          }
          if (element.customerNote != null &&
              element.customerNote!.isNotEmpty) {
            await printer.printCustom('  * ${element.customerNote}', 0, 0);
          }
        }

        if (element.dineInQuantity > 0) {
          await printItemLine(element.namaPesanan, element.dineInQuantity,
              effectivePrice * element.dineInQuantity);
        }
        if (element.takeAwayQuantity > 0) {
          await printItemLine(
              "${element.namaPesanan} (bgks)",
              element.takeAwayQuantity,
              effectivePrice * element.takeAwayQuantity);
        }
      }
      if (displayTakeAway) {
        await print2ColumnSmall(
            'Bungkus ($displayJumlahItem)', displayBiayaBungkus.toString());
      }
      if (discountAmount > 0) {
        await printer.printNewLine();
        await print2ColumnSmall('SUBTOTAL', 'Rp $originalTotal');
        await print2ColumnSmall('DISKON', '-Rp $discountAmount');

        if (voucherRemaining != null) {
          await print2ColumnSmall('SISA VOUCHER', 'Rp $voucherRemaining');
        }
      }
      await printer.printNewLine();
      await printer.printCustom('TOTAL: Rp $displayTotal', 3, 0);
      await _printWifiFooter(showWifi: showWifi, wifiPwd: wifiPwd);
      await printer.printNewLine();
      await printer.printNewLine();
      await printer.printNewLine();
      await printer.printNewLine();
      print('✅ Receipt printed successfully');
    } catch (e) {
      print('❌ Error printing receipt: $e');
      printerIsConnected = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Reprint a receipt from a previously stored order (Status or RecentlyServed collection)
  Future<void> reprintFromOrder(Map<String, dynamic> orderData) {
    final showWifi = showWifiPasswordOnReceipt;
    final wifiPwd = wifiPassword;
    return _queuePrint(
      () => _reprintFromOrder(orderData, showWifi: showWifi, wifiPwd: wifiPwd),
    );
  }

  Future<void> _reprintFromOrder(
    Map<String, dynamic> orderData, {
    bool showWifi = false,
    String wifiPwd = '',
  }) async {
    await checkIfPrinterIsConnected();

    if (!printerIsConnected) {
      await autoReconnectPrinter();
    }

    if (!printerIsConnected) {
      print('⚠️ Printer not connected - cannot reprint');
      return;
    }

    try {
      final int customerNumber = orderData['customerNumber'] ?? 0;
      final int total = orderData['total'] ?? 0;
      final List<dynamic> orderItems = orderData['orderItems'] ?? [];
      DateTime? waktuPesan;
      final rawWaktu = orderData['waktuPesan'];
      if (rawWaktu is Timestamp) {
        waktuPesan = rawWaktu.toDate();
      } else if (rawWaktu is DateTime) {
        waktuPesan = rawWaktu;
      } else if (rawWaktu is String) {
        final epoch = int.tryParse(rawWaktu);
        if (epoch != null) {
          waktuPesan = DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
        }
      }

      // Detect data format: RecentlyServed uses 'quantity', Status uses 'dineInQuantity'/'takeAwayQuantity'
      final bool isRecentlyServedFormat =
          orderItems.isNotEmpty && orderItems.first.containsKey('quantity');

      bool hasTakeAway = isRecentlyServedFormat
          ? orderItems.any((item) => (item['orderType'] ?? '') == 'take-away')
          : orderItems.any((item) => (item['takeAwayQuantity'] ?? 0) > 0);

      await _printReceiptHeader(isReprint: true);

      String formattedDate = waktuPesan != null
          ? DateFormat('dd-MM-yy HH:mm').format(waktuPesan)
          : DateFormat('dd-MM-yy HH:mm').format(DateTime.now());

      // Date and Queue Number - Small font
      await print2ColumnSmall(formattedDate, "No. $customerNumber");

      // Customer Name - Medium font
      final String? customerName = orderData["namaCustomer"];
      if (customerName != null && customerName.isNotEmpty) {
        await printer.printCustom("$customerName", 1, 0);
      }

      await printer.printNewLine();
      await print2ColumnSmall('(QTY) ITEM', 'SUBTOTAL');

      // Sort items: Food (isMakanan: true) first, then Drinks
      final List<dynamic> sortedOrderItems = List<dynamic>.from(orderItems);
      sortedOrderItems.sort((a, b) {
        final bool isMakananA = a['isMakanan'] ?? true;
        final bool isMakananB = b['isMakanan'] ?? true;
        if (isMakananA && !isMakananB) return -1;
        if (!isMakananA && isMakananB) return 1;
        return 0;
      });

      for (var item in sortedOrderItems) {
        String itemName = item['namaPesanan'] ?? '';
        int harga =
            (item['harga'] ?? 0) is num ? (item['harga'] as num).toInt() : 0;
        final List<dynamic> selectedOpts = item['selectedOptions'] ?? [];
        final String? note = item['customerNote'];

        int optionsAdj = 0;
        for (var opt in selectedOpts) {
          optionsAdj += ((opt['priceAdjustment'] ?? 0) as num).toInt();
        }
        int effectivePrice = harga + optionsAdj;

        Future<void> printReprintLine(String name, int qty) async {
          await print2ColumnSmall(
              "($qty) $name", (effectivePrice * qty).toString());
          for (var opt in selectedOpts) {
            String optName = opt['optionName'] ?? '';
            int adj = ((opt['priceAdjustment'] ?? 0) as num).toInt();
            String optPrice = '+$adj';
            await print2ColumnSmall('  + $optName', optPrice);
          }
          if (note != null && note.isNotEmpty) {
            await printer.printCustom('  * ${note}', 0, 0);
          }
        }

        if (isRecentlyServedFormat) {
          int qty = (item['quantity'] ?? 0) is num
              ? (item['quantity'] as num).toInt()
              : 0;
          bool isTA = (item['orderType'] ?? '') == 'take-away';
          await printReprintLine(isTA ? "$itemName (bgks)" : itemName, qty);
        } else {
          int dineIn = (item['dineInQuantity'] ?? 0) is num
              ? (item['dineInQuantity'] as num).toInt()
              : 0;
          int takeAway = (item['takeAwayQuantity'] ?? 0) is num
              ? (item['takeAwayQuantity'] as num).toInt()
              : 0;

          if (dineIn > 0) {
            await printReprintLine(itemName, dineIn);
          }
          if (takeAway > 0) {
            await printReprintLine("$itemName (bgks)", takeAway);
          }
        }
      }

      if (hasTakeAway) {
        if (isRecentlyServedFormat) {
          int bungkusFee = (orderData['bungkus'] ?? 0) is num
              ? (orderData['bungkus'] as num).toInt()
              : 0;
          if (bungkusFee > 0) {
            await print2ColumnSmall('Bungkus', bungkusFee.toString());
          }
        } else {
          int bungkusFee = (orderData['takeAwayFee'] ?? 0) is num
              ? (orderData['takeAwayFee'] as num).toInt()
              : 0;
          int takeAwayCount = orderItems.fold<int>(
              0,
              (sum, item) =>
                  sum + (((item['takeAwayQuantity'] ?? 0) as num).toInt()));
          if (bungkusFee > 0) {
            await print2ColumnSmall(
                'Bungkus ($takeAwayCount)', bungkusFee.toString());
          }
        }
      }

      await printer.printNewLine();
      await printer.printCustom('TOTAL: Rp $total', 3, 0);
      await _printWifiFooter(showWifi: showWifi, wifiPwd: wifiPwd);
      await printer.printNewLine();
      await printer.printNewLine();
      await printer.printNewLine();
      await printer.printNewLine();

      print('✅ Receipt reprinted successfully for order #$customerNumber');
    } catch (e) {
      print('❌ Error reprinting receipt: $e');
      printerIsConnected = false;
      if (!_disposed) notifyListeners();
      rethrow;
    }
  }

  /// Reprint a settled open bill receipt
  Future<void> reprintSettledBill(Map<String, dynamic> data) {
    final showWifi = showWifiPasswordOnReceipt;
    final wifiPwd = wifiPassword;
    return _queuePrint(
      () => _reprintSettledBill(data, showWifi: showWifi, wifiPwd: wifiPwd),
    );
  }

  Future<void> _reprintSettledBill(
    Map<String, dynamic> data, {
    bool showWifi = false,
    String wifiPwd = '',
  }) async {
    await checkIfPrinterIsConnected();

    if (!printerIsConnected) {
      await autoReconnectPrinter();
    }

    if (!printerIsConnected) {
      print('⚠️ Printer not connected - cannot reprint');
      return;
    }

    try {
      final String memberName =
          data['namaCustomer'] ?? data['memberName'] ?? 'Member';
      final int finalTotal =
          data['finalTotal'] ?? data['total'] ?? data['totalAmount'] ?? 0;
      final int originalTotal =
          data['totalAmount'] ?? data['total'] ?? finalTotal;
      final int discountAmount = data['discountAmount'] ?? 0;
      final String paymentMethod = data['paymentMethod'] ?? '';

      // Support both new (flat orderItems) and legacy (nested orders[].items[]) formats
      final List<dynamic>? flatItems = data['orderItems'];
      final List<dynamic>? legacyOrders = data['orders'];

      final DateTime? settledAt = data['settledAt'] != null
          ? (data['settledAt'] as dynamic).toDate()
          : null;

      await _printReceiptHeader(isSettled: true, isReprint: true);

      String formattedDate = settledAt != null
          ? DateFormat('dd-MM-yy HH:mm').format(settledAt)
          : DateFormat('dd-MM-yy HH:mm').format(DateTime.now());

      // Date and Method - Small font
      await print2ColumnSmall(formattedDate, paymentMethod);

      // Customer Name - Medium font
      await printer.printCustom("$memberName", 1, 0);

      await printer.printNewLine();
      await print2ColumnSmall('ITEM (QTY)', 'SUBTOTAL');

      if (flatItems != null && flatItems.isNotEmpty) {
        // New Status doc format: flat orderItems array
        for (var item in flatItems) {
          String itemName = item['namaPesanan'] ?? '';
          int dineIn = item['dineInQuantity'] ?? 0;
          int takeAway = item['takeAwayQuantity'] ?? 0;
          int harga = item['harga'] ?? 0;

          int optionsAdj = 0;
          final List<dynamic> selectedOpts = item['selectedOptions'] ?? [];
          for (var opt in selectedOpts) {
            optionsAdj += (opt['priceAdjustment'] ?? 0) as int;
          }
          int effectivePrice = harga + optionsAdj;

          Future<void> printItemLine(String name, int qty) async {
            String displayName = name;
            if (displayName.length > 20) {
              displayName = "${displayName.substring(0, 20)}..";
            }
            int subtotal = effectivePrice * qty;
            await print2ColumnSmall("$displayName($qty)", subtotal.toString());

            for (var opt in selectedOpts) {
              String optName = opt['optionName'] ?? '';
              int adj = opt['priceAdjustment'] ?? 0;
              String optPrice = adj > 0 ? '+$adj' : '';
              await print2ColumnSmall('  + $optName', optPrice);
            }
            final String? note = item['customerNote'];
            if (note != null && note.isNotEmpty) {
              await printer.printCustom('  * $note', 1, 0);
            }
          }

          if (dineIn > 0) {
            await printItemLine(itemName, dineIn);
          }
          if (takeAway > 0) {
            await printItemLine("$itemName (bgks)", takeAway);
          }
        }

        // Print packing fee if applicable for flatItems format
        final int takeAwayFee = (data['takeAwayFee'] ?? 0) is num
            ? (data['takeAwayFee'] as num).toInt()
            : 0;
        if (takeAwayFee > 0) {
          await print2ColumnSmall('Bungkus', takeAwayFee.toString());
        }
      } else if (legacyOrders != null) {
        // Legacy format: orders[].items[]
        for (var order in legacyOrders) {
          final List<dynamic> items = order['items'] ?? [];
          for (var item in items) {
            String itemName = item['namaPesanan'] ?? '';
            int dineIn = item['dineInQuantity'] ?? 0;
            int takeAway = item['takeAwayQuantity'] ?? 0;
            int harga = item['harga'] ?? 0;
            int totalQty = dineIn + takeAway;

            int optionsAdj = 0;
            final List<dynamic> selectedOpts = item['selectedOptions'] ?? [];
            for (var opt in selectedOpts) {
              optionsAdj += (opt['priceAdjustment'] ?? 0) as int;
            }
            int effectivePrice = harga + optionsAdj;
            int subtotal = effectivePrice * totalQty;

            if (itemName.length > 15) {
              itemName = "${itemName.substring(0, 15)}..";
            }
            await print2ColumnSmall("$itemName($totalQty)", subtotal.toString());

            for (var opt in selectedOpts) {
              String optName = opt['optionName'] ?? '';
              int adj = opt['priceAdjustment'] ?? 0;
              String optPrice = adj > 0 ? '+$adj' : '';
              await print2ColumnSmall('  + $optName', optPrice);
            }
            final String? note = item['customerNote'];
            if (note != null && note.isNotEmpty) {
              await printer.printCustom('  * $note', 1, 0);
            }
          }

          int takeAwayFee = order['orderTakeAwayFee'] ?? 0;
          if (takeAwayFee > 0) {
            await print2ColumnSmall('Bungkus', takeAwayFee.toString());
          }
        }
      }

      await printer.printNewLine();

      if (discountAmount > 0) {
        await print2ColumnSmall('Subtotal', 'Rp $originalTotal');
        await print2ColumnSmall('Diskon', '-Rp $discountAmount');
      }

      await printer.printCustom('TOTAL: Rp $finalTotal', 3, 0);
      await _printWifiFooter(showWifi: showWifi, wifiPwd: wifiPwd);
      await printer.printNewLine();
      await printer.printNewLine();
      await printer.printNewLine();
      await printer.printNewLine();

      print('✅ Settled bill receipt reprinted for $memberName');
    } catch (e) {
      print('❌ Error reprinting settled bill: $e');
      printerIsConnected = false;
      if (!_disposed) notifyListeners();
      rethrow;
    }
  }

  Future<void> testPrinter(String invoice) {
    final showWifi = showWifiPasswordOnReceipt;
    final wifiPwd = wifiPassword;
    return _queuePrint(
      () => _testPrinter(invoice, showWifi: showWifi, wifiPwd: wifiPwd),
    );
  }

  Future<void> _testPrinter(
    String invoice, {
    bool showWifi = false,
    String wifiPwd = '',
  }) async {
    await checkIfPrinterIsConnected();
    if (!printerIsConnected) {
      await autoReconnectPrinter();
    }
    if (printerIsConnected) {
      try {
        await Future.delayed(const Duration(milliseconds: 500));
        await _printReceiptHeader(isTest: true);
        await printer.printNewLine();
        await printer.printQRcode('Canteen 375 - Test', 200, 200, 1);
        await _printWifiFooter(showWifi: showWifi, wifiPwd: wifiPwd);
        await printer.printNewLine();
        await printer.printNewLine();
        await printer.paperCut();
      } catch (e) {
        print('❌ Error testing printer: $e');
        printerIsConnected = false;
        if (!_disposed) notifyListeners();
      }
    }
  }

  // Timer Management
  void startTimer(int index, {bool isTakeAway = false}) {
    timer = Timer.periodic(const Duration(milliseconds: 1000), (_) {
      HapticFeedback.heavyImpact();
      if (isTakeAway) {
        pesananList[index].takeAwayQuantity += 10;
      } else {
        pesananList[index].dineInQuantity += 10;
      }
      getTotal();
    });
  }

  void stopTimer() {
    timer?.cancel();
  }

  // Date/Time Utilities
  String getYear() {
    DateTime now = DateTime.now();
    String year = DateFormat('yyyy').format(now);
    return year;
  }

  String getMonth() {
    DateTime now = DateTime.now();
    String month = DateFormat('yyyy-MM').format(now);
    return month;
  }

  String getDate() {
    DateTime now = DateTime.now();
    String date = DateFormat('yyyy-MM-dd').format(now);
    return date;
  }

  // Reset customer number
  Future<void> resetCustomerNumber() async {
    await FirebaseFirestore.instance
        .collection(Col.name('Canteens'))
        .doc('canteen375')
        .collection('Metadata')
        .doc('customerNumber')
        .set({'customerNumber': 0}, SetOptions(merge: true));

    final recentlyServed = await FirebaseFirestore.instance
        .collection(Col.name('Canteens'))
        .doc('canteen375')
        .collection(Col.name('RecentlyServed'))
        .get();

    for (var doc in recentlyServed.docs) {
      await doc.reference.delete();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(flushBasketDraft());
    _basketRevision.dispose();
    for (var sub in _subscriptions) {
      sub.cancel();
    }
    timer?.cancel();
    super.dispose();
  }

  /// Formats two strings to align on the left and right of a single printed line.
  /// Guarantees that the resulting line does not exceed [maxChars], truncating
  /// the left string with '..' if necessary so that it never wraps to a new line.
  static String format2Column({
    required String left,
    required String right,
    int maxChars = 32,
  }) {
    String rightFinal = right;
    if (rightFinal.length > maxChars) {
      rightFinal = rightFinal.substring(0, maxChars);
    }

    int spaceBetween = (left.isNotEmpty && rightFinal.isNotEmpty) ? 1 : 0;
    int maxLeftWidth = maxChars - rightFinal.length - spaceBetween;

    String leftFinal = left;
    if (leftFinal.length > maxLeftWidth) {
      if (maxLeftWidth > 2) {
        leftFinal = "${leftFinal.substring(0, maxLeftWidth - 2).trimRight()}..";
      } else if (maxLeftWidth > 0) {
        leftFinal = leftFinal.substring(0, maxLeftWidth);
      } else {
        leftFinal = "";
      }
    }

    int spaces = maxChars - leftFinal.length - rightFinal.length;
    if (spaces < spaceBetween) spaces = spaceBetween;

    return leftFinal + (" " * spaces) + rightFinal;
  }

  void print2Column(String left, String right, int size) {
    // 58mm thermal printers (e.g. WOYA WP583 / RPP02) have 32 characters per line.
    String fullLine = format2Column(left: left, right: right, maxChars: 32);
    printer.printCustom(fullLine, size, 0);
  }

  Future<void> print2ColumnSmall(String left, String right) async {
    // 58mm thermal printers (e.g. WOYA WP583 / RPP02) have 32 characters per line.
    String fullLine = format2Column(left: left, right: right, maxChars: 32);
    await printer.printCustom(fullLine, 0, 0);
  }

  void printDynamicSize({
    required String left,
    required String right,
    int size = 0, // Default to small
    int fontType = 0, // 0: Normal, 1: Bold (if supported)
  }) {
    // 1. Determine max characters based on font size (for 58mm printers)
    // 58mm printers print 32 chars for size 0 and 1.
    // Size 0 = 32 chars | Size 1 = 32 chars | Size 2 = 21 chars | Size 3 = 14 chars
    int maxChars;
    switch (size) {
      case 0:
        maxChars = 32;
        break;
      case 1:
        maxChars = 32;
        break;
      case 2:
        maxChars = 21;
        break;
      case 3:
        maxChars = 14;
        break;
      default:
        maxChars = 32;
    }

    String line = format2Column(left: left, right: right, maxChars: maxChars);
    printer.printCustom(line, size, 0);
  }
}
