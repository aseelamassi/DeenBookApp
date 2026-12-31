import 'dart:convert';
import 'dart:io';
import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/storage.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/core/sync_plan.dart';
import 'package:deenbook/features/sync_center.dart';
import 'package:deenbook/features/transaction.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'support/fakes.dart';
import 'phase2_regression_test.dart' show movement, connect;

const tea = <String, dynamic>{
  'name': 'شاي',
  'unit': 'قطعة',
  'category': 'عام',
  'pricingMode': 'Piece',
  'salePrice': 10,
  'purchasePrice': 0,
};
const shop = 'shop-1',
    owner = 'owner-1',
    tx = '/api/transactions',
    products = '/api/products';
const card = '/api/parties/customer-1';

Json detailed(String product) => {
  ...movement('debt', 'Debt', 10),
  'items': [
    {
      'productId': product,
      'unit': 'قطعة',
      'name': 'شاي',
      'quantity': 1,
      'unitPrice': 10,
      'total': 10,
    },
  ],
};
Future<void> queue(Api api, Json body) =>
    api.offlineVault.addTransaction(shop, body, userId: owner);
Future<void> mount(WidgetTester t, Session s, Widget screen) async {
  t.view.physicalSize = const Size(480, 1400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    Scope(
      session: s,
      child: MaterialApp(home: screen),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'rejected product holds only linked debt, survives restart, and correction keeps client ID and balance 7',
    () async {
      final submitted = <String>[];
      final productsSent = <String>[];
      final accepted = <String, num>{};
      final api = await connect((r) {
        if (r.path == '/api/auth/refresh') return response(token('new'));
        if (r.path == products) {
          expect(r.method, 'POST');
          productsSent.add(r.headers['X-Offline-Operation'] as String);
          if (r.data['purchasePrice'] == 0) {
            return response({'message': 'أدخل سعر الشراء'}, status: 400);
          }
          return response({...r.data as Map, 'id': r.data['clientId']});
        }
        if (r.path == tx) {
          final op = r.data['operationId'] as String;
          submitted.add(op);
          accepted.putIfAbsent(op, () => op == 'debt' ? 10 : -3);
          return response({
            ...r.data as Map,
            'id': 'server-$op',
            'delta': accepted[op],
          });
        }
        if (r.path == card) {
          return response({
            ...party(),
            'balance': accepted.values.fold<num>(0, (a, b) => a + b),
          });
        }
        if (r.path == '/api/auth/logout') return response({});
        throw StateError(r.path);
      });
      final product = await api.request('POST', products, body: tea);
      final debt = detailed(product['id']);
      expect((await api.request('POST', tx, body: debt))['queued'], true);
      await queue(api, movement('payment', 'Payment', 3));
      await expectLater(
        api.synchronize(),
        throwsA(isA<ApiFailure>().having((e) => e.completed, 'completed', 1)),
      );
      expect(submitted, ['payment']);
      expect(
        (await api.pendingCatalog()).single['lastError'],
        'أدخل سعر الشراء',
      );
      final restored = Api(api.storage, client: api.dio);
      await restored.restore();
      await restored.get('/api/subscription');
      await expectLater(restored.synchronize(), throwsA(isA<ApiFailure>()));
      expect(submitted, ['payment']);
      expect(productsSent, hasLength(1));
      final fixed = await restored.request(
        'PUT',
        '$products/${product['id']}',
        body: {...tea, 'purchasePrice': 4},
      );
      expect(fixed['id'], product['id']);
      final pending = (await restored.pendingCatalog()).single;
      expect(pending['method'], 'POST');
      expect(pending['body']['clientId'], product['id']);
      expect(pending['lastError'], isNull);
      expect((await restored.currentOutbox()).single['body'], debt);
      expect(await restored.synchronize(), 2);
      expect(await restored.synchronize(), 0);
      expect(productsSent.toSet(), hasLength(2));
      expect(submitted, ['payment', 'debt']);
      expect((await restored.get(card))['balance'], 7);
      expect(await restored.pendingCount(), 0);
      await restored.logout();
      expect(restored.signedIn, false);
    },
  );

  test(
    'an unrelated online payment does not have to wait for catalog synchronization',
    () async {
      final calls = <String>[];
      final api = await connect((r) {
        if (r.path == products) {
          return response({'message': 'مرفوض'}, status: 422);
        }
        if (r.path == tx) {
          calls.add(r.data['operationId']);
          return response({...r.data as Map, 'id': 'posted'});
        }
        if (r.path == card) return response(party());
        throw StateError(r.path);
      });
      await api.request('POST', products, body: tea);
      await expectLater(api.synchronize(), throwsA(isA<ApiFailure>()));
      final saved = await api.request(
        'POST',
        tx,
        body: movement('independent', 'Payment', 3),
      );
      expect(saved['id'], 'posted');
      expect(calls, ['independent']);
      expect(await api.pendingCount(), 1);
    },
  );

  test(
    'legacy rejection can replay unchanged with original header and client ID',
    () async {
      final ids = <String>[];
      final api = await connect((r) {
        ids.add(r.headers['X-Offline-Operation']);
        return response({...r.data as Map, 'id': r.data['clientId']});
      });
      final saved = await api.request('POST', products, body: tea);
      final old = (await api.pendingCatalog()).single;
      await api.offlineCatalog.error(
        shop,
        owner,
        old['operationId'],
        'رفض سابق',
      );
      await api.retryRejected(old['operationId'], catalog: true);
      expect(await api.synchronize(), 1);
      expect(ids, [old['operationId']]);
      expect(
        (await api.offlineVault.indexedItems(shop, products)).single['id'],
        saved['id'],
      );
    },
  );

  test('stable order handles clock skew, party references and later edits', () {
    final create = <String, dynamic>{
      'kind': 'CatalogMutation',
      'method': 'POST',
      'collection': '/api/customers',
      'entityId': 'customer-1',
      'operationId': 'p',
      'savedAt': '3',
      'body': {},
    };
    final edit = {
      ...create,
      'operationId': 'edit',
      'method': 'PUT',
      'savedAt': '2',
    };
    final debt = <String, dynamic>{
      'operationId': 'debt',
      'body': movement('debt', 'Debt', 4),
      'savedAt': '1',
    };
    expect(SyncPlan.order([debt], [edit, create]), [create, debt, edit]);
    expect(SyncPlan.dependency(debt, [create]), 'customer-1');
    expect(SyncPlan.dependency(edit, [create]), 'customer-1');
    expect(SyncPlan.dependency(debt, [edit]), isNull);
  });

  for (final status in [408, 429, 500, 503]) {
    test('HTTP $status keeps the original catalog intent for retry', () async {
      final sent = <String>[];
      final api = await connect((r) {
        sent.add(jsonEncode([r.headers['X-Offline-Operation'], r.data]));
        if (sent.length == 1) return response({}, status: status);
        return response({...r.data as Map, 'id': r.data['clientId']});
      });
      await api.request('POST', products, body: tea);
      await expectLater(api.synchronize(), throwsA(isA<ApiFailure>()));
      expect((await api.pendingCatalog()).single['lastError'], isNull);
      expect(await api.synchronize(), 1);
      expect(sent[0], sent[1]);
    });
  }

  test(
    'a rejected financial request does not block an unrelated catalog or movement',
    () async {
      final ids = <String>[];
      final api = await connect((r) {
        if (r.path == products) {
          return response({...r.data as Map, 'id': r.data['clientId']});
        }
        if (r.path == card) return response(party());
        ids.add(r.data['operationId']);
        if (ids.last == 'bad') {
          return response({'message': 'مبلغ مرفوض'}, status: 400);
        }
        return response({...r.data as Map, 'id': 'good'});
      });
      await queue(api, movement('bad', 'Debt', 20));
      await api.request('POST', products, body: tea);
      await queue(api, movement('good', 'Payment', 3));
      await expectLater(api.synchronize(), throwsA(isA<ApiFailure>()));
      expect(ids, ['bad', 'good']);
      expect((await api.currentOutbox()).single['blocked'], true);
      expect(await api.pendingCatalog(), isEmpty);
    },
  );

  test(
    'a correction clears only linked records after a matching acknowledgement',
    () async {
      var acknowledged = false;
      final api = await connect((r) {
        if (r.path == card) return response(party());
        if (r.path == '/api/auth/logout') return response({});
        expect(r.data.containsKey('replacesOperationId'), false);
        expect(r.data.containsKey('_replacesOperationId'), false);
        final op = r.data['operationId'];
        if (op == 'bad' || op == 'other') {
          return response({'message': 'مرفوض'}, status: 422);
        }
        return response({
          ...r.data as Map,
          'id': 'server',
          'operationId': acknowledged ? op : 'wrong',
        });
      });
      for (final id in ['bad', 'other']) {
        await expectLater(
          api.request('POST', tx, body: movement(id, 'Payment', 10)),
          throwsA(isA<ApiFailure>()),
        );
      }
      await expectLater(
        api.request(
          'POST',
          tx,
          body: movement('cross', 'Debt', 5),
          replacesOperationId: 'bad',
        ),
        throwsStateError,
      );
      final updated = movement('fixed', 'Payment', 9);
      final reply = await api.request(
        'POST',
        tx,
        body: updated,
        replacesOperationId: 'bad',
      );
      expect(reply['queued'], true);
      expect(await api.pendingCount(), 3);
      await expectLater(api.logout(), throwsA(isA<ApiFailure>()));
      acknowledged = true;
      await expectLater(api.synchronize(), throwsA(isA<ApiFailure>()));
      expect((await api.currentOutbox()).single['operationId'], 'other');
      await api.request(
        'POST',
        tx,
        body: movement('fixed-again', 'Payment', 9),
        replacesOperationId: 'other',
      );
      expect(await api.pendingCount(), 0);
      await api.logout();
      expect(api.signedIn, isFalse);
    },
  );

  test(
    'failed corrections do not erase the original and are settled together on success',
    () async {
      final api = await connect((r) {
        if (r.path == card) return response(party());
        if (r.data['amount'] > 3) {
          return response({'message': 'خطأ في القيمة'}, status: 400);
        }
        return response({...r.data as Map, 'id': 'accepted'});
      });
      await expectLater(
        api.request('POST', tx, body: movement('old', 'Payment', 10)),
        throwsA(isA<ApiFailure>()),
      );
      await expectLater(
        api.request(
          'POST',
          tx,
          body: movement('revision', 'Payment', 9),
          replacesOperationId: 'old',
        ),
        throwsA(isA<ApiFailure>()),
      );
      expect(await api.pendingCount(), 2);
      await api.request(
        'POST',
        tx,
        body: movement('last', 'Payment', 3),
        replacesOperationId: 'revision',
      );
      expect(await api.pendingCount(), 0);
    },
  );

  testWidgets(
    'sync center distinguishes a rejected product and a dependent debt',
    (t) async {
      final api = (await t.runAsync(() async {
        final api = await connect(
          (r) => response({'message': 'سعر الشراء مرفوض'}, status: 400),
        );
        final product = await api.request('POST', products, body: tea);
        await queue(api, detailed(product['id']));
        await expectLater(api.synchronize(), throwsA(isA<ApiFailure>()));
        return api;
      }))!;
      final s = Session(api)..status = api.lastVerifiedStatus;
      await mount(t, s, const SyncCenterScreen());
      expect(find.textContaining('سعر الشراء مرفوض'), findsOneWidget);
      expect(find.textContaining('طلبات مرفوضة 1'), findsOneWidget);
      expect(find.textContaining('أقدم طلب محفوظ'), findsOneWidget);
      expect(find.textContaining('بانتظار تصحيح شاي'), findsOneWidget);
      final fix = find.text('تصحيح السجل مع الاحتفاظ بروابطه');
      await t.ensureVisible(fix);
      await t.tap(fix);
      await t.pumpAndSettle();
      expect(find.text('تعديل الصنف'), findsOneWidget);
      expect(find.text('شاي'), findsWidgets);
    },
  );

  testWidgets(
    'editing an immediately rejected payment resolves the exact old queue record',
    (t) async {
      final posted = <String>[];
      final api = (await t.runAsync(
        () => connect((r) {
          if (r.path == card) return response(party());
          if (r.path == tx) {
            posted.add(r.data['operationId']);
            if (posted.length == 1) {
              return response({'message': 'راجع القيمة'}, status: 400);
            }
            return response({...r.data as Map, 'id': 'accepted'});
          }
          if (r.path == '/api/settings') return response({});
          throw StateError(r.path);
        }),
      ))!;
      final s = Session(api)
        ..status = api.lastVerifiedStatus
        ..ledgerV2 = true;
      await mount(t, s, TransactionScreen(kind: 'Payment', party: party()));
      for (final amount in ['30', '29']) {
        await t.enterText(find.byKey(const Key('transaction-amount')), amount);
        t.testTextInput.hide();
        await t.pumpAndSettle();
        await t.runAsync(() async {
          await t.tap(find.text('تأكيد وحفظ الدفعة في دفتر دين ✓'));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await t.pumpAndSettle();
        if (amount == '30') {
          expect((await api.currentOutbox()).single['blocked'], true);
        }
      }
      expect(posted.toSet(), hasLength(2));
      expect(await api.pendingCount(), 0);
    },
  );

  test(
    'iOS has both usage descriptions and permission denial leaves a path without a photo',
    () {
      final plist = File('ios/Runner/Info.plist').readAsStringSync();
      for (final key in [
        'NSCameraUsageDescription',
        'NSPhotoLibraryUsageDescription',
      ]) {
        expect(
          RegExp('<key>$key</key>\\s*<string>[^<]+</string>').allMatches(plist),
          hasLength(1),
        );
      }
      expect(
        invoiceImageError(ImageSource.camera, 'camera_access_denied'),
        contains('الكاميرا'),
      );
      expect(
        invoiceImageError(ImageSource.gallery, 'photo_access_denied'),
        contains('الصور'),
      );
      expect(
        invoiceImageError(ImageSource.gallery, 'photo_access_restricted'),
        contains('دون صورة'),
      );
    },
  );
  test(
    '04 - a rejected new customer should not block an independent payment',
    () async {
      final sent = <String>[];
      final api = await connect((r) {
        if (r.path == '/api/customers') {
          return response({'message': 'Duplicate'}, status: 409);
        }
        if (r.path == '/api/transactions') {
          sent.add(r.data['operationId'] as String);
          return response({...r.data as Map, 'id': 'accepted'});
        }
        if (r.path == '/api/parties/customer-1') return response(party());
        throw StateError(r.path);
      });
      final local = await api.request(
        'POST',
        '/api/customers',
        body: {'name': 'New customer'},
      );
      await api.request(
        'POST',
        '/api/transactions',
        body: movement('dependent', 'Debt', 10, account: local['id'] as String),
      );
      await api.request(
        'POST',
        '/api/transactions',
        body: movement('independent', 'Payment', 30),
      );
      for (var i = 0; i < 2; i++) {
        try {
          await api.synchronize();
        } on ApiFailure {
          /* Conflict stays visible. */
        }
      }
      expect((await api.pendingCatalog()).single['lastError'], isNotNull);
      expect(sent, [
        'independent',
      ], reason: 'Only the debt depends on the rejected customer.');
    },
  );

  test('a delayed acknowledgement clears only the matching draft', () async {
    final api = await connect((r) {
      if (r.path == card) return response(party());
      return response({
        ...r.data as Map,
        'id': 'server-${r.data['operationId']}',
      });
    });
    final draft = PendingOperation(api.storage, shop, userId: owner);
    final one = movement('draft-1', 'Payment', 7);
    await draft.save(one);
    await queue(api, one);
    expect(await api.synchronize(), 1);
    expect(await draft.read(), isNull);
    final two = movement('draft-2', 'Payment', 8);
    await draft.save(two);
    await queue(api, one);
    expect(await api.synchronize(), 1);
    expect(await draft.read(), two);
    await Future.wait([
      draft.clearIfConfirmed('draft-2'),
      PendingOperation(api.storage, shop, userId: owner).save(one),
    ]);
    expect(await draft.read(), one);
  });
}
