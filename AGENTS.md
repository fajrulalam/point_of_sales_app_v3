# Device & Runtime Context — Canteen 375 POS (`point_of_sales_app_v3`)

> **MANDATORY AGENT DIRECTIVE**: Read and enforce every constraint in this file whenever designing, writing, refactoring, or reviewing code in this repository. Performance, memory footprint, and slow-network resilience are hard functional requirements, not optional polish.

## 1. Target Runtime Environment

| Dimension | Specification & Operational Reality |
| :--- | :--- |
| **Device** | **Xiaomi Redmi Pad 2** (Android tablet) |
| **Memory** | **4 GB total RAM** shared across Android OS, Google Play Services, Bluetooth stack, and this Flutter app. `android/app/src/main/AndroidManifest.xml` sets `android:largeHeap="true"` and `android:launchMode="singleTask"`, and `BasketPersistenceService` recovers drafts after OS process kills — treat these strictly as last-resort crash guards, never as headroom for high RAM usage. |
| **Network** | **Slow, high-latency, intermittently degraded Wi-Fi**. Never assume fast round trips or reliable connectivity to Cloud Firestore, Firebase Realtime Database, or Firebase Storage. |
| **Peripheral** | **Bluetooth 58 mm thermal receipt printer** (`blue_thermal_printer`: 32 chars/line at font size 0/1; 384 px raster width). Serial Bluetooth I/O is slow and disconnects when the tablet sleeps or switches apps. |
| **Workload** | **High-volume canteen POS**. Rapid back-to-back orders during rush hours. **Every millisecond counts**: added UI frames, extra network round trips, or blocking peripheral waits directly degrade queue throughput. |

---

## 2. Hard Engineering Rules by Critical Flow

### A. Putting Items in the Basket (Tap -> Cart Update)
- **MUST be instantaneous (<16 ms response, zero network I/O)**:
  - Basket additions, quantity increments/decrements, and option changes (`HomeController.addToOrder`, `incrementDineIn`, `incrementTakeAway`, `updateOrderOptions`) MUST check availability synchronously against the local in-memory cache (`InventoryService().checkCachedOrderAvailability`, `checkPesananAvailability`, `getMaxServings`) fed by `InventoryService().watchOrderingInventory()`.
  - **NEVER** call `refreshInventoryCache()` or any `await`ed Firestore `.get()` during menu tap, grid scroll, option sheet open, or cart quantity changes.
- **Keep secondary syncs non-blocking**:
  - `LiveBasketService` (RTDB customer display) MUST remain debounced and fire-and-forget.
  - `BasketPersistenceService` (local `SharedPreferences` draft save) MUST stay lightweight and never block tap handlers.
- **Minimize widget rebuild scope**:
  - Use `const` constructors, lazy builders (`GridView.builder`, `ListView.builder`), and targeted state updates so tapping an item does not rebuild unrelated panels or re-run expensive lookups on every frame.

### B. Stock Checking (Basket) vs. Authoritative Stock Deduction (Confirm / Edit)
- **Basket stage (fast local validation)**:
  - Validate menu + selected option ingredients synchronously against `InventoryService` cache so cashiers get immediate shortage/warning feedback with zero Wi-Fi delay.
- **Confirm / Edit stage (authoritative transactional deduction)**:
  - Authoritative stock deductions and edit deltas MUST execute inside an idempotent Firestore `runTransaction` (using `Canteens/canteen375/Orders/{operationId}` and `orderRevision` checks on edits), reading current stock docs before applying coalesced `StockDelta` writes.
  - **AVOID full-collection pre-fetches** (`refreshInventoryCache()`) before confirm/edit transactions unless legacy name-only ingredient references actually need ID resolution. Follow the `InventoryService.orderHasLegacyInventoryReferences(...)` guard in `OrderConfirmationService._runIdempotentSaleTransaction`; do **not** introduce new unconditional `refreshInventoryCache()` calls before transactions (and migrate away from existing ones such as `EditOrderService._processEditOrderTransactional` when modifying those paths).
  - Keep transaction read sets minimal (only the referenced inventory doc IDs plus required order/member/voucher docs) so slow Wi-Fi retries stay fast and contention-free.
  - Route all inventory-affecting flows (checkout, open bills, self-orders, order edits) through `InventoryService` aggregation and `StockDelta` helpers so basket warnings and transactional deductions never diverge.

