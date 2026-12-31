import 'dart:convert';
import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/sync_center.dart';
import 'package:deenbook/main.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'phase2_regression_test.dart' show movement;
import 'support/fakes.dart';

class Device {
  final storage = MemoryStorage();
  final client = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
  String user = 'owner-1', shop = 'shop-1';
  bool expiredAccess = false,
      rotateBeforeDrop = false,
      lost = false,
      refuse = false;
  int refreshCalls = 0;
  final received = <String>{};
  final tokens = <String>[];
  Device() {
    client.httpClientAdapter = Adapter((r) {
      if (r.path == '/api/auth/login') {
        if (r.data['password'] == 'wrong') return response({}, status: 401);
        return response(token('login'));
      }
      if (r.path == '/api/auth/refresh') {
        refreshCalls++;
        tokens.add(r.data['refreshToken']);
        if (lost) {
          lost = false;
          if (rotateBeforeDrop) refuse = true;
          throw DioException(
            requestOptions: r,
            type: DioExceptionType.receiveTimeout,
          );
        }
        if (refuse) return response({}, status: 401);
        expiredAccess = false;
        return response(token('rotated'));
      }
      if (expiredAccess) return response({}, status: 401);
      if (r.path == '/api/subscription') {
        return response({
          'id': shop,
          'userId': user,
          'isOwner': true,
          'name': 'تجربة',
          'active': true,
          'paidUntil': '2099-01-01T00:00:00Z',
          'offlineGraceDays': 7,
          'offlineCatalogVersion': 1,
        });
      }
      if (r.path == '/api/transactions' && r.method == 'POST') {
        final id = r.data['operationId'] as String;
        received.add(id);
        return response({...r.data as Map, 'id': 'receipt-$id', 'delta': -3});
      }
      if (r.path == '/api/parties/customer-1') {
        return response({...party(), 'balance': 10 - received.length * 3});
      }
      if (r.path == '/api/settings') {
        return response({'name': 'تجربة', 'collectionAccounts': []});
      }
      if (r.path == '/api/capabilities') return response({'ledgerVersion': 2});
      if (r.path == '/api/dashboard') {
        return response({'summary': {}, 'topDebtors': []});
      }
      return response(page([]));
    });
  }
  Api open() => Api(storage, client: client);
  Future<Api> setup() async {
    final api = open();
    await api.login('0599000001', 'password');
    await api.get('/api/subscription');
    await api.get('/api/settings');
    await api.get('/api/capabilities');
    await api.get('/api/parties/customer-1');
    await api.get('/api/dashboard');
    return api;
  }

  Future<Api> expire() async {
    await setup();
    final saved = jsonDecode((await storage.read('session'))!) as Map;
    saved['refreshTokenExpiresAt'] = DateTime.now()
        .toUtc()
        .subtract(const Duration(seconds: 1))
        .toIso8601String();
    await storage.write('session', jsonEncode(saved));
    final api = open();
    await api.restore();
    return api;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'server deadline immediately exposes login, keeps grace, and rejects a different shop or worker',
    () async {
      final device = Device();
      final api = await device.expire();
      expect(api.needsLogin, true);
      expect(api.signedIn, true);
      expect(api.offlineExpired, false);
      final verified = api.verifiedAt;
      expect((await api.get('/api/parties/customer-1'))['balance'], 10);
      final queued = await api.request(
        'POST',
        '/api/transactions',
        body: movement('first', 'Payment', 3),
      );
      expect(queued['queued'], true);
      await expectLater(
        api.synchronize(),
        throwsA(isA<ApiFailure>().having((e) => e.status, 'status', 401)),
      );
      expect(device.refreshCalls, 0);
      await expectLater(
        api.resumeLogin('0599000001', 'wrong'),
        throwsA(isA<ApiFailure>()),
      );
      device.user = 'worker-2';
      await expectLater(
        api.resumeLogin('0599000002', 'password'),
        throwsA(isA<ApiFailure>()),
      );
      device.user = 'owner-1';
      device.shop = 'shop-2';
      await expectLater(
        api.resumeLogin('0599000001', 'password'),
        throwsA(isA<ApiFailure>()),
      );
      expect(api.verifiedAt, verified);
      expect(api.savedShopId, 'shop-1');
      expect(api.verifiedUserId, 'owner-1');
      expect(api.needsLogin, true);
      expect(device.received, isEmpty);
      device.shop = 'shop-1';
      final session = Session(api)..status = api.lastVerifiedStatus;
      await session.resumeLogin('0599000001', 'password');
      expect(api.needsLogin, false);
      expect(api.isOffline, false);
      expect(device.received, {'first'});
      expect(await api.pendingCount(), 0);
      expect((await api.get('/api/parties/customer-1'))['balance'], 7);
      expect(await api.synchronize(), 0);
    },
  );

