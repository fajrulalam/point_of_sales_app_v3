import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:point_of_sales_app_v3/Services/TestingModeService.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:point_of_sales_app_v3/Models/Member.dart';
import 'package:point_of_sales_app_v3/Services/DatabaseHelper.dart';

class MemberService {
  static final MemberService instance = MemberService._init();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;

  static const _memberCacheFreshness = Duration(minutes: 3);
  int _cacheGeneration = 0;
  Future<void> _cacheWrites = Future.value();
  Future<void> _cacheTransition = Future.value();
  Future<void>? _syncFuture;

  MemberService._init() {
    // Listen for testing mode changes to clear local cache and re-fetch
    Col.testingMode.addListener(_handleModeChange);
  }

  void _handleModeChange() {
    final generation = ++_cacheGeneration;
    _syncFuture = null;
    _cacheTransition =
        _writeCache(generation, () => _dbHelper.replaceMembers([]));
    unawaited(initializeCache());
  }

  Future<void> _writeCache(int generation, Future<void> Function() write) {
    final result = _cacheWrites.then((_) async {
      if (generation == _cacheGeneration) await write();
    });
    _cacheWrites = result.catchError((Object error) {
      print('⚠️ Members cache write failed: $error');
    });
    return result;
  }

  // A fresh SQLite cache is ready to use while the rest of Home loads.
  Future<void> initializeCache() async {
    final generation = _cacheGeneration;
    try {
      // Wait for authentication if not ready
      int authAttempts = 0;
      while (FirebaseAuth.instance.currentUser == null && authAttempts < 5) {
        await Future.delayed(const Duration(milliseconds: 1000));
        authAttempts++;
      }

      if (FirebaseAuth.instance.currentUser != null) {
        await _refreshCacheIfStale(_memberCacheFreshness, generation);
      }
    } catch (e) {
      print('❌ Error initializing members cache: $e');
    }
  }

  // Fetch all members from Firestore and update local cache
  Future<void> fetchAndCacheMembers() async {
    if (_syncFuture != null) return _syncFuture!;
    final generation = _cacheGeneration;
    final collection = _firestore.collection(Col.name('Members'));
    final sync = _fetchAndCacheMembersImpl(collection, generation);
    _syncFuture = sync;
    try {
      await sync;
    } finally {
      if (identical(_syncFuture, sync)) _syncFuture = null;
    }
  }

  Future<void> _fetchAndCacheMembersImpl(
    CollectionReference<Map<String, dynamic>> collection,
    int generation,
  ) async {
    final snapshot =
        await collection.get(const GetOptions(source: Source.server));
    await _writeCache(
        generation,
        () => _dbHelper.replaceMembers(
              snapshot.docs
                  .map((doc) => Member.fromFirestore(doc.id, doc.data())),
              syncedAt: DateTime.now(),
            ));
  }

  // Get members from local cache
  Future<List<Member>> getCachedMembers() async {
    return searchCachedMembers('');
  }

  // Search members in local cache
  Future<List<Member>> searchCachedMembers(String query) async {
    final generation = _cacheGeneration;
    await _cacheTransition;
    if (generation != _cacheGeneration) return [];
    final members = await (query.isEmpty
        ? _dbHelper.getAllMembers()
        : _dbHelper.searchMembers(query));
    return generation == _cacheGeneration ? members : [];
  }

  // Update a single member in cache (used when adding a member)
  Future<void> updateSingleMemberCache(Member member) async {
    await _writeCache(_cacheGeneration, () => _dbHelper.insertMember(member));
  }

  // Get a member by ID (from local cache first, then Firestore fallback)
  Future<Member?> getMemberById(String id) async {
    final generation = _cacheGeneration;
    final collection = _firestore.collection(Col.name('Members'));
    try {
      await _cacheTransition;
      if (generation != _cacheGeneration) return null;
      final cachedMember = await _dbHelper.getMemberById(id);
      if (generation != _cacheGeneration) return null;
      if (cachedMember != null) return cachedMember;

      // Fallback to Firestore by document ID
      final doc = await collection.doc(id).get();
      if (generation != _cacheGeneration) return null;
      if (doc.exists && doc.data() != null) {
        final member = Member.fromFirestore(doc.id, doc.data()!);
        await _writeCache(generation, () => _dbHelper.insertMember(member));
        return generation == _cacheGeneration ? member : null;
      }

      // Fallback to Firestore by custom memberId field
      final query =
          await collection.where('memberId', isEqualTo: id).limit(1).get();
      if (generation == _cacheGeneration && query.docs.isNotEmpty) {
        final firstDoc = query.docs.first;
        final member = Member.fromFirestore(firstDoc.id, firstDoc.data());
        await _writeCache(generation, () => _dbHelper.insertMember(member));
        return generation == _cacheGeneration ? member : null;
      }
    } catch (e) {
      print('❌ Error getting member by id ($id): $e');
    }
    return null;
  }

  // Force sync (manually triggered)
  Future<void> forceSync() async {
    await fetchAndCacheMembers();
  }

  /// Refreshes the local member cache from Firestore **without blocking** the caller.
  /// Runs only if [members_last_sync] is missing or older than [minInterval].
  /// Safe to call when opening order confirmation; overlaps with user filling the form.
  void scheduleMembersCacheRefreshIfStale({
    Duration minInterval = _memberCacheFreshness,
  }) {
    unawaited(_refreshCacheIfStale(minInterval, _cacheGeneration));
  }

  Future<void> _refreshCacheIfStale(
    Duration minInterval,
    int generation,
  ) async {
    try {
      await _cacheTransition;
      final lastStr = await _dbHelper.getMetadata('members_last_sync');
      final last = lastStr == null ? null : DateTime.tryParse(lastStr);
      final age = last == null ? null : DateTime.now().difference(last);
      if (age != null && !age.isNegative && age < minInterval) return;
      if (generation != _cacheGeneration) return;
      await fetchAndCacheMembers();
    } catch (e) {
      print('⚠️ Background members refresh failed: $e');
    }
  }
}
