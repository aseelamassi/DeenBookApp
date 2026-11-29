import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/offline.dart';

import 'support/fakes.dart';

void main() {
  test(
    'outbox is durable, tenant-isolated and deduplicates operationId',
    () async {
      final store = MemoryStorage();
      final first = OfflineVault(store);
      final body = <String, dynamic>{
        'operationId': 'operation-one',
        'partyId': 'party-1',
        'kind': 'Debt',
        'amount': 15.5,
      };
      await first.addTransaction('shop-a', body);
      await first.addTransaction('shop-a', body);
      expect((await OfflineVault(store).readOutbox('shop-a')).length, 1);
      expect(await OfflineVault(store).readOutbox('shop-b'), isEmpty);
      await first.blockTransaction(
        'shop-a',
        'operation-one',
        'invalid request',
      );
      expect((await first.readOutbox('shop-a')).single['blocked'], true);
      await first.removeTransaction('shop-a', 'operation-one');
      expect(await first.readOutbox('shop-a'), isEmpty);
    },
  );

  test(
    'GET falls back to stored snapshot and queue sync reuses the same ID',
    () async {
      final store = MemoryStorage();
      var internet = true;
      final posted = <String>[];
      final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
      dio.httpClientAdapter = Adapter((r) {
        if (r.path == '/api/auth/login') return response(token());
        if (!internet) {
          throw DioException(
            requestOptions: r,
            type: DioExceptionType.connectionError,
          );
        }
        if (r.path == '/api/subscription') {
          return response({
            'id': 'shop-a',
            'userId': 'owner-a', 'isOwner': true,
            'name': 'محل التجربة',
            'active': true,
            'suspended': false,
            'paidUntil': DateTime.now()
                .add(const Duration(days: 5))
                .toUtc()
                .toIso8601String(),
            'isTrial': true,
            'trialDaysRemaining': 5,
          });
        }
        if (r.path == '/api/dashboard') {
          return response({
            'summary': {'receivables': 20},
          });
        }
        if (r.path == '/api/transactions' && r.method == 'POST') {
          posted.add('${r.data['operationId']}');
          return response({...r.data as Map, 'id': 'entry-1'});
        }
        if (r.path == '/api/parties/party-1') {
          return response({...party(), 'id': 'party-1'});
        }
        return response({});
      });
      final api = Api(store, client: dio);
      await api.login('0599000001', 'test');
      await api.get('/api/subscription');
      expect((await api.get('/api/dashboard'))['summary']['receivables'], 20);

      internet = false;
      expect((await api.get('/api/dashboard'))['summary']['receivables'], 20);
      expect(api.isOffline, isTrue);
      final saved = await api.request(
        'POST',
        '/api/transactions',
        body: {
          'operationId': 'once',
          'kind': 'Debt',
          'partyId': 'party-1',
          'amount': 10,
        },
      );
      expect(saved['queued'], isTrue);
      expect(await api.pendingCount(), 1);
      internet = true;
      expect(await api.synchronize(), 1);
      expect(await api.pendingCount(), 0);
      expect(posted, ['once']);
    },
  );

  for (final partialIndex in [false, true]) {
    test('dashboard includes offline opening balances (partial index: $partialIndex)', () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
      final api = Api(MemoryStorage(), client: dio);
      var online = true;
      const receivables = 125.5;
      const payables = 250;
      dio.httpClientAdapter = Adapter((request) {
        if (!online) {
          throw DioException(
            requestOptions: request,
            type: DioExceptionType.connectionError,
          );
        }
        switch (request.path) {
          case '/api/auth/login':
            return response(token());
          case '/api/subscription':
            return response({
              'id': 'shop-1',
              'userId': 'owner-1',
              'isOwner': true,
              'active': true,
              'paidUntil': '2099-01-01T00:00:00Z',
              'offlineCatalogVersion': 1,
            });
          case '/api/dashboard':
            return response({
              'summary': {'receivables': receivables, 'payables': payables},
              'topDebtors': [party()],
            });
          case '/api/customers':
            return response(page([party()]));
          case '/api/suppliers':
            return response(page([{...party(supplier: true), 'balance': payables}]));
          case '/api/customers/overview':
            return response({'total': 1, 'owing': 1, 'outstanding': receivables});
          case '/api/suppliers/overview':
            return response({'total': 1, 'owing': 1, 'outstanding': payables});
          default:
            throw StateError('Unexpected request: ${request.path}');
        }
      });

      await api.login('0599000001', 'password');
      await api.get('/api/subscription');
      await api.get('/api/dashboard');
      if (!partialIndex) {
        await api.get('/api/customers');
        await api.get('/api/suppliers');
        await api.get('/api/customers/overview');
        await api.get('/api/suppliers/overview');
      }
      online = false;
      await api.get('/api/dashboard');
      expect(api.isOffline, isTrue);

      final customer = await api.request(
        'POST', '/api/customers', body: {'name': 'New customer', 'openingBalance': 300.25},
      );
      final supplier = await api.request(
        'POST', '/api/suppliers', body: {'name': 'New supplier', 'openingBalance': 400},
      );
      final creditCustomer = await api.request(
        'POST', '/api/customers', body: {'name': 'Customer with credit', 'openingBalance': -50},
      );
      expect(customer['queued'], isTrue);
      expect(supplier['queued'], isTrue);
      expect(creditCustomer['queued'], isTrue);

      var dashboard = await api.get('/api/dashboard');
      expect(dashboard['summary']['receivables'], receivables + 300.25);
      expect(dashboard['summary']['payables'], payables + 400);
      expect(dashboard['topDebtors'].first['id'], customer['id']);
      expect(dashboard['topDebtors'].first['balance'], 300.25);

      await api.request('POST', '/api/transactions', body: {
        'operationId': 'payment',
        'partyId': customer['id'],
        'kind': 'Payment',
        'amount': 25,
      });
      await api.request('POST', '/api/transactions', body: {
        'operationId': 'debt-offset-by-credit',
        'partyId': creditCustomer['id'],
        'kind': 'Debt',
        'amount': 20,
      });

      dashboard = await api.get('/api/dashboard');
      expect(dashboard['summary']['receivables'], receivables + 275.25);
      expect(dashboard['summary']['payables'], payables + 400);
      expect(dashboard['topDebtors'].first['balance'], 275.25);
      if (!partialIndex) {
        final customers = await api.get('/api/customers/overview');
        final suppliers = await api.get('/api/suppliers/overview');
        expect(customers['outstanding'], dashboard['summary']['receivables']);
        expect(suppliers['outstanding'], dashboard['summary']['payables']);
      }
    });
  }

  test(
    'offline session can reopen only while last verification is fresh',
    () async {
      final store = MemoryStorage();
      final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
      dio.httpClientAdapter = Adapter((r) {
        if (r.path.endsWith('/login')) return response(token());
        if (r.path == '/api/subscription') {
          return response({
            'id': 'shop-a',
            'userId': 'owner-a', 'isOwner': true,
            'name': 'محل',
            'active': true,
            'suspended': false,
            'paidUntil': DateTime.now()
                .add(const Duration(days: 3))
                .toUtc()
                .toIso8601String(),
          });
        }
        return response({});
      });
      final online = Api(store, client: dio);
      await online.login('0599000001', 'password');
      await online.get('/api/subscription');
      final offlineDio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
      offlineDio.httpClientAdapter = Adapter(
        (r) => throw DioException(
          requestOptions: r,
          type: DioExceptionType.connectionError,
        ),
      );
      final restored = Api(store, client: offlineDio);
      await restored.restore();
      expect(restored.signedIn, isTrue);
      expect(restored.isOffline, isTrue);
      expect((await restored.get('/api/subscription'))['name'], 'محل');
    },
  );
}