  test(
    'offline deadline still locks the app and does not renew from cached subscription',
    () async {
      final device = Device();
      await device.expire();
      final identity =
          jsonDecode((await device.storage.read('offline.identity'))!) as Map;
      identity['verifiedAt'] = DateTime.now()
          .toUtc()
          .subtract(const Duration(days: 8))
          .toIso8601String();
      await device.storage.write('offline.identity', jsonEncode(identity));
      final api = device.open();
      await api.restore();
      await api.get('/api/subscription');
      expect(api.needsLogin, true);
      expect(api.offlineExpired, true);
      await expectLater(
        api.get('/api/parties/customer-1'),
        throwsA(isA<ApiFailure>()),
      );
      await expectLater(
        api.request(
          'POST',
          '/api/transactions',
          body: movement('x', 'Payment', 3),
        ),
        throwsA(isA<ApiFailure>()),
      );
      expect(await api.pendingCount(), 0);
    },
  );

  for (final committed in [false, true]) {
    test(
      'response lost during refresh, committed=$committed, keep work until a definitive reply',
      () async {
        final device = Device();
        final api = await device.setup();
        final verified = api.verifiedAt;
        device.expiredAccess = true;
        device.lost = true;
        device.rotateBeforeDrop = committed;
        final party = await api.get('/api/parties/customer-1');
        expect(party['balance'], 10);
        expect(api.signedIn, isTrue);
        expect(api.isOffline, true);
        expect(api.verifiedAt, verified);
        expect(api.needsLogin, false);
        expect(await device.storage.read('session'), isNotNull);
        final result = await api.request(
          'POST',
          '/api/transactions',
          body: movement('pending', 'Payment', 3),
        );
        expect(result['queued'], true);
        expect((await api.get('/api/parties/customer-1'))['balance'], 7);
        expect(device.refreshCalls, 1);
        if (committed) {
          await expectLater(
            api.synchronize(),
            throwsA(isA<ApiFailure>().having((e) => e.status, 'status', 401)),
          );
          expect(api.signedIn, false);
          expect(await device.storage.read('session'), isNull);
          expect(await api.offlineVault.readOutbox('shop-1'), hasLength(1));
          expect(await api.synchronize(), 0);
          expect(device.refreshCalls, 2);
          device.expiredAccess = false;
          device.user = 'worker-2';
          await api.login('0599000002', 'password');
          await api.get('/api/subscription');
          expect(await api.synchronize(), 0);
          expect(device.received, isEmpty);
          await api.clear();
          device.user = 'owner-1';
          await api.login('0599000001', 'password');
          await api.get('/api/subscription');
        }
        expect(await api.synchronize(), 1);
        expect(await api.synchronize(), 0);
        expect(device.received, {'pending'});
        expect(await api.pendingCount(), 0);
        expect(device.tokens, ['refresh-login', 'refresh-login']);
      },
    );
  }

  test(
    'cold start with a transport failure and no cached settings preserves the local session',
    () async {
      final device = Device();
      final first = device.open();
      await first.login('0599000001', 'password');
      await first.get('/api/subscription');
      device.lost = true;
      final s = Session(device.open());
      await s.initialize();
      expect(s.error, isNull);
      expect(s.startupError, isNull);
      expect(s.api.signedIn, true);
      expect(s.isOffline, true);
      expect(s.active, true);
      expect(s.shopId, 'shop-1');
      expect(s.api.verifiedUserId, 'owner-1');
    },
  );

  testWidgets(
    'expired session shows a login action during the local grace period',
    (t) async {
      final device = Device();
      final api = (await t.runAsync(device.expire))!;
      final session = Session(api)
        ..status = api.lastVerifiedStatus
        ..loading = false;
      t.view.physicalSize = const Size(480, 1250);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        Scope(
          session: session,
          child: const MaterialApp(home: SyncCenterScreen()),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('إعادة تسجيل الدخول'), findsOneWidget);
      await t.tap(find.text('إعادة تسجيل الدخول'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('login-phone')), findsOneWidget);
      await t.tap(find.text('الرجوع دون تغيير الحساب'));
      await t.pumpAndSettle();
      expect(api.signedIn, true);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('home immediately shows login, not a network error, on day 30', (
    t,
  ) async {
    final device = Device();
    final session = (await t.runAsync(() async {
      final s = Session(await device.expire());
      await s.reload();
      return s;
    }))!;
    t.view.physicalSize = const Size(480, 1250);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(DeenBookApp(session: session));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('إعادة تسجيل الدخول'), findsOneWidget);
    expect(find.textContaining('تعذّر الوصول إلى الخادم'), findsNothing);
    expect(device.refreshCalls, 0);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
