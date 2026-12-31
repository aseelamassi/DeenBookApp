// All requests are intercepted in memory. No real shop or network is used.
import 'dart:convert';
import 'package:deenbook/core/api.dart';
import 'package:deenbook/services/export.dart';
import 'package:deenbook/services/receipts.dart';
import 'package:deenbook/core/format.dart';
import 'package:deenbook/core/ledger.dart';
import 'package:deenbook/core/offline_projection.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/transaction.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Json movement(
  String op,
  String kind,
  num amount, {
  String account = 'customer-1',
}) => {
  'operationId': op,
  'partyId': account,
  'kind': kind,
  'amount': amount,
  'method': 'Cash',
  'paidNow': 0,
  'occurredAt': '2026-11-01T12:00:00Z',
};

Future<Api> connect(ResponseBody Function(RequestOptions) handle) async {
  final client = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
  client.httpClientAdapter = Adapter((r) {
    if (r.path == '/api/auth/login') return response(token());
    if (r.path == '/api/subscription') {
      return response({
        'id': 'shop-1',
        'userId': 'owner-1',
        'isOwner': true,
        'active': true,
        'paidUntil': '2099-01-01T00:00:00Z',
        'offlineCatalogVersion': 1,
      });
    }
    return handle(r);
  });
  final api = Api(MemoryStorage(), client: client);
  await api.login('0599000001', 'test-password');
  await api.get('/api/subscription');
  return api;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('01 - a confirmed debt is counted once after disconnecting', () async {
    var online = true;
    var balance = 100;
    final api = await connect((r) {
      if (!online) {
        throw DioException(
          requestOptions: r,
          type: DioExceptionType.connectionError,
        );
      }
      if (r.method == 'POST' && r.path == '/api/transactions') {
        balance += 20;
        return response({...r.data as Map, 'id': 'accepted', 'delta': 20});
      }
      if (r.path == '/api/parties/customer-1') {
        return response({...party(), 'balance': balance});
      }
      throw StateError(r.path);
    });
    await api.get('/api/parties/customer-1');
    await api.request(
      'POST',
      '/api/transactions',
      body: movement('one', 'Debt', 20),
    );
    expect(await api.pendingCount(), 0);
    expect(balance, 120);
    online = false;
    final cached = await api.get('/api/parties/customer-1');
    expect(
      cached['balance'],
      120,
      reason: 'The server already included the debt.',
    );
    final restarted = Api(api.storage, client: api.dio);
    await restarted.restore();
    expect(restarted.isOffline, true);
    expect((await restarted.get('/api/parties/customer-1'))['balance'], 120);
    expect(
      (await restarted.get('/api/customers'))['items'].single['balance'],
      120,
    );
  });

  test('02 - a rejected payment is excluded from confirmed receipts', () {
    final entries = OfflineProjection.pendingEntries([
      {'body': movement('two', 'Payment', 50), 'blocked': true},
    ]);
    expect(entries.single['delta'], 0);
    expect(historyTotals(entries, supplier: false)['received'], 0);
  });

  test('03 - exact settlement does not leave a positive balance', () {
    final entries = OfflineProjection.pendingEntries([
      {'body': movement('a', 'Debt', 0.10)},
      {'body': movement('b', 'Debt', 0.20)},
      {'body': movement('c', 'Payment', 0.30)},
    ]);
    final balance = OfflineProjection.partyDelta('customer-1', entries);
    expect(
      customerBalanceStatus(balance),
      customerBalanceStatus(0),
      reason: 'Remaining value = $balance',
    );
  });

  Future<void> mount(WidgetTester t, Session session, Widget screen) async {
    t.view.physicalSize = const Size(480, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      Scope(
        session: session,
        child: MaterialApp(home: screen),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('06 - retry after HTTP 429 must not queue two payments', (
    t,
  ) async {
    final ids = <String>{};
    final attempts = <String>[];
    final accepted = <String, num>{};
    var limited = true;
    final api = (await t.runAsync(
      () => connect((r) {
        if (r.path == '/api/parties/customer-1') {
          return response({
            ...party(),
            'balance':
                125.5 - accepted.values.fold<num>(0, (sum, n) => sum + n),
          });
        }
        if (r.path != '/api/transactions' || r.method != 'POST') {
          throw StateError(r.path);
        }
        final id = r.data['operationId'] as String;
        ids.add(id);
        attempts.add(jsonEncode(r.data));
        if (limited) {
          return response({'message': 'Rate limited'}, status: 429);
        }
        // The simulated server accepts each operation ID at most once.
        accepted.putIfAbsent(id, () => r.data['amount'] as num);
        return response({...r.data as Map, 'id': id, 'delta': -30});
      }),
    ))!;
    final session = Session(api)
      ..status = api.lastVerifiedStatus
      ..ledgerV2 = true;
    await mount(t, session, TransactionScreen(kind: 'Payment', party: party()));
    await t.enterText(find.byKey(const Key('transaction-amount')), '30');
    t.testTextInput.hide();
    await t.pumpAndSettle();
    const label = 'تأكيد وحفظ الدفعة في دفتر دين ✓';
    Future<void> save(String button) async {
      await t.runAsync(() async {
        await t.tap(find.text(button));
        await t.tap(find.text(button));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await t.pumpAndSettle();
    }

    await save(label);
    expect(ids, hasLength(1));
    expect(await api.pendingCount(), 1);
    limited = false;
    await save('إعادة محاولة حفظ نفس الحركة');
    expect(ids, hasLength(1));
    await t.runAsync(() => api.synchronize());
    expect(attempts, hasLength(2));
    expect(attempts.toSet(), hasLength(1));
    final credited = accepted.values.fold<num>(0, (sum, n) => sum + n);
    expect(
      credited,
      30,
      reason:
          'A single payment should never be credited more than once. Accepted IDs: ${accepted.length}',
    );
  });

  test(
    '07 - a statement after a lost acknowledgement must not double count an existing operation',
    () async {
      final api = await connect((r) {
        if (r.path.endsWith('/statement')) {
          return response({
            'party': {...party(), 'balance': 120},
            'openingBalance': 100,
            'closingBalance': 120,
            'entries': [
              {...movement('lost', 'Debt', 20), 'id': 'remote', 'delta': 20},
            ],
          });
        }
        throw StateError(r.path);
      });
      // Simulate a server accepting the write while its acknowledgement was lost.
      await api.offlineVault.addTransaction(
        'shop-1',
        movement('lost', 'Debt', 20),
        userId: 'owner-1',
      );
      final statement = await api.get('/api/parties/customer-1/statement');
      expect(statement['entries'], hasLength(1));
      expect(statement['closingBalance'], 120);
      expect(statement['party']['balance'], 120);
    },
  );
  test(
    'lost POST reply, restart and concurrent sync credit a payment once',
    () async {
      final accepted = <String, Json>{};
      final attempts = <String>[];
      final api = await connect((r) {
        if (r.path == '/api/auth/refresh') return response(token('two'));
        if (r.path == '/api/transactions' && r.method == 'POST') {
          final data = Json.from(r.data as Map);
          attempts.add(jsonEncode(data));
          final op = data['operationId'] as String;
          accepted.putIfAbsent(
            op,
            () => {...data, 'id': 'server-$op', 'delta': -30},
          );
          if (attempts.length == 1) {
            throw DioException(
              requestOptions: r,
              type: DioExceptionType.receiveTimeout,
            );
          }
          return response(accepted[op]);
        }
        if (r.path == '/api/parties/customer-1') {
          return response({...party(), 'balance': 100 - 30 * accepted.length});
        }
        if (r.path.endsWith('/statement')) {
          return response({
            'party': {...party(), 'balance': 100 - 30 * accepted.length},
            'openingBalance': 100,
            'closingBalance': 100 - 30 * accepted.length,
            'entries': accepted.values.toList(),
          });
        }
        throw StateError(r.path);
      });
      await api.get('/api/parties/customer-1');
      final result = await api.request(
        'POST',
        '/api/transactions',
        body: movement('payment-1', 'Payment', 30),
      );
      expect(result['queued'], isTrue);
      expect((await api.get('/api/parties/customer-1'))['balance'], 70);
      final fresh = Api(api.storage, client: api.dio);
      await fresh.restore();
      await fresh.get('/api/subscription');
      // First screen after reconnection is the card, before a manual statement read.
      expect((await fresh.get('/api/parties/customer-1'))['balance'], 70);
      final statement = await fresh.get('/api/parties/customer-1/statement');
      expect(statement['currentBalance'], 70);
      expect(statement['party']['balance'], 70);
      expect(statement['closingBalance'], 70);
      expect(statement['entries'], hasLength(1));
      expect((await fresh.get('/api/parties/customer-1'))['balance'], 70);
      expect(await fresh.pendingCount(), 1);
      await Future.wait([fresh.synchronize(), fresh.synchronize()]);
      expect(attempts, hasLength(2));
      expect(attempts.toSet(), hasLength(1));
      expect(accepted, hasLength(1));
      expect(await fresh.pendingCount(), 0);
      expect((await fresh.get('/api/parties/customer-1'))['balance'], 70);
      // Same amount and date, explicitly new user intent.
      await fresh.request(
        'POST',
        '/api/transactions',
        body: movement('payment-2', 'Payment', 30),
      );
      expect(accepted, hasLength(2));
      expect((await fresh.get('/api/parties/customer-1'))['balance'], 40);
    },
  );

  test(
    'two pending operations: a partial acknowledgement never persists the other preview',
    () async {
      final api = await connect((r) {
        if (r.path == '/api/transactions') {
          if (r.data['operationId'] == 'second') {
            return response({}, status: 429);
          }
          return response({...r.data as Map, 'id': 'remote', 'delta': 20});
        }
        if (r.path == '/api/parties/customer-1') {
          return response({...party(), 'balance': 120});
        }
        throw StateError(r.path);
      });
      for (final m in [
        movement('first', 'Debt', 20),
        movement('second', 'Payment', 5),
      ]) {
        await api.offlineVault.addTransaction('shop-1', m, userId: 'owner-1');
      }
      await expectLater(api.synchronize(), throwsA(isA<ApiFailure>()));
      expect(await api.pendingCount(), 1);
      final raw = await api.offlineVault.readSnapshot(
        'shop-1',
        '/api/parties/customer-1',
        null,
      );
      expect(raw['balance'], 120);
      expect(raw.containsKey('confirmedBalance'), false);
      final card = await api.get('/api/parties/customer-1');
      expect(card['confirmedBalance'], 120);
      expect(card['balance'], 115);
    },
  );

  test(
    'date filters, repeated IDs and same-value payments are reconciled separately',
    () {
      final paid = movement('accepted', 'Payment', 5);
      final pending = OfflineProjection.pendingEntries([
        {'body': paid},
        {'body': movement('separate', 'Payment', 5)},
        {'body': movement('separate', 'Payment', 5)},
        {
          'body': {
            ...movement('later', 'Debt', 25),
            'occurredAt': '2026-12-01T00:00:00Z',
          },
        },
        {'body': movement('foreign', 'Debt', 45, account: 'customer-2')},
      ]);
      final s = OfflineProjection.statement(
        {
          'party': {...party(), 'balance': 95},
          'openingBalance': 100,
          'closingBalance': 95,
          'entries': [
            {...paid, 'id': 'server', 'delta': -5},
          ],
        },
        'customer-1',
        pending,
        {'to': '2026-12-01T00:00:00Z'},
      );
      expect(s['entries'], hasLength(2));
      expect(s['party']['balance'], 115);
      expect(s['currentBalance'], 115);
      expect(s['closingBalance'], 90);
      expect(confirmedStatement(s)['closingBalance'], 95);
    },
  );

  test(
    'cash, invoices and returns use only posted amounts in PDF, text and totals',
    () async {
      final entries = <Json>[
        {...movement('p', 'Payment', 30), 'id': 'p', 'delta': -30},
        {...movement('d', 'Debt', 10.20), 'discount': 0.10, 'paidNow': 2.10},
        {...movement('r', 'Return', 3), 'delta': -3},
        {...movement('blocked', 'Payment', 50), 'offlineBlocked': true},
        {...movement('waiting', 'Payment', 60), 'pendingConfirmation': true},
        {...movement('void', 'Debt', 70), 'voidedAt': '2026-11-01'},
        {
          ...movement('offline', 'Debt', 80),
          'offlinePending': true,
          'paidNow': 40,
        },
        {...movement('queued', 'Return', 90), 'queued': true},
      ];
      final source = <String, dynamic>{
        'party': party(),
        'openingBalance': 100,
        'closingBalance': 999,
        'entries': entries,
      };
      final s = confirmedStatement(source);
      expect(s['closingBalance'], 75);
      expect(s['omittedCount'], 5);
      expect(runningStatement(s).map((e) => e['balanceAfter']), [70, 78, 75]);
      expect(historyTotals(entries, supplier: false), {
        'invoices': 10.10,
        'received': 32.10,
        'paid': 0,
        'returns': 3,
        'pendingCount': 1,
      });
      expect(historyTotals(entries, supplier: true)['paid'], 32.10);
      final text = Receipts.statementText(source, 'متجر تجريبي');
      expect(text, contains('75.00'));
      expect(text, contains('دفع فوري 2.10'));
      expect(text, isNot(contains('999.00')));
      expect(text, isNot(contains('50.00')));
      expect(text, isNot(contains('60.00')));
      final csv = Exports.historyCsvText(entries, {});
      expect(csv, isNot(contains('50.00')));
      expect(csv, contains('غير محتسبة'));
      final pdf = await Exports.statementBytes('متجر تجريبي', source);
      expect(ascii.decode(pdf.take(5).toList()), '%PDF-');
      expect(source['closingBalance'], 999);
      expect(entries, hasLength(8));
    },
  );

  test(
    'unavailable period balances are not replaced with zero in a partial export',
    () {
      final s = <String, dynamic>{
        'party': party(),
        'entries': [movement('payment', 'Payment', 20)],
        'openingBalance': null,
        'closingBalance': 100,
        'offlinePartial': true,
      };
      expect(confirmedStatement(s)['closingBalance'], isNull);
      expect(runningStatement(s).single['balanceAfter'], isNull);
      final text = Receipts.statementText(s, 'تجريبي');
      expect(text, contains('غير متاح'));
      expect(text, contains('جزئي'));
      expect(text, isNot(contains('100.00')));
    },
  );

  test('only a confirmed server payment can generate a receipt', () {
    final payment = {...movement('p', 'Payment', 30), 'id': 'real'};
    expect(canIssuePaymentReceipt(payment), isTrue);
    for (final flags in <Json>[
      {'offlinePending': true},
      {'offlineBlocked': true},
      {'queued': true},
      {'pendingConfirmation': true},
      {'voidedAt': '2026-11-01'},
      {'offlineLedgerAction': 'void'},
      {'id': 'local:p'},
      {'id': null},
      {'kind': 'Debt'},
    ]) {
      expect(
        canIssuePaymentReceipt({...payment, ...flags}),
        isFalse,
        reason: '$flags',
      );
    }
  });

  test(
    'card, filters, overview and dashboard settle to zero with no residual agorot',
    () async {
      final card = {...party(), 'balance': 0.1};
      final api = await connect((r) {
        if (r.path == '/api/customers') return response(page([card]));
        if (r.path == '/api/customers/overview') {
          return response({
            'outstanding': 0.1,
            'owing': 1,
            'settled': 0,
            'credit': 0,
          });
        }
        if (r.path == '/api/dashboard') {
          return response({
            'topDebtors': [card],
            'summary': {'receivables': 0.1},
          });
        }
        if (r.path == '/api/parties/customer-1') return response(card);
        throw DioException(
          requestOptions: r,
          type: DioExceptionType.connectionError,
        );
      });
      await api.get('/api/customers');
      for (final body in [
        movement('a', 'Debt', 0.2),
        movement('b', 'Payment', 0.3),
      ]) {
        await api.offlineVault.addTransaction(
          'shop-1',
          body,
          userId: 'owner-1',
        );
      }
      final current = await api.get('/api/parties/customer-1');
      expect(current['balance'], 0);
      expect(customerBalanceStatus(current['balance']), 'خالص');
      final overview = await api.get('/api/customers/overview');
      expect(overview['outstanding'], 0);
      expect(overview['owing'], 0);
      expect(overview['settled'], 1);
      final dashboard = await api.get('/api/dashboard');
      expect(dashboard['summary']['receivables'], 0);
      expect(dashboard['topDebtors'], isEmpty);
      await expectLater(
        api.get('/api/unavailable'),
        throwsA(isA<ApiFailure>()),
      );
      final result = await api.get(
        '/api/customers',
        query: {'filter': 'settled'},
      );
      expect(result['items'], hasLength(1));
    },
  );
  test(
    'a historical statement does not overwrite the latest cached card',
    () async {
      var online = true;
      final api = await connect((r) {
        if (!online) {
          throw DioException(
            requestOptions: r,
            type: DioExceptionType.connectionError,
          );
        }
        if (r.path == '/api/parties/customer-1') {
          return response({...party(), 'balance': 150});
        }
        if (r.path.endsWith('/statement')) {
          return response({
            'party': {...party(), 'balance': 90},
            'openingBalance': 90,
            'closingBalance': 90,
            'entries': [],
          });
        }
        throw StateError(r.path);
      });
      await api.get('/api/parties/customer-1');
      final s = await api.get(
        '/api/parties/customer-1/statement',
        query: {'to': '2026-01-01T00:00:00Z'},
      );
      expect(s['closingBalance'], 90);
      online = false;
      expect((await api.get('/api/parties/customer-1'))['balance'], 150);
      expect(
        (await api.offlineVault.findParty('shop-1', 'customer-1'))?['balance'],
        150,
      );
    },
  );

  test(
    'opening balance of a local-only party is not confirmed or exported',
    () async {
      final api = await connect((r) => throw StateError(r.path));
      final created = await api.request(
        'POST',
        '/api/customers',
        body: {'name': 'تجربة', 'openingBalance': 123.45},
      );
      final s = await api.get('/api/parties/${created['id']}/statement');
      expect(s['party']['balance'], 123.45);
      expect(confirmedStatement(s)['openingBalance'], isNull);
      expect(Receipts.statementText(s, 'تجربة'), isNot(contains('123.45')));
    },
  );
}
