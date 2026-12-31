import 'dart:typed_data';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'storage.dart';
import 'party_search.dart';
import 'sync_plan.dart';
import 'financial.dart';
import 'offline.dart';
import 'offline_catalog.dart';
import 'offline_projection.dart';
import 'offline_grace.dart';
import 'sync_reminders.dart';

typedef Json = Map<String, dynamic>;
const defaultApiBaseUrl = 'https://api-deenbook.runasp.net';

class ApiFailure implements Exception {
  ApiFailure(this.message, {this.status, this.serverUnavailable = false, this.completed = 0});
  final int completed;
  bool get rejected => const [400, 404, 409, 413, 415, 422].contains(status);
  // Only a record-specific failure can be bypassed safely. A device-wide
  // network failure, rate limit or invalid session stops this attempt.
  bool get recordFailure => rejected || status == 500 ||
      (status == null && !serverUnavailable);
  final String message;
  final int? status;
  final bool serverUnavailable;
  // Only a definitive validation rejection may unlock a new request.
  // In particular, a 429 leaves the original operation in the durable queue.
  bool get uncertain => !rejected || status == 409;
  @override
  String toString() => message;
  factory ApiFailure.from(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    String? message;
    if (data is Map && status != null && status < 500) {
      final errors = data['errors'];
      if (errors is Map) {
        message = errors.values.expand((e) => e is List ? e : [e]).join('\n');
      }
      if (errors is List) message = errors.join('\n');
      if (message?.trim().isEmpty == true) message = null;
      for (final key in ['message', 'detail', 'title']) {
        final value = data[key];
        if (message == null && value is String && value.trim().isNotEmpty) {
          message = value;
        }
      }
    }
    final tlsFailure =
        e.type == DioExceptionType.badCertificate ||
        [
          'handshakeexception',
          'certificate_verify_failed',
        ].any((part) => '${e.error}'.toLowerCase().contains(part));
    final connectionFailure = switch (e.type) {
      DioExceptionType.connectionError ||
      DioExceptionType.connectionTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.sendTimeout => true,
      _ => tlsFailure,
    };
    return ApiFailure(
      (message?.trim().isNotEmpty == true ? message : null) ??
          switch (status) {
            401 => 'بيانات الدخول غير صحيحة أو انتهت الجلسة.',
            403 => 'تعذّر الوصول. تحقق من حالة الاشتراك.',
            404 =>
              'مسار الخدمة غير متاح. تواصل مع الإدارة للتحقق من رابط التطبيق.',
            409 => 'تعارض في الحفظ. تحقق من كشف الحساب قبل إنشاء حركة جديدة.',
            429 => 'محاولات كثيرة. انتظر قليلاً ثم حاول مجدداً.',
            int code when code >= 500 =>
              'خادم الخدمة غير متاح حالياً. حاول بعد قليل.',
            int code when code >= 300 && code < 400 =>
              'عنوان الخدمة يحتاج إلى تحديث. تواصل مع الإدارة.',
            null when tlsFailure =>
              'تعذّر إنشاء اتصال آمن بالخادم. تواصل مع الإدارة.',
            null => switch (e.type) {
              DioExceptionType.connectionTimeout ||
              DioExceptionType.receiveTimeout ||
              DioExceptionType.sendTimeout =>
                'انتهت مهلة انتظار الخادم. حاول بعد قليل.',
              DioExceptionType.cancel => 'أُلغي الطلب.',
              _ =>
                'تعذّر الوصول إلى خادم الخدمة. قد تكون الخدمة غير متاحة أو الاتصال بها محجوباً. حاول لاحقاً.',
            },
            _ => 'تعذّر إتمام الطلب. حاول مجدداً.',
          },
      status: status,
      serverUnavailable: status == null ? connectionFailure : status >= 500,
    );
  }
}

String validateBaseUrl(String raw, {bool release = kReleaseMode}) {
  final u = Uri.tryParse(raw.trim());
  if (u == null ||
      !['https', 'http'].contains(u.scheme) ||
      u.host.isEmpty ||
      u.userInfo.isNotEmpty ||
      u.hasQuery ||
      u.hasFragment) {
    throw const FormatException(
      'اضبط API_BASE_URL على رابط HTTPS صالح للخادم.',
    );
  }
  if (release && u.scheme != 'https') {
    throw const FormatException(
      'إصدار التطبيق النهائي يحتاج رابط HTTPS. فعّل HTTPS على الاستضافة ثم أعد بناء التطبيق.',
    );
  }
  var path = u.path.replaceAll(RegExp(r'/+$'), '');
  // Every endpoint already starts with /api. Accept common copied URL forms
  // without producing /api/api, including the punctuation in a pasted link.
  path = path.replaceFirst(RegExp(r'/api\.?$', caseSensitive: false), '');
  return u.replace(path: path).toString();
}

Json _responseObject(dynamic data) {
  if (data is Map<String, dynamic>) return data;
  // Local projections can rebuild a JSON object as Map<dynamic, dynamic>.
  // Accept string-keyed objects without accepting arrays, HTML or null.
  if (data is Map && data.keys.every((key) => key is String)) {
    return Map<String, dynamic>.from(data);
  }
  throw ApiFailure(
    'استجابة الخادم غير صالحة. تواصل مع الإدارة للتحقق من الخدمة.',
  );
}

