import 'package:flutter_test/flutter_test.dart';
import 'package:point_of_sales_app_v3/Services/InventoryService.dart';

void main() {
  group('InventoryService.nextStockLevel', () {
    test('deducts normally when stock covers the sale', () {
      expect(InventoryService.nextStockLevel(10, -4), 6);
    });

    test('stops at zero when the sale exceeds stock', () {
      expect(InventoryService.nextStockLevel(3, -5), 0);
    });

    test('an exact sale of all remaining stock leaves zero', () {
      expect(InventoryService.nextStockLevel(5, -5), 0);
    });

    test('a restock adds on top of current stock', () {
      expect(InventoryService.nextStockLevel(2, 8), 10);
    });

    test('a legacy negative balance counts as zero before a restock', () {
      expect(InventoryService.nextStockLevel(-6, 10), 10);
    });

    test('a legacy negative balance stays at zero after a sale', () {
      expect(InventoryService.nextStockLevel(-6, -2), 0);
    });

    test('zero stock with no movement stays at zero', () {
      expect(InventoryService.nextStockLevel(0, 0), 0);
    });
  });
}