### C. Confirming Orders & Editing Orders
- **Minimize network round trips**:
  - Never add sequential pre-flight or post-commit Firestore reads/writes when independent reads can be batched (`Future.wait`), derived from local cache (`DatabaseHelper` SQLite / `InventoryService` stream), or folded into the transaction.
  - Keep operations idempotent (`operationId`) so slow-Wi-Fi retries and accidental double-taps cannot double-deduct stock or create duplicate sales.
- **Unblock the cashier immediately after commit**:
  - As soon as the authoritative Firestore commit completes, dismiss the loader, clear/reset basket state, and transition the UI to ready/success state.
  - Never block dialog dismissal or next-customer readiness on secondary side effects (Bluetooth printing, analytics/voucher finalization).
- **Offline-safe UI rendering**:
  - Keep `GoogleFonts.config.allowRuntimeFetching = false` (`lib/main.dart`) and bundle required font weights locally so slow/offline Wi-Fi never stalls text layout or dialog opening.

### D. Bluetooth Thermal Receipt Printing
- **Treat `blue_thermal_printer` as slow, failure-prone peripheral I/O**:
  - Serialize print jobs through `HomeController.printReceipt` (queued via `_receiptPrintQueue`) so concurrent receipts never interleave bytes.
  - Trigger printing **fire-and-forget (`unawaited`) after** the Firestore transaction commits, **using an immutable snapshot** of `PesananObject` items taken before the live basket is cleared (as done in `OrderConfirmationService`'s transactional paths).
  - **NEVER** `await printReceipt(...)` before closing the loader or finishing checkout/edit UI transitions, and **NEVER** let a printer timeout/disconnect throw an error that masks or rolls back a committed sale.
  - Respect 58 mm formatting limits (32 chars/line at size 0/1; 384 px raster width) and avoid redundant per-receipt image decoding/re-encoding on the UI thread when touching `_printReceiptHeader` or receipt builders.

### E. 4 GB RAM & Main-Isolate Budget (Flutter / Android)
- **Bound decoded image memory**:
  - Always specify `memCacheWidth` / `memCacheHeight` (or `cacheWidth` / `cacheHeight`) sized to the rendered widget on `CachedNetworkImageProvider` / `CachedNetworkImage` / `Image` (as in `AddOrEditMenu.dart`; fix unbounded image providers like `MenuGridWidget` when touching them). Never decode full-resolution photos into Flutter's `ImageCache`.
- **Prevent leaks & duplicate listeners**:
  - Always cancel every `StreamSubscription`, `Timer`, and remove/dispose every `TextEditingController` and `ChangeNotifier` listener in `dispose()`.
  - Reuse global caches/streams (`InventoryService` stream, `DatabaseHelper` SQLite cache for `members`/`rules`, `SharedPreferences`) instead of creating duplicate Firestore `.snapshots()` subscriptions or duplicating large collections in Dart memory.
- **Keep heavy work off interactive frames**:
  - Never run large XLSX/CSV/PDF exports, bitmap conversions, or big JSON decodes synchronously inside `build()` or tap handlers; offload or chunk heavy processing (`compute` / isolates / async batches).

---

## 3. Pre-Change Agent Verification Checklist

Before finalizing any code change, verify against the diff:
1. **Hot-path network check**: Do basket add/increment/option/UI-open paths remain 100% free of awaited network calls?
2. **Round-trip check**: Did confirm/edit flows gain any avoidable Firestore reads, full-collection `refreshInventoryCache()` calls, or sequential awaits?
3. **Stock integrity & speed**: Does basket checking use synchronous `InventoryService` cache while confirm/edit uses minimal-read idempotent transactional `StockDelta` writes?
4. **Printer isolation**: Is Bluetooth printing queued, snapshotted, non-blocking (`unawaited`), and failure-isolated after Firestore commit?
5. **4 GB RAM hygiene**: Are images dimension-bounded (`memCacheWidth`/`memCacheHeight`), listeners/timers disposed, and rebuilds tightly scoped?