class Api {
  Api(this.storage, {Dio? client, String? baseUrl})
    : dio =
          client ??
          Dio(
            BaseOptions(
              baseUrl: validateBaseUrl(
                baseUrl ??
                    const String.fromEnvironment(
                      'API_BASE_URL',
                      defaultValue: defaultApiBaseUrl,
                    ),
              ),
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 25),
              sendTimeout: const Duration(seconds: 25),
              followRedirects: false,
            ),
          );
  final Storage storage;
  final Dio dio;
  late OfflineVault offlineVault = OfflineVault(storage);
  void _bindReader(String? user) {
    if (offlineVault.reader != (user ?? '')) {
      offlineVault = OfflineVault(storage, reader: user ?? '');
    }
  }
  late final OfflineCatalog offlineCatalog = OfflineCatalog(storage);
  int _catalogCacheVersion = 0;
  String? _shopId;
  String? _verifiedOwnerId;
  String? _verifiedUserId;
  DateTime? _verifiedAt;
  DateTime? _maxObservedAt;
  DateTime? _monotonicBase;
  final Stopwatch _graceWatch = Stopwatch();
  bool _clockUntrusted = false;
  DateTime _effectiveNow() {
    final wall = DateTime.now().toUtc();
    final running = _monotonicBase?.add(_graceWatch.elapsed);
    if (running != null && running.isAfter(wall)) return running;
    return wall;
  }
  void _startGraceClock(DateTime base) {
    _monotonicBase = base;
    _graceWatch..reset()..start();
  }
  Future<void> observeOfflineClock() async {
    final verified = _verifiedAt;
    if (verified == null) return;
    final now = DateTime.now().toUtc();
    final previous = _maxObservedAt;
    if (previous != null && now.isBefore(previous.subtract(const Duration(minutes: 2)))) {
      _clockUntrusted = true;
    }
    final effective = _effectiveNow();
    if (previous != null && !_clockUntrusted && effective.difference(previous) < const Duration(minutes: 2)) return;
    _maxObservedAt = previous == null || effective.isAfter(previous) ? effective : previous;
    final generation = _generation;
    final observed = _maxObservedAt!;
    final locked = _clockUntrusted;
    await _write(() async {
      if (generation != _generation || _verifiedAt != verified) return;
      await storage.write('offline.clock', jsonEncode({
        'verifiedAt': verified.toIso8601String(),
        'observedAt': observed.toIso8601String(),
        'untrusted': locked,
      }));
    });
  }
  DateTime? get verifiedAt => _verifiedAt;
  Json? lastVerifiedStatus;
  String? get verifiedUserId => _verifiedUserId;
  int get offlineGraceDays => OfflineGrace.parseDays(lastVerifiedStatus?['offlineGraceDays']);
  OfflineGrace get grace => OfflineGrace(_verifiedAt, _effectiveNow(),
      days: offlineGraceDays,
      paidUntil: _offlineMode ? DateTime.tryParse('${lastVerifiedStatus?['paidUntil'] ?? ''}') : null,
      clockUntrusted: _clockUntrusted || (_maxObservedAt != null &&
        DateTime.now().toUtc().isBefore(_maxObservedAt!.subtract(const Duration(minutes: 2)))));
  bool get offlineExpired => _verifiedAt != null && grace.expired;
  bool _warming = false;
  void _requireOfflineAccess() {
    if (offlineExpired || (_offlineMode && _verifiedAt == null)) {
      throw ApiFailure('انتهت مدة العمل دون إنترنت. اتصل بالخادم للتحقق والمزامنة.', status: 423);
    }
  }
  Future<int>? _synchronizing;
  int _workerCacheVersion = 0;
  bool _offlineMode = false;
  bool get isOffline => _offlineMode;
  bool get needsLogin => _shopId != null && _refreshExpiry != null &&
      !_refreshExpiry!.isAfter(_effectiveNow());
  static const loginRequired = 'انتهت جلسة الخادم. سجّل الدخول مجددًا بنفس الحساب لمزامنة الحركات المحفوظة.';

  void observeSessionDeadline() {
    if (!needsLogin) return;
    _access = null;
    _setOffline(true);
  }
  VoidCallback? onConnectionChanged;
  String get savedShopId => _shopId ?? '';
  // A locally remembered session can read saved snapshots and queue financial
  // operations, but it cannot perform server-verified administrative writes.
  bool get offlineSession => _offlineMode && _access == null && _shopId != null;

  void _setOffline(bool value) {
    if (_offlineMode == value) return;
    _offlineMode = value;
    onConnectionChanged?.call();
  }

  Future<void> _rememberLiveStatus(Json data) async {
    final id = data['id'];
    if (id is! String || id.isEmpty) return;
    if (_shopId != null && _shopId != id) throw ApiFailure('تغيّر المحل. سجّل الدخول مجدداً.');
    _shopId = id;
    {
      final userId = data['userId'];
      final nextUser = userId is String && userId.isNotEmpty ? userId : null;
      if (_verifiedUserId != null && _verifiedUserId != nextUser) {
        throw ApiFailure('تغيّرت هوية الحساب. سجّل الدخول مجدداً.');
      }
      _verifiedUserId = nextUser;
      _bindReader(nextUser);
      _verifiedAt = DateTime.now().toUtc();
      _clockUntrusted = false;
      _maxObservedAt = null;
      _startGraceClock(_verifiedAt!);
      lastVerifiedStatus = Map<String, dynamic>.from(data);
      _verifiedOwnerId = data['isOwner'] == true && userId is String && userId.isNotEmpty
          ? userId : null;
      await storage.write(
        'offline.identity',
        jsonEncode({
          'shopId': id,
          'ownerId': _verifiedOwnerId,
          'userId': _verifiedUserId,
          'verifiedAt': _verifiedAt!.toIso8601String(),
        }),
      );
      await offlineVault.saveSnapshot(id, '/api/subscription', null, data);
      if (nextUser != null) await offlineVault.cache.prune(legacy: true);
      await observeOfflineClock();
      if (data['active'] == true && data['suspended'] != true) {
        await SyncReminders.schedule(_verifiedAt!, days: offlineGraceDays, expiresAt: OfflineGrace(_verifiedAt, _effectiveNow(), days: offlineGraceDays, paidUntil: DateTime.tryParse('${lastVerifiedStatus?['paidUntil'] ?? ''}')).expiresAt);
      } else { await SyncReminders.cancel(); }
    }
  }

  Future<bool> _restoreOfflineIdentity() async {
    try {
      final raw = await storage.read('offline.identity');
      if (raw == null) return false;
      final identity = jsonDecode(raw) as Map;
      final id = identity['shopId'];
      final verified = DateTime.tryParse('${identity['verifiedAt']}');
      if (id is! String ||
          id.isEmpty ||
          verified == null) {
        return false;
      }
      final status = await offlineVault.readSnapshot(
        id,
        '/api/subscription',
        null,
      );
      final until = status is Map
          ? DateTime.tryParse('${status['paidUntil']}')
          : null;
      if (status is! Map ||
          status['suspended'] == true ||
          until == null ||
          !until.isAfter(DateTime.now().toUtc())) {
        return false;
      }
      _shopId = id;
      lastVerifiedStatus = Map<String, dynamic>.from(status);
      _verifiedAt = verified.toUtc();
      _clockUntrusted = false;
      _maxObservedAt = _verifiedAt;
      final clockRaw = await storage.read('offline.clock');
      if (clockRaw != null) {
        try {
          final savedClock = jsonDecode(clockRaw) as Map;
          if (savedClock['verifiedAt'] == _verifiedAt!.toIso8601String()) {
            _maxObservedAt = DateTime.tryParse('${savedClock['observedAt']}')?.toUtc() ?? _verifiedAt;
            _clockUntrusted = savedClock['untrusted'] == true;
          }
        } catch (_) { _clockUntrusted = true; }
      }
      final wall = DateTime.now().toUtc();
      _startGraceClock(_maxObservedAt!.isAfter(wall) ? _maxObservedAt! : wall);
      await observeOfflineClock();
      final userId = identity['userId'] ?? status['userId'];
      _verifiedUserId = userId is String && userId.isNotEmpty && status['userId'] == userId ? userId : null;
      _bindReader(_verifiedUserId);
      final ownerId = identity['ownerId'];
      _verifiedOwnerId = ownerId is String && ownerId.isNotEmpty &&
          status['isOwner'] == true && status['userId'] == ownerId
          ? ownerId : null;
      _setOffline(true);
      if (!offlineExpired) await SyncReminders.schedule(_verifiedAt!, days: offlineGraceDays, expiresAt: OfflineGrace(_verifiedAt, _effectiveNow(), days: offlineGraceDays, paidUntil: DateTime.tryParse('${lastVerifiedStatus?['paidUntil'] ?? ''}')).expiresAt);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<Json>> pendingWorkerDeletes() =>
      offlineVault.readWorkerDeletes(savedShopId, _verifiedOwnerId);

  Future<List<Json>> currentOutbox() async => (await offlineVault.readOutbox(savedShopId))
      .where((entry) => _verifiedUserId != null && entry['userId'] == _verifiedUserId).toList();

  Future<int> legacyPendingCount() async => (await offlineVault.readOutbox(savedShopId))
      .where((entry) => entry['userId'] == null).length;

  Future<List<Json>> pendingWorkerRenames() => offlineVault.readWorkerRenames(savedShopId, _verifiedOwnerId);

  Future<Json> renameWorker(String id, String expected, String name) async {
    final shop = _shopId;
    final owner = _verifiedOwnerId;
    final generation = _generation;
    if (shop == null || owner == null || !signedIn || id.isEmpty || id.contains('/') || name.trim().isEmpty || name.length > 160) {
      throw ApiFailure('تعذّر التحقق من بيانات العامل وصلاحيات صاحب المحل.');
    }
    _requireOfflineAccess();
    // Only queue if the deployed API advertises conflict-aware rename support.
    if (lastVerifiedStatus?['offlineWorkerRenameVersion'] != 1) {
      return _responseObject(await request('PUT', '/api/workers/$id/name', body: {'name': name}));
    }
    await offlineVault.queueWorkerRename(shop, owner, id, expected, name);
    if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
    // A single sync loop performs all administrative writes; never race it.
    return {'queued': true};
  }
  Future<void> discardWorkerRename(String id) async {
    final shop = _shopId; final owner = _verifiedOwnerId;
    if (shop == null || owner == null) throw ApiFailure('صاحب المحل فقط');
    if (_synchronizing != null) throw ApiFailure('انتظر انتهاء المزامنة أولاً.');
    await offlineVault.confirmWorkerRename(shop, owner, id, '', discard: true);
  }

  Future<List<Json>> pendingCatalog() => offlineCatalog.pending(savedShopId, _verifiedUserId);

  Future<List<Json>> _catalogItems(String collection) async => OfflineCatalog.overlay(
      collection, await offlineVault.indexedItems(savedShopId, collection), await pendingCatalog());

  Future<Json?> _catalogParty(String id) async {
    for (final collection in ['/api/customers','/api/suppliers']) {
      for (final row in await _catalogItems(collection)) {
        if ('${row['id']}' == id) return {...row, 'kind':collection == '/api/customers' ? 'Customer' : 'Supplier'};
      }
    }
    return null;
  }

  Future<dynamic> _queueCatalog(String method, String path, Object? body) async {
    final user = _verifiedUserId;
    final shop = _shopId;
    if (user == null || shop == null) throw ApiFailure('تحقق من الحساب أولاً');
    final generation = _generation;
    final data = body is Map ? Map<String,dynamic>.from(body) : <String,dynamic>{};
    if ((path == '/api/workers' || path.endsWith('/void')) && _verifiedOwnerId != user) throw ApiFailure('هذه العملية متاحة للمالك فقط.');
    if (path == '/api/workers') {
      final cached = await offlineVault.readSnapshot(shop,path,null);
      if (cached is! Map) throw ApiFailure('حمّل قائمة العاملين أولاً.');
      final projected = (await _withLocalMovements(path,null,cached)) as Map;
      final active = (projected['workers'] as List).where((w)=>w is Map && w['enabled']==true).toList();
      if (active.length >= 2) throw ApiFailure('يمكن إضافة عاملين اثنين فقط.');
      if (active.any((w)=>w['phoneNumber']==data['phoneNumber'])) throw ApiFailure('رقم الجوال مستخدم.');
    }
    if (path.startsWith('/api/transactions/')) {
      final id = path.split('/')[3];
      final rows = await offlineVault.indexedItems(shop, '/api/transactions');
      final matches = rows.where((r) => '${r['id']}' == id);
      if (matches.isEmpty || matches.first['voidedAt'] != null) throw ApiFailure('حمّل الحركة من الخادم أولاً.');
      if (path.endsWith('/confirm') && matches.first['pendingConfirmation'] != true) throw ApiFailure('الحوالة ليست بانتظار التأكيد.');
    }
    if (method=='PATCH' && _verifiedOwnerId!=user) throw ApiFailure('تعديل سقف الدين للمالك فقط.');
    Json? expected;
    if (path == '/api/settings') {
      if (_verifiedOwnerId != user) throw ApiFailure('تعديل إعدادات المحل متاح للمالك فقط.');
      final cached = await offlineVault.readSnapshot(shop,path,null);
      if (cached is! Map) throw ApiFailure('حمّل إعدادات المحل أولاً.');
      expected = Map<String,dynamic>.from(cached);
      for(final record in await pendingCatalog()) {
        if(record['collection']==path) expected = OfflineCatalog.project(record,expected);
      }
      expected = {for(final f in ['name','ownerName','phone','collectionAccounts']) f:expected![f]};
    } else if (method != 'POST') {
      final id = path.split('/')[3];
      if (path.startsWith('/api/products')) {
        for (final row in await _catalogItems('/api/products')) { if ('${row['id']}' == id) expected = row; }
      } else {
        expected = await _catalogParty(id);
        if (expected == null) {
          final cached = await offlineVault.readSnapshot(shop, '/api/parties/$id', null);
          if (cached is Map) expected = Map<String,dynamic>.from(cached);
        }
      }
      if (expected == null) throw ApiFailure('حمّل بيانات السجل أولاً.');
      final rejected = (await pendingCatalog()).where((r) =>
          r['entityId'] == id && r['lastError'] != null);
      if (rejected.isNotEmpty && (method != 'PUT' ||
          !['POST','PUT'].contains(rejected.first['method']))) {
        throw ApiFailure('راجع التعديل المرفوض في مركز المزامنة أولاً.');
      }
      // Send only editable fields; defaults are explicit for older cached rows.
      expected = path.startsWith('/api/products') ? {
        for (final f in ['name','unit','category','salePrice','purchasePrice','pricingMode']) f:expected![f],
      } : {
        'kind':expected['kind'],
        for (final f in ['name','nickname','phone','alternatePhone','alternateContact','representative','category','deliveryDays','acceptedMethods','paymentSchedule']) f:expected![f] ?? '',
        'openingBalance':expected['openingBalance'] ?? 0, 'creditLimit':expected['creditLimit'],
      };
    }
    if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
    final record = await offlineCatalog.enqueue(shop,user,method,path,data,expected);
    if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
    if (path == '/api/workers' || path.startsWith('/api/transactions/')) return {'queued':true, 'id':record['entityId']};
    return {...OfflineCatalog.project(record,expected), 'queued':true};
  }

  Future<void> retryRejected(String operationId, {required bool catalog}) async {
    final actor = _verifiedUserId, shop = _shopId;
    if (_synchronizing != null) throw ApiFailure('انتظر انتهاء المزامنة.');
    if (actor == null || shop == null) throw ApiFailure('تحقق من الحساب أولاً.');
    _requireOfflineAccess();
    if (catalog) {
      await offlineCatalog.retry(shop,actor,operationId);
    } else {
      await offlineVault.retryRejected(shop,actor,operationId);
    }
  }

  Future<void> discardRejectedCatalog(String operationId) async {
    if (_synchronizing != null) throw ApiFailure('انتظر انتهاء المزامنة.');
    final actor = _verifiedUserId, shop = _shopId;
    if (actor == null || shop == null) throw ApiFailure('تحقق من الحساب أولاً.');
    final records = await pendingCatalog();
    final matches = records.where((r)=>r['operationId']==operationId);
    if (matches.isEmpty || matches.first['lastError']==null) throw ApiFailure('يمكن إلغاء الطلب المرفوض فقط.');
    final row = matches.first, entity = '${matches.first['entityId']}';
    if (records.any((r)=>r['entityId']==entity && r['operationId']!=operationId && '${r['savedAt']}'.compareTo('${row['savedAt']}')>=0)) {
      throw ApiFailure('توجد تعديلات لاحقة تعتمد على هذا الطلب. تواصل مع الدعم.');
    }
    for(final tx in await currentOutbox()) {
      final body = tx['body'] as Map;
      if ('${body['partyId']}'==entity || ((body['items'] as List?) ?? []).whereType<Map>().any((i)=>'${i['productId']}'==entity)) {
        throw ApiFailure('توجد حركة مالية مرتبطة بالطلب؛ لا يمكن إلغاؤه تلقائياً.');
      }
    }
    await offlineCatalog.acknowledge(shop,actor,operationId);
  }

  Future<int> pendingCount() async =>
      (await currentOutbox()).length +
      (await pendingWorkerDeletes()).length + (await pendingWorkerRenames()).length + (await pendingCatalog()).length;

  /// Only a server-verified owner may enqueue a deletion. The immutable
  /// worker ID, not the reusable phone number, is the retry key.
  Future<Json> deleteWorker(String workerId, String workerName) async {
    final shop = _shopId;
    final owner = _verifiedOwnerId;
    final generation = _generation;
    if (shop == null || owner == null || !signedIn || workerId.isEmpty ||
        workerId.contains('/')) {
      throw ApiFailure('اتصل بالإنترنت بحساب صاحب المحل للتحقق من الصلاحية.');
    }
    _requireOfflineAccess();
    await offlineVault.queueWorkerDelete(shop, owner, workerId, workerName);
    if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
    if (isOffline || _access == null) return {'queued': true};
    try {
      await _sendWorkerDelete(shop, owner, workerId, generation);
      return {'queued': false};
    } on ApiFailure catch (e) {
      if (generation != _generation) rethrow;
      if (e.status == null || e.status! >= 500 || e.status == 409 || e.status == 429) {
        await offlineVault.recordWorkerDeleteError(shop, owner, workerId, e.message);
        return {'queued': true};
      }
      // A definitive rejection of a NEW online action is not a deletion.
      // Previously queued deletes are handled by synchronize and retained.
      await offlineVault.cancelWorkerDelete(shop, owner, workerId);
      rethrow;
    }
  }

  Future<void> _sendWorkerDelete(String shop, String owner,
      String workerId, int generation) async {
    if (_generation != generation || _shopId != shop || _verifiedOwnerId != owner) {
      throw ApiFailure('تغيّرت جلسة الدخول.');
    }
    await request('DELETE', '/api/workers/${Uri.encodeComponent(workerId)}', forceOnline: true);
    // Even if the user switches accounts immediately after the HTTP response,
    // acknowledgement belongs only to the original owner's durable queue.
    _workerCacheVersion++;
    await offlineVault.confirmWorkerDelete(shop, owner, workerId);
    await offlineVault.confirmWorkerRename(shop, owner, workerId, '', discard: true);
  }

  Future<Json> localReport(String path, Json? query) async {
    final shop = savedShopId;
    final customers = await offlineVault.indexedItems(shop,'/api/customers');
    final suppliers = await offlineVault.indexedItems(shop,'/api/suppliers');
    final parties = {for(final p in [...customers,...suppliers]) '${p['id']}':p};
    final supplierIds = suppliers.map((p)=>'${p['id']}').toSet();
    final rows = (await offlineVault.indexedItems(shop,'/api/transactions')).where((e)=>isConfirmedEntry(e) && OfflineProjection.isInsideDate(e,query)).toList();
    int payment(Json e) => amountCents(e['kind']=='Payment'?e['amount']:e['paidNow']);
    bool supplier(Json e) => supplierIds.contains('${e['partyId']}');
    final known = rows.where((e)=>parties.containsKey('${e['partyId']}')).toList();
    final cash = known.where((e)=>e['method']=='Cash' && payment(e)>0).toList();
    int sum(Iterable<Json> r) => r.fold<int>(0,(a,e)=>a+payment(e));
    double outstanding(List<Json> r) => r.fold<int>(0,(a,e)=>a+(amountCents(e['balance'])>0?amountCents(e['balance']):0))/100;
    final received = sum(known.where((e)=>!supplier(e))), paid = sum(known.where(supplier));
    final cashIn = sum(cash.where((e)=>!supplier(e))), cashOut = sum(cash.where(supplier));
    if(path.endsWith('/summary')) return {'receivables':outstanding(customers),'payables':outstanding(suppliers),'received':received/100,'paid':paid/100,'offlinePartial':true};
    if(path.endsWith('/cashflow')) return {'customerCashIn':cashIn/100,'supplierCashOut':cashOut/100,'netCash':(cashIn-cashOut)/100,'entries':cash,'offlinePartial':true};
    return {'items':rows.where((e)=>['Debt','Purchase'].contains(e['kind'])).map((e)=>{'entry':e,'partyName':parties['${e['partyId']}']?['name']??'حساب سابق'}).toList(),'offlinePartial':true,'truncated':false};
  }

  Future<dynamic> _withLocalMovements(
    String path, Json? query, dynamic raw,
  ) async {
    if (_shopId == null || raw is! Map) return raw;
    if (path == '/api/workers') {
      final pending = await pendingWorkerDeletes();
      final ids = pending.map((e) => '${e['workerId']}').toSet();
      final renames = {for (final r in await pendingWorkerRenames()) '${r['workerId']}': r};
      final additions = (await pendingCatalog()).where((r) => r['collection']=='/api/workers').map((r) {
        final b = r['body'] as Map;
        return {'id':r['entityId'], 'name':b['name'], 'phoneNumber':b['phoneNumber'], 'enabled':true, 'offlineCreate':true};
      }).toList();
      return <String, dynamic>{
        ...Map<String, dynamic>.from(raw),
        'workers': [...additions, ... ((raw['workers'] as List?) ?? [])
            .where((w) => w is Map && !ids.contains('${w['id']}'))
            .map((w) { final worker = w as Map; final pendingRename = renames['${worker['id']}'];
              return pendingRename == null ? worker : {...worker, 'name': pendingRename['workerName'], 'offlinePending': true}; }).where((w) => !additions.any((a) => a['id']==w['id'])).toList()],
        'pendingWorkerDeletes': pending,
      };
    }
    final catalog = await pendingCatalog();
    final outbox = await currentOutbox();
    if (path == '/api/transactions' || path.endsWith('/statement')) {
      final key = path == '/api/transactions' ? 'items' : 'entries';
      final actions = {for(final r in catalog.where((r)=>r['collection']=='/api/transactions')) '${r['entityId']}':r};
      if (raw[key] is List) {
        // Keep the JSON map type even when the pending action queue is empty.
        raw = <String, dynamic>{
          ...Map<String, dynamic>.from(raw),
          key: (raw[key] as List).map((e) {
            if (e is! Map || !actions.containsKey('${e['id']}')) return e;
            final action = actions['${e['id']}']!;
            return <String, dynamic>{
              ...Map<String, dynamic>.from(e),
              'offlineLedgerAction': '${action['path']}'.endsWith('/void')
                  ? 'void'
                  : 'confirm',
              'offlineActionError': action['lastError'],
            };
          }).toList(),
        };
      }
    }
    if (path == '/api/settings') {
      var settings = Map<String,dynamic>.from(raw);
      for(final record in catalog.where((r)=>r['collection']==path)) settings=OfflineCatalog.project(record,settings);
      return settings;
    }
    final isCatalogList = ['/api/customers','/api/suppliers','/api/products'].contains(path);
    final localCatalog = isCatalogList && (catalog.any((r) => r['collection'] == path) ||
        (_offlineMode && await offlineVault.catalogChanged(savedShopId,path)));
    if (path == '/api/products/categories' && (catalog.any((r) => r['collection'] == '/api/products') || (_offlineMode && await offlineVault.catalogChanged(savedShopId,'/api/products')))) {
      final rows = await _catalogItems('/api/products');
      return {'items': rows.map((p)=>'${p['category'] ?? ''}').where((v)=>v.isNotEmpty).toSet().toList()..sort(), 'offlinePartial':true};
    }
    if (path == '/api/products' && localCatalog) {
      var rows = await _catalogItems(path);
      final term = '${query?['search'] ?? ''}'.trim().toLowerCase();
      rows = rows.where((p) => (term.isEmpty || ['name','unit'].any((f) => '${p[f] ?? ''}'.toLowerCase().contains(term))) &&
          (query?['category'] == null || p['category'] == query!['category'])).toList();
      rows.sort((a,b)=>'${a['name']}'.compareTo('${b['name']}'));
      final page = (query?['page'] as num?)?.toInt() ?? 1, size = (query?['size'] as num?)?.toInt() ?? 30;
      return {...raw,'items':rows.skip((page-1)*size).take(size).toList(),'total':rows.length,'offlinePartial':true};
    }
    if (outbox.isEmpty && catalog.isEmpty && !localCatalog) {
      if (path == '/api/transactions' && raw['offlinePartial'] == true) {
        return OfflineProjection.transactionList(
          Map<String, dynamic>.from(raw), <Map<String, dynamic>>[], query,
          <String, String>{},
        );
      }
      return raw;
    }
    final pending = OfflineProjection.pendingEntries(outbox);
    // Reconcile by party and operation ID only. Do not discard the durable
    // request: it still needs a matching acknowledgement on synchronization.
    final entries = pending.isEmpty ? pending : OfflineProjection.unmatched(
      pending, await offlineVault.indexedItems(savedShopId, '/api/transactions'),
    );
    final base = Map<String, dynamic>.from(raw);
    final kinds = await offlineVault.partyKinds(_shopId!);
    for (final row in catalog) {
      if (['/api/customers','/api/suppliers'].contains(row['collection'])) kinds['${row['entityId']}'] = row['collection'] == '/api/customers' ? 'Customer' : 'Supplier';
    }
    if (path == '/api/transactions') {
      return OfflineProjection.transactionList(base, entries, query, kinds);
    }
    if (path == '/api/customers' || path == '/api/suppliers') {
      final kind = path == '/api/customers' ? 'Customer' : 'Supplier';
      final locallyIndexed = (_offlineMode || localCatalog)
          ? await _catalogItems(path)
          : <Map<String, dynamic>>[];
      final source = (locallyIndexed.isNotEmpty || localCatalog)
          ? locallyIndexed
          : (base['items'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      var adjusted = source.map((p) {
        final id = '${p['id']}';
        if (kinds[id] != kind) return p;
        return OfflineProjection.party(p, entries);
      }).toList();
      if (locallyIndexed.isNotEmpty || localCatalog) {
        final term = PartySearch('${query?['search'] ?? ''}');
        adjusted = adjusted.where(term.matches).toList();
        final filter = '${query?['filter'] ?? ''}';
        if (filter == 'debt' || filter == 'owing') adjusted = adjusted.where((p) => (p['balance'] as num? ?? 0) > 0).toList();
        if (filter == 'credit') adjusted = adjusted.where((p) => (p['balance'] as num? ?? 0) < 0).toList();
        if (filter == 'settled') adjusted = adjusted.where((p) => (p['balance'] as num? ?? 0) == 0).toList();
        if (query?['category'] != null) {
          adjusted = adjusted.where((p) => '${p['category'] ?? ''}' == '${query!['category']}').toList();
        }
        if (filter == 'creditLimit') adjusted = adjusted.where(nearCreditLimit).toList();
        if (filter == 'scheduled') adjusted = adjusted.where((p) => '${p[kind == 'Customer' ? 'paymentSchedule' : 'deliveryDays'] ?? ''}'.isNotEmpty).toList();
        if (filter == 'today' && kind == 'Supplier') {
          const ar = ['الاثنين','الثلاثاء','الأربعاء','الخميس','الجمعة','السبت','الأحد'];
          const en = ['Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'];
          final d = DateTime.now().weekday-1;
          adjusted = adjusted.where((p) => '${p['deliveryDays'] ?? ''}'.contains(ar[d]) || '${p['deliveryDays'] ?? ''}'.contains(en[d])).toList();
        }
        if (query?['sort'] == 'balanceAsc') adjusted.sort((a,b)=>(a['balance'] as num? ?? 0).compareTo(b['balance'] as num? ?? 0));
        if (query?['sort'] == 'recent') adjusted.sort((a,b)=>'${b['lastActivity'] ?? ''}'.compareTo('${a['lastActivity'] ?? ''}'));
        if (query?['sort'] == 'balance' || query?['sort'] == null) {
          adjusted.sort((a,b) => (b['balance'] as num? ?? 0).compareTo(a['balance'] as num? ?? 0));
        } else if (query?['sort'] == 'name') {
          adjusted.sort((a,b) => '${a['name']}'.compareTo('${b['name']}'));
        }
        final count = adjusted.length;
        final page = (query?['page'] as num?)?.toInt() ?? 1;
        final size = (query?['size'] as num?)?.toInt() ?? 30;
        return {...base, 'items': adjusted.skip((page-1)*size).take(size).toList(),
          'total': count, 'offlinePartial': true};
      }
      return {...base, 'items': adjusted};
    }
    if (path.startsWith('/api/parties/') && path.endsWith('/statement')) {
      final id = path.split('/')[3];
      if (base['party'] is Map && catalog.any((r) => r['entityId'] == id)) {
        base['party'] = await _catalogParty(id) ?? base['party'];
        if (catalog.any((r) => r['entityId'] == id && r['method'] == 'POST')) {
          base['unconfirmedParty'] = true;
        }
      }
      return OfflineProjection.statement(base, id, entries, query);
    }
    if (path.startsWith('/api/parties/') && !path.endsWith('/statement')) {
      final id = path.split('/').last;
      final row = catalog.any((r)=>r['entityId']==id) ? await _catalogParty(id) ?? base : base;
      return OfflineProjection.party(row, entries);
    }
    if (path == '/api/customers/overview' || path == '/api/suppliers/overview') {
      final kindPath = path.replaceFirst('/overview', '');
      final parties = await _catalogItems(kindPath);
      if (catalog.any((r)=>r['collection']==kindPath)) {
        final rows = parties.map((p) => OfflineProjection.party(p, entries)).toList();
        return {...base,'total':rows.length,'owing':rows.where((p)=>(p['balance'] as num)>0).length,
          'credit':rows.where((p)=>(p['balance'] as num)<0).length,'settled':rows.where((p)=>p['balance']==0).length,
          'outstanding':rows.where((p)=>(p['balance'] as num)>0).fold<int>(0,(a,p)=>a+amountCents(p['balance'])) / 100,
          'scheduled':rows.where((p)=>'${p[kindPath == '/api/customers'?'paymentSchedule':'deliveryDays'] ?? ''}'.isNotEmpty).length,
          'nearCreditLimit':rows.where(nearCreditLimit).length,
          'categories':rows.map((p)=>'${p['category'] ?? ''}').where((v)=>v.isNotEmpty).toSet().toList()..sort(), 'offlinePartial':true};
      }
      var outstandingDifference = 0;
      var owingDifference = 0;
      var creditDifference = 0;
      var settledDifference = 0;
      for (final party in parties) {
        final old = amountCents(party['balance']);
        final next = old + OfflineProjection.partyDeltaCents('${party['id']}', entries);
        outstandingDifference += (next > 0 ? next : 0) - (old > 0 ? old : 0);
        if (old > 0) owingDifference--;
        if (old < 0) creditDifference--;
        if (old == 0) settledDifference--;
        if (next > 0) owingDifference++;
        if (next < 0) creditDifference++;
        if (next == 0) settledDifference++;
      }
      return {
        ...base,
        'outstanding': (amountCents(base['outstanding']) + outstandingDifference) / 100,
        'owing': (base['owing'] as num? ?? 0) + owingDifference,
        'credit': (base['credit'] as num? ?? 0) + creditDifference,
        'settled': (base['settled'] as num? ?? 0) + settledDifference,
      };
    }
    if (path == '/api/dashboard') {
      int receivables = 0, payables = 0;
      final seenIds = <String>{};
      final debtors = <Json>[];
      for (final collection in ['/api/customers', '/api/suppliers']) {
        final isCustomer = collection == '/api/customers';
        final accounts = {
          for (final party in await offlineVault.indexedItems(_shopId!, collection))
            '${party['id']}': party,
        };
        if (isCustomer) {
          // Prefer fresh dashboard balances for customers returned by the server.
          for (final row in (base['topDebtors'] as List? ?? []).whereType<Map>()) {
            final id = '${row['id']}';
            accounts[id] = {...?accounts[id], ...Map<String, dynamic>.from(row)};
          }
        }
        final projected = OfflineCatalog.overlay(
          collection,
          accounts.values.toList(),
          catalog,
        );
        // The downloaded accounts may cover only part of the server total.
        // Add changes in outstanding balances to the cached summary.
        for (final party in projected) {
          final id = '${party['id']}';
          seenIds.add(id);
          final before = amountCents(accounts[id]?['balance']);
          final after = amountCents(party['balance']) +
              OfflineProjection.partyDeltaCents(id, entries);
          final change = (after > 0 ? after : 0) - (before > 0 ? before : 0);
          if (isCustomer) {
            receivables += change;
            if (after != 0) debtors.add(OfflineProjection.party(party, entries));
          } else {
            payables += change;
          }
        }
      }
      for (final e in entries.where((e) => !seenIds.contains('${e['partyId']}'))) {
        final kind = kinds['${e['partyId']}'] ??
          (e['kind'] == 'Purchase' ? 'Supplier' : e['kind'] == 'Debt' ? 'Customer' : '');
        if (kind == 'Customer') receivables += entryDeltaCents(e);
        if (kind == 'Supplier') payables += entryDeltaCents(e);
      }
      debtors.sort(
        (a, b) => (b['balance'] as num).abs().compareTo((a['balance'] as num).abs()),
      );
      final summary = Map<String, dynamic>.from(base['summary'] as Map? ?? {});
      return {
        ...base,
        'summary': {
          ...summary,
          'receivables': (amountCents(summary['receivables']) + receivables).clamp(0, double.infinity) / 100,
          'payables': (amountCents(summary['payables']) + payables).clamp(0, double.infinity) / 100,
        },
        'topDebtors': debtors.take(5).toList(),
        'localPendingCount': entries.length,
      };
    }
    return base;
  }

  // Cache the primary account lists while online, so search and party selection
  // keep working after connectivity is lost, even with changed search terms.
  Future<void> warmOfflineCatalog() async {
    if (_warming || _shopId == null || _access == null || isOffline || offlineExpired) return;
    _warming = true;
    final generation = _generation;
    bool ready() => generation == _generation && !isOffline && !offlineExpired;
    try {
      for (final path in [
        if (_verifiedOwnerId != null) '/api/workers',
        '/api/settings', '/api/dashboard', '/api/customers/overview', '/api/suppliers/overview',
        '/api/products/categories',
      ]) {
        if (!ready()) return;
        try { await get(path); } catch (_) { if (!ready()) return; }
      }
      // Sequential pages keep memory/network pressure low on old phones.
      for (final spec in <(String, Json)>[
        ('/api/products', {'search': ''}),
        ('/api/customers', {'search': '', 'sort': 'name'}),
        ('/api/suppliers', {'search': '', 'sort': 'name'}),
        ('/api/transactions', {'partyKind': 'Customer'}),
        ('/api/transactions', {'partyKind': 'Supplier'}),
      ]) {
        if (!ready()) return;
        try {
          for (var page = 1; ready(); page++) {
            final query = <String, dynamic>{...spec.$2, 'page': page, 'size': 100};
            await get(spec.$1, query: query);
            if (!ready()) return;
            final raw = await offlineVault.readSnapshot(savedShopId, spec.$1, query);
            if (raw is! Map) break;
            final data = raw;
            final items = data['items'];
            if (items is! List || items.isEmpty || !ready()) break;
            final total = (data['total'] as num?)?.toInt();
            final size = (data['pageSize'] as num?)?.toInt() ?? 100;
            if (size <= 0 || items.length < size || (total != null && page * size >= total)) break;
          }
        } catch (_) { if (!ready()) return; }
      }
    } finally { _warming = false; }
  }

  /// Returns the number of successfully synchronized operations. Failed
  /// operations are retained, never silently dropped or assigned new IDs.
  Future<int> synchronize() =>
      _synchronizing ??= _synchronize().whenComplete(() => _synchronizing = null);

  Future<int> _synchronize() async {
    final shop = _shopId;
    final owner = _verifiedOwnerId;
    final generation = _generation;
    if (shop == null) return 0;
    observeSessionDeadline();
    if (needsLogin) throw ApiFailure(loginRequired, status:401);
    if (_access == null) await refresh();
    if (_access == null || generation != _generation || _shopId != shop) {
      throw ApiFailure('الاتصال بالخادم غير متاح للمزامنة.');
    }
    final status = _responseObject(await request('GET', '/api/subscription', forceOnline: true));
    if (generation != _generation || _shopId != shop || status['id'] != shop) {
      throw ApiFailure('تغيّرت جلسة الدخول.');
    }
    if (status['active'] != true || status['suspended'] == true) {
      throw ApiFailure('الاشتراك غير فعال. العمليات المحلية محفوظة.', status: 403);
    }
    var completed = 0;
    final entries = await offlineVault.readOutbox(shop);
    final workerDeletes = await offlineVault.readWorkerDeletes(shop, owner);
    ApiFailure? syncFailure;
    if (owner != null) {
      for (final entry in workerDeletes) {
        final workerId = '${entry['workerId']}';
        try {
          await _sendWorkerDelete(shop, owner, workerId, generation);
          completed++;
        } on ApiFailure catch (e) {
          if (generation != _generation) rethrow;
          await offlineVault.recordWorkerDeleteError(shop, owner, workerId, e.message);
          syncFailure = e;
          if (e.status == null || e.serverUnavailable) rethrow;
          // Keep the request for review/retry. Never claim the server deleted it.
          if (e.status == 401 || e.status == 403) throw e;
        }
      }
    }
    if (owner != null) {
      for (final rename in await offlineVault.readWorkerRenames(shop, owner)) {
        if (generation != _generation || _shopId != shop) throw ApiFailure('تغيّرت جلسة الدخول.');
        final id = '${rename['workerId']}'; final name = '${rename['workerName']}';
        if (workerDeletes.any((e) => e['workerId'] == id)) continue;
        if (rename['lastError'] != null) continue; // explicit review, not silent overwrite
        try {
          await request('PUT', '/api/workers/${Uri.encodeComponent(id)}/name', forceOnline: true,
            body: {'name': name, 'expectedName': rename['expectedName']});
          _workerCacheVersion++;
          await offlineVault.confirmWorkerRename(shop, owner, id, name);
          completed++;
        } on ApiFailure catch (e) {
          if (generation != _generation || !e.rejected) rethrow;
          await offlineVault.recordWorkerRenameError(shop, owner, id, name, e.message);
          syncFailure = e;
        }
      }
    }
    if (generation != _generation || _shopId != shop) {
      throw ApiFailure('تغيّرت جلسة الدخول.');
    }
    final actor = _verifiedUserId;
    final catalog = await offlineCatalog.pending(shop,actor);
    final own = entries.where((e) => actor != null && e['userId'] == actor).toList();
    final ordered = SyncPlan.order(own,catalog);
    final waiting = <Json>[];
    for (final entry in ordered) {
      if (generation != _generation || _shopId != shop || actor == null ||
          actor != _verifiedUserId) {
        throw ApiFailure('تغيّرت جلسة الدخول.');
      }
      final body = Json.from(entry['body'] as Map);
      if (SyncPlan.dependency(entry,waiting) != null) {
        if (entry['kind'] == 'CatalogMutation') waiting.add(entry);
        continue;
      }
      if (entry['kind'] == 'CatalogMutation') {
        final id = '${entry['operationId']}';
        if (entry['lastError'] != null) {
          waiting.add(entry);
          syncFailure ??= ApiFailure('${entry['lastError']}');
          continue;
        }
        var received = false;
        try {
          final isSettings = entry['collection']=='/api/settings';
          final response = await request('${entry['method']}', isSettings ? '/api/settings/offline' : '${entry['path']}',
            body:isSettings ? {'settings':body,'expected':entry['expected']} : body, forceOnline:true,
            extraHeaders:{'X-Offline-Operation':id, if(!isSettings && entry['expected']!=null) 'X-Offline-Expected':base64Encode(utf8.encode(jsonEncode(entry['expected'])))});
          if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
          if (entry['method']!='DELETE' && (response is! Map || (isSettings ? response['collectionAccounts'] is! List : '${response['id']}'!='${entry['entityId']}'))) {
            throw ApiFailure('رد المزامنة غير مطابق للسجل؛ العملية محفوظة.');
          }
          received = true;
          _catalogCacheVersion++;
          if (entry['collection']=='/api/workers') {
            _workerCacheVersion++;
            final old = await offlineVault.readSnapshot(shop,'/api/workers',null);
            final rows = (old is Map ? old['workers'] as List? : null) ?? [];
            await offlineVault.saveWorkerSnapshot(shop,{'workers':[...rows.where((w)=>w is Map && w['id']!=response['id']),response],'limit':2});
          } else if (entry['collection']=='/api/transactions') {
            await offlineVault.confirmCatalog(shop,'/api/transactions','${entry['entityId']}',response);
            // Refresh affected authoritative balance before acknowledging.
            final party = await request('GET','/api/parties/${response['partyId']}',forceOnline:true);
            if (generation != _generation || _shopId != shop) throw ApiFailure('تغيّرت جلسة الدخول.');
            if (party is! Map || party['id'] != response['partyId'] || party['balance'] is! num) throw ApiFailure('لم يتم تحديث الرصيد بعد.');
            await offlineVault.confirmCatalog(shop,party['kind']=='Supplier'?'/api/suppliers':'/api/customers','${party['id']}',party);
          } else if (isSettings) {
            await offlineVault.saveSnapshot(shop,'/api/settings',null,response);
          } else {
            await offlineVault.confirmCatalog(shop,'${entry['collection']}','${entry['entityId']}',response,deleted:entry['method']=='DELETE');
          }
          await offlineCatalog.acknowledge(shop,actor,id);
          completed++;
        } on ApiFailure catch(e) {
          if (generation != _generation || !e.recordFailure) rethrow;
          // An error reading the updated balance does not reject a committed
          // mutation. Leave the receipt ID in place for a safe retry.
          if (!received && e.rejected) await offlineCatalog.error(shop,actor,id,e.message);
          waiting.add(entry);
          syncFailure ??= e;
        }
      } else {
        if (entry['blocked'] == true) {
          if (!SyncPlan.hasReplacement(entry,own)) {
            syncFailure ??= ApiFailure(entry['lastError'] as String? ??
              'توجد حركة مالية مرفوضة تحتاج إلى مراجعة.');
          }
          continue;
        }
        try {
          await request('POST','/api/transactions',body:body,forceOnline:true);
          completed++;
        } on ApiFailure catch(e) {
          if (generation != _generation || !e.recordFailure) rethrow;
          syncFailure ??= e;
        }
      }
    }
    if (syncFailure != null) {
      throw ApiFailure(syncFailure.message, status:syncFailure.status,
          serverUnavailable:syncFailure.serverUnavailable, completed:completed);
    }
    return completed;
  }

  String? _access, _refresh;
  DateTime? _refreshExpiry;
  int _generation = 0;
  Future<void>? _refreshing;
  Future<void> _writes = Future.value();
  VoidCallback? onSignedOut, onForbidden;
  bool get signedIn => _access != null || offlineSession;
  Future<void> _write(Future<void> Function() action) {
    final next = _writes.catchError((_) {}).then((_) => action());
    _writes = next;
    return next;
  }

  Future<void> _accept(Json json, int generation) async {
    if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
    final access = json['accessToken'];
    final refresh = json['refreshToken'];
    final expiryValue = json['refreshTokenExpiresAt'];
    final expiry = expiryValue is String
        ? DateTime.tryParse(expiryValue)
        : null;
    if (access is! String ||
        access.isEmpty ||
        refresh is! String ||
        refresh.isEmpty ||
        expiry == null) {
      throw ApiFailure('استجابة تسجيل الدخول غير صالحة. تواصل مع الإدارة.');
    }
    await _write(() async {
      if (generation != _generation) return;
      await storage.write(
        'session',
        jsonEncode({
          'refreshToken': refresh,
          'refreshTokenExpiresAt': expiry.toIso8601String(),
        }),
      );
    });
    if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
    _access = access;
    _refresh = refresh;
    _refreshExpiry = expiry;
  }

  /// Public shop signup: never claims approval of a payment.
  Future<Json> registerShop(Json data) async {
    try {
      final result = await dio.post('/api/registration', data: data);
      return _responseObject(result.data);
    } on DioException catch (e) {
      throw ApiFailure.from(e);
    }
  }

  /// Modify an existing pending signup; never invokes registration again.
  /// Owner password is checked by the server before changing transfer details.
  Future<Json> updatePendingRegistration(Json data) async {
    try {
      final result = await dio.put('/api/registration/pending-activation', data: data);
      return _responseObject(result.data);
    } on DioException catch (e) {
      throw ApiFailure.from(e);
    }
  }

  Future<void> login(String phone, String password) async {
    try {
      // Only replace an existing owner's session AFTER the worker password
      // has been accepted. A mistyped password leaves the old session intact.
      final result = await dio.post(
        '/api/auth/login',
        data: {'phoneNumber': phone, 'password': password},
      );
      final tokens = _responseObject(result.data);
      final generation = ++_generation;
      await _accept(tokens, generation);
      _shopId = null;
      _verifiedOwnerId = null;
      _verifiedUserId = null;
      _verifiedAt = null;
      _maxObservedAt = null;
      _clockUntrusted = false;
      _monotonicBase = null;
      _graceWatch.stop();
      lastVerifiedStatus = null;
      await SyncReminders.cancel();
      _setOffline(false);
      // A new identity must not inherit a previous account's offline snapshots.
      await storage.delete('offline.identity');
    } on DioException catch (e) {
      throw ApiFailure.from(e);
    }
  }

  // Verify a replacement login before changing the local session. A different
  // worker in the same shop must never inherit the previous user's outbox.
  Future<void> resumeLogin(String phone, String password) async {
    final shop = _shopId, user = _verifiedUserId, generation = _generation;
    if (user == null || shop == null || !needsLogin) {
      throw ApiFailure('أعد فتح شاشة الدخول للتحقق من الحساب.');
    }
    try {
      final login = await dio.post('/api/auth/login',
          data:{'phoneNumber':phone,'password':password});
      final pair = _responseObject(login.data);
      final access = pair['accessToken'];
      if (access is! String || access.isEmpty) throw ApiFailure('استجابة الدخول غير صالحة.');
      final data = await dio.get('/api/subscription',
          options:Options(headers:{'Authorization':'Bearer $access'}));
      final status = _responseObject(data.data);
      if (generation != _generation || status['id'] != shop || status['userId'] != user) {
        throw ApiFailure('استخدم حساب المستخدم والمحل اللذين سجّلا الحركات المحفوظة.');
      }
      await _accept(pair, ++_generation);
      await _rememberLiveStatus(status);
      _setOffline(false);
    } on DioException catch(e) {
      throw ApiFailure.from(e);
    }
  }

  Future<void> restore() async {
    try {
      final raw = await storage.read('session');
      if (raw == null) return;
      final saved = jsonDecode(raw) as Map;
      _refresh = saved['refreshToken'] as String;
      _refreshExpiry = DateTime.parse(saved['refreshTokenExpiresAt'] as String);
      // Load the verified metadata first, even when the refresh succeeds but
      // the following subscription request loses connectivity.
      final restored = await _restoreOfflineIdentity();
      if (restored && needsLogin) {
        observeSessionDeadline();
        return;
      }
      try {
        await refresh();
      } on ApiFailure catch (e) {
        // An explicit rejection has already invalidated the session in
        // _rotate. A network error leaves the verified offline identity intact.
        if (restored && e.status != 401) _setOffline(true);
      }
    } catch (_) {
      // Corrupted local login cannot be trusted for offline access.
      await clear();
    }
  }

  Future<void> refresh() =>
      _refreshing ??= _rotate().whenComplete(() => _refreshing = null);
  Future<void> _rotate() async {
    final generation = _generation;
    if (_refresh == null ||
        !(_refreshExpiry?.isAfter(DateTime.now()) ?? false)) {
      // Do not discard the remembered identity or pending transactions when
      // disconnected; online reauthentication is still required to sync.
      if (_shopId != null && _verifiedAt != null) {
        _access = null;
        _setOffline(true);
        throw ApiFailure(loginRequired, status:401);
      }
      await clear();
      throw ApiFailure('انتهت الجلسة.', status: 401);
    }
    try {
      final result = await dio.post(
        '/api/auth/refresh',
        data: {'refreshToken': _refresh},
      );
      await _accept(_responseObject(result.data), generation);
      if (generation == _generation) _setOffline(false);
    } on DioException catch (e) {
      if (e.response?.statusCode == 401 || e.response?.statusCode == 403) {
        if (generation == _generation) await clear();
        throw ApiFailure('انتهت جلسة الدخول. سجّل الدخول مجدداً.', status: 401);
      }
      final failure = ApiFailure.from(e);
      if (failure.serverUnavailable || failure.status == 408 || failure.status == 429) {
        // Do not discard an authenticated device's local data on a network loss.
        // A lost refresh response may rotate the server token; a later 401 then
        // requires reauthentication, rather than unsafe token replay loops.
        if (generation == _generation) {
          if (_verifiedAt != null) _access = null;
          _setOffline(true);
        }
        throw ApiFailure(failure.message, status:failure.status, serverUnavailable:true);
      }
      throw failure;
    }
  }

  final _balanceChecks = <(int, String), Future<Json>>{};

  // A card/overview has no operation IDs. After a lost reply, obtain proof
  // from the statement before projecting local amounts onto a fresh balance.
  // Full statement reads already provide this proof. Offline reads still
  // project against the last known snapshot, without starting network I/O.
  Future<Json?> _checkLostReplies(String path, int generation) async {
    final card = path.startsWith('/api/parties/') && !path.endsWith('/statement');
    if (!card && !const {
      '/api/customers', '/api/suppliers', '/api/dashboard',
      '/api/customers/overview', '/api/suppliers/overview',
    }.contains(path)) return null;

    final records = (await currentOutbox()).where((r) =>
        r['needsBalanceCheck'] == true && r['blocked'] != true &&
        (!card || r['body']['partyId'] == path.split('/').last)).toList();
    if (records.isEmpty) return null;
    final missing = OfflineProjection.unmatched(
      OfflineProjection.pendingEntries(records),
      await offlineVault.indexedItems(savedShopId, '/api/transactions'),
    );
    for (final id in missing.map((e) => e['partyId']).whereType<String>().toSet()) {
      if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
      final key = (generation, id);
      final statement = await (_balanceChecks[key] ??=
          request('GET', '/api/parties/$id/statement', forceOnline:true)
              .then(_responseObject)
              .whenComplete(() { _balanceChecks.remove(key); }));
      if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
      if (statement['party'] is! Map || statement['party']['id'] != id ||
          statement['entries'] is! List) {
        throw ApiFailure('تعذّرت مطابقة الحركات مع كشف الحساب.');
      }
      if (card) return Json.from(statement['party'] as Map);
    }
    return null;
  }

  // Request the server's JSON as UTF-8 bytes for the share sheet. Do not
  // decode the whole ledger into Dart objects or pretty-print it a second time.
  Future<Uint8List> downloadArchive() async {
    final data = await request('GET', '/api/backup/export', forceOnline: true);
    if (data is! Uint8List || data.isEmpty) {
      throw ApiFailure('ملف الأرشيف فارغ أو غير صالح. أعد المحاولة.');
    }
    return data;
  }

  Future<dynamic> request(
    String method,
    String path, {
    Json? query,
    Object? body,
    bool forceOnline = false,
    Map<String,String>? extraHeaders,
    String? replacesOperationId,
  }) async {
    observeSessionDeadline();
    if (needsLogin && forceOnline) throw ApiFailure(loginRequired, status:401);
    final generation = _generation;
    final original = _access;
    final workerCacheVersion = _workerCacheVersion;
    final catalogCacheVersion = _catalogCacheVersion;
    final readable = method == 'GET';
    final archiveBytes = readable && forceOnline && path == '/api/backup/export';
    final subscription = readable && path == '/api/subscription';
    if (!subscription) _requireOfflineAccess();
    if (readable && path == '/api/workers' && _offlineMode && _verifiedOwnerId == null) {
      throw ApiFailure('اتصل بالإنترنت بحساب صاحب المحل لتحميل العاملين.');
    }
    final newOfflineAction = path == '/api/workers' || path.startsWith('/api/transactions/');
    if (!forceOnline && OfflineCatalog.supports(method,path) && lastVerifiedStatus?['offlineCatalogVersion'] == 1 &&
        (!newOfflineAction || lastVerifiedStatus?['offlineActionVersion']==1)) {
      return _queueCatalog(method,path,body);
    }
    final queuedTransaction =
        method == 'POST' &&
        path == '/api/transactions' &&
        body is Map<String, dynamic> &&
        body['operationId'] is String &&
        _shopId != null;
    final transactionUser = _verifiedUserId;
    final transactionBody = queuedTransaction
        ? Map<String, dynamic>.from(body as Map)
        : null;
    if (queuedTransaction) {
      // Durable write first. Sending and crash recovery reuse the same ID.
      final userId = _verifiedUserId;
      if (userId == null) throw ApiFailure('اتصل بالخادم للتحقق من هوية مسجّل الحركة.');
      await offlineVault.addTransaction(_shopId!, transactionBody!,
          userId:userId, replacesOperationId:replacesOperationId);
      if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
      if (!forceOnline) {
        final depends = _offlineMode || (await pendingCatalog())
            .any((r) => SyncPlan.references(transactionBody, r));
        if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
        if (depends) return {'queued':true, 'operationId':transactionBody['operationId']};
      }
    }

    Future<dynamic> snapshotOrThrow(ApiFailure error, {bool localOnly = false}) async {
      if (forceOnline) {
        if (error.serverUnavailable && generation == _generation) _setOffline(true);
        throw error;
      }
      if ((!error.serverUnavailable && !localOnly) || generation != _generation) {
        throw error;
      }
      if (!subscription) _requireOfflineAccess();
      if (readable && _shopId != null &&
          (path != '/api/workers' || _verifiedOwnerId != null)) {
        if (['/api/reports/summary','/api/reports/cashflow','/api/reports/purchases'].contains(path)) {
          _setOffline(true);
          return localReport(path,query);
        }
        var saved = await offlineVault.readBestSnapshot(_shopId!, path, query);
        if (saved == null && ['/api/customers','/api/suppliers','/api/products'].contains(path) &&
            (await pendingCatalog()).any((r)=>r['collection']==path)) saved = {'items':[], 'total':0, 'offlinePartial':true};
        if (path.startsWith('/api/parties/') && !path.endsWith('/statement')) {
          final id = path.split('/').last;
          final row = await _catalogParty(id);
          if (row != null && (saved == null || (await pendingCatalog()).any((r)=>r['entityId']==id))) saved = row;
        }
        if (saved == null && path == '/api/transactions') {
          saved = {'items': <dynamic>[], 'total': 0, 'offlinePartial': true};
        }
        if (saved == null && path.startsWith('/api/parties/') &&
            path.endsWith('/statement')) {
          final id = path.split('/')[3];
          final party = await _catalogParty(id);
          if (party != null) {
            saved = {
              'party': party,
              'openingBalance': query?['from'] == null ? party['openingBalance'] : null,
              'closingBalance': query?['to'] == null ? party['balance'] : null,
              'entries': (await offlineVault.indexedItems(_shopId!, '/api/transactions'))
                  .where((e) => '${e['partyId']}' == id && OfflineProjection.isInsideDate(e, query)).toList()
                  ..sort((a,b) => '${a['occurredAt']}'.compareTo('${b['occurredAt']}')),
              'offlinePartial': true,
            };
          }
        }
        if (saved != null) {
          _setOffline(true);
          return _withLocalMovements(path, query, saved);
        }
      }
      if (queuedTransaction) {
        _setOffline(true);
        return {'queued': true, 'operationId': transactionBody!['operationId']};
      }
      throw error;
    }

    if (!forceOnline && readable && _shopId != null && path.startsWith('/api/parties/')) {
      final id = path.split('/')[3];
      if ((await pendingCatalog()).any((r)=>r['entityId']==id && r['method']=='POST' && ['/api/customers','/api/suppliers'].contains(r['collection']))) {
        final party = await _catalogParty(id);
        if (party != null) {
          if (!path.endsWith('/statement')) return _withLocalMovements(path,query,party);
          return _withLocalMovements(path,query,{'party':party,'entries':<dynamic>[],
            'openingBalance':party['openingBalance'],'closingBalance':party['balance'],
            'unconfirmedParty':true,'offlinePartial':true});
        }
      }
    }
    // An already-offline session should display the durable snapshot
    // immediately instead of waiting through another network timeout.
    if (!forceOnline && _offlineMode && readable && _shopId != null) {
      if (['/api/reports/summary','/api/reports/cashflow','/api/reports/purchases'].contains(path)) return localReport(path,query);
      final cached = await offlineVault.readBestSnapshot(_shopId!, path, query);
      if (cached != null) return _withLocalMovements(path, query, cached);
      return snapshotOrThrow(
        ApiFailure('البيانات غير متاحة محلياً. اتصل بالإنترنت أولاً.'),
        localOnly: true,
      );
    }
    if (_offlineMode && !readable && !forceOnline && !queuedTransaction) {
      throw ApiFailure('هذه العملية تحتاج الاتصال بالخادم حالياً.');
    }
    if (_access == null) {
      return snapshotOrThrow(
        ApiFailure('البيانات غير متاحة محلياً. اتصل بالإنترنت أولاً.'),
        localOnly: true,
      );
    }
    if (readable && !forceOnline && _shopId != null) {
      try {
        final checked = await _checkLostReplies(path, generation);
        if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
        if (checked != null) return checked;
      } on ApiFailure catch (e) {
        return snapshotOrThrow(e);
      }
    }
    Future<Response<dynamic>> send() => dio.request(
      path,
      data: body,
      queryParameters: query,
      options: Options(
        method: method,
        responseType: archiveBytes ? ResponseType.bytes : null,
        headers: {'Authorization': 'Bearer $_access', ...?extraHeaders},
      ),
    );
    try {
      Response<dynamic> result;
      try {
        result = await send();
      } on DioException catch (e) {
        if (e.response?.statusCode != 401 ||
            original == null ||
            generation != _generation) {
          rethrow;
        }
        if (_access == null && _offlineMode) {
          // Another simultaneous request already observed a lost refresh.
          // Do not immediately replay a possibly consumed token.
          throw ApiFailure('تعذّر تجديد الجلسة مؤقتًا.', serverUnavailable:true);
        }
        if (_access == original) await refresh();
        if (generation != _generation || _access == null) {
          throw ApiFailure('انتهت الجلسة.', status: 401);
        }
        result = await send();
      }
      if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
      if (subscription) await _rememberLiveStatus(_responseObject(result.data));
      _setOffline(false);
      if (archiveBytes) {
        if (result.statusCode != 200 ||
            result.headers.value(Headers.contentTypeHeader)?.split(';').first.trim().toLowerCase() != 'application/json') {
          throw ApiFailure('تعذّر تنزيل ملف الأرشيف من الخادم.');
        }
        return result.data;
      }
      // Both acknowledgement paths fetch this card solely for confirmCatalog.
      // Never feed a UI projection or an older cache entry back into storage.
      if (readable && forceOnline && path.startsWith('/api/parties/') &&
          !path.endsWith('/statement')) {
        if (catalogCacheVersion != _catalogCacheVersion) {
          throw ApiFailure('تغيّرت بيانات الحساب أثناء التحديث. أعد المزامنة.');
        }
        return result.data;
      }
      if (readable && _shopId != null) {
        if (path == '/api/workers') {
          // A GET started before a successful DELETE must not overwrite its
          // updated offline snapshot with a stale worker list.
          if (workerCacheVersion == _workerCacheVersion) {
            await offlineVault.saveWorkerSnapshot(_shopId!, result.data);
          } else {
            final saved = await offlineVault.readSnapshot(_shopId!, path, null);
            if (saved != null) return _withLocalMovements(path, query, saved);
          }
        } else {
          final isCatalogRead = path == '/api/settings' || path == '/api/transactions' || path.startsWith('/api/parties/') ||
              path.startsWith('/api/customers') || path.startsWith('/api/suppliers') || path.startsWith('/api/products');
          if (isCatalogRead && catalogCacheVersion != _catalogCacheVersion) {
            // A response that started before a catalog acknowledgement must not resurrect a deleted product.
            final saved = await offlineVault.readBestSnapshot(_shopId!,path,query);
            if (saved != null) return _withLocalMovements(path,query,saved);
            return _withLocalMovements(path,query,result.data);
          }
          await offlineVault.saveSnapshot(_shopId!, path, query, result.data);
          await offlineVault.indexResponse(_shopId!, path, query, result.data);
          if (path.startsWith('/api/parties/') && result.data is Map) {
            final responseMap = result.data as Map;
            if (path.endsWith('/statement') && responseMap['entries'] is List &&
                responseMap['party'] is Map && responseMap['party']['id'] == path.split('/')[3]) {
              await offlineVault.indexResponse(_shopId!,'/api/transactions',null,{'items':responseMap['entries']});
            }
            final row = path.endsWith('/statement') ? responseMap['party'] : responseMap;
            // The API maps statement.party.balance to the closing balance at
            // 'to'. Historical balances must not overwrite the current card.
            if (row is Map && row['id'] == path.split('/')[3] &&
                (!path.endsWith('/statement') || query?['to'] == null)) {
              final collection = row['kind']=='Supplier' ? '/api/suppliers' : '/api/customers';
              await offlineVault.indexResponse(_shopId!,collection,null,{'items':[row]});
              if (path.endsWith('/statement')) {
                await offlineVault.saveSnapshot(_shopId!, '/api/parties/${row['id']}', null, row);
              }
            }
          }
        }
      }
      if (queuedTransaction) {
        final saved = result.data;
        final operationId = transactionBody!['operationId'];
        final partyId = transactionBody['partyId'];
        final queued = {'queued': true, 'operationId': operationId};
        final shop = _shopId!;
        if (saved is! Map ||
            saved['operationId'] != operationId ||
            saved['partyId'] != partyId ||
            '${saved['id'] ?? ''}'.isEmpty) {
          await offlineVault.requireBalanceCheck(shop, '$operationId');
          if (!forceOnline) return queued;
          throw ApiFailure('رد حفظ الحركة غير مطابق. ستبقى العملية في قائمة المزامنة.');
        }
        dynamic card;
        try { card = await request('GET','/api/parties/$partyId',forceOnline:true); }
        on ApiFailure catch (e) {
          if (generation != _generation) throw ApiFailure('تغيّرت جلسة الدخول.');
          await offlineVault.requireBalanceCheck(shop, '$operationId');
          if (!forceOnline) return queued;
          throw ApiFailure('تعذّر تحديث رصيد الحساب بعد استلام الحركة. ${e.message}');
        }
        if (generation != _generation || _shopId != shop) throw ApiFailure('تغيّرت جلسة الدخول.');
        if (card is! Map || card['id'] != partyId || card['balance'] is! num) {
          await offlineVault.requireBalanceCheck(shop, '$operationId');
          if (!forceOnline) return queued;
          throw ApiFailure('رد تحديث رصيد الحساب غير مطابق. ستبقى الحركة محفوظة للمزامنة.');
        }
        _catalogCacheVersion++;
        await offlineVault.confirmCatalog(shop,'/api/transactions','${saved['id']}',saved);
        await offlineVault.confirmCatalog(shop,card['kind']=='Supplier'?'/api/suppliers':'/api/customers','${card['id']}',card);
        await offlineVault.acknowledgeTransaction(shop,transactionUser!, '$operationId');
        // A background retry may finish after the editor was closed. Only
        // remove a draft that belongs to this exact confirmed request.
        if (forceOnline) {
          final draft = PendingOperation(storage, shop, userId:transactionUser);
          await draft.clearIfConfirmed('$operationId');
        }
      }
      return readable ? _withLocalMovements(path, query, result.data) : result.data;
    } on DioException catch (e) {
      if (e.response?.statusCode == 403 && path != '/api/subscription') {
        onForbidden?.call();
      }
      if (e.response?.statusCode == 401 && generation == _generation) {
        await clear();
      }
      final failure = ApiFailure.from(e);
      if (queuedTransaction && generation == _generation && _shopId != null &&
          (failure.serverUnavailable || failure.status == 408)) {
        await offlineVault.requireBalanceCheck(_shopId!, '${transactionBody!['operationId']}');
      }
      // Keep rejected financial operations for explicit review, but stop
      // automatic retries. Never silently lose a locally recorded payment.
      if (queuedTransaction && generation == _generation &&
          _shopId != null &&
          failure.rejected) {
        await offlineVault.blockTransaction(
          _shopId!,
          '${transactionBody!['operationId']}',
          failure.message,
        );
      }
      return snapshotOrThrow(failure);
    } on ApiFailure catch (e) {
      return snapshotOrThrow(e);
    }
  }

  /// Download an authenticated paper-invoice image. Never use a public URL:
  /// invoices contain sensitive supplier information. Cache only after viewing,
  /// scoped to the signed-in shop so it can be viewed offline again.
  Future<Uint8List> getInvoicePhoto(String id) async {
    _requireOfflineAccess();
    final shopId = _shopId;
    if (shopId == null || shopId.isEmpty) {
      throw ApiFailure('حساب المحل غير متاح.');
    }
    final user = _verifiedUserId;
    final generation = _generation;
    final cache = offlineVault.cache;
    final key = ReadCache.key(shopId, user ?? '', id, photo:true);
    void checkSession() {
      if (generation != _generation || shopId != _shopId || user != _verifiedUserId) {
        throw ApiFailure('تغيّرت جلسة الدخول.');
      }
    }
    Uint8List? decodeCachedPhoto(String? value) {
      if (value == null || value.isEmpty) return null;
      try {
        return base64Decode(value);
      } on FormatException {
        return null;
      }
    }
    final saved = user == null ? null : await cache.read(key);
    checkSession();
    if (_access == null || _offlineMode) {
      final cached = decodeCachedPhoto(saved);
      if (cached != null) return cached;
      throw ApiFailure('صورة الفاتورة غير محفوظة على الجهاز. افتحها عند الاتصال بالإنترنت.');
    }
    try {
      Future<Response<List<int>>> fetch() => dio.get<List<int>>(
        '/api/transactions/$id/invoice-photo',
        options: Options(
          responseType: ResponseType.bytes,
          headers: {'Authorization': 'Bearer $_access'},
        ),
      );
      late Response<List<int>> response;
      try {
        response = await fetch();
      } on DioException catch (e) {
        if (e.response?.statusCode != 401) rethrow;
        checkSession();
        await refresh();
        checkSession();
        if (_access == null) throw ApiFailure('انتهت جلسة الدخول.');
        response = await fetch();
      }
      final bytes = Uint8List.fromList(response.data ?? <int>[]);
      if (bytes.isEmpty) throw ApiFailure('صورة الفاتورة غير متاحة.');
      checkSession();
      if (user != null) await cache.put(key, base64Encode(bytes));
      checkSession();
      return bytes;
    } on DioException catch (e) {
      checkSession();
      if (saved != null &&
          (e.response?.statusCode == null || e.response!.statusCode! >= 500)) {
        final cached = decodeCachedPhoto(saved);
        if (cached != null) return cached;
      }
      throw ApiFailure.from(e);
    }
  }

  Future<Json> get(String path, {Json? query}) async =>
      _responseObject(await request('GET', path, query: query));
  Future<void> logout() async {
    if ((await pendingCount()) != 0) {
      throw ApiFailure(
        'توجد حركات لم تتزامن بعد. زامنها قبل تسجيل الخروج حتى لا يتعطل إرسالها.',
      );
    }
    if (_access != null) await request('POST', '/api/auth/logout');
    await clear();
    await offlineVault.cache.prune(all: true);
  }

  Future<void> clear() async {
    ++_generation;
    _access = null;
    _refresh = null;
    _refreshExpiry = null;
    _shopId = null;
    _verifiedOwnerId = null;
    _verifiedUserId = null;
    _verifiedAt = null;
    _maxObservedAt = null;
    _clockUntrusted = false;
    _monotonicBase = null;
    _graceWatch.stop();
    lastVerifiedStatus = null;
    await SyncReminders.cancel();
    _setOffline(false);
    await storage.delete('offline.identity');
    await storage.delete('offline.clock');
    onSignedOut?.call();
    await _write(() => storage.delete('session'));
  }
}
