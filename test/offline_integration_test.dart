import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/session.dart';

import 'support/fakes.dart';

void main() {
  test('offline debt is immediately visible in cached customers and statement', () async {
    final memory = MemoryStorage();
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
      if (r.path == '/api/transactions' && r.method == 'POST') {
        posted.add('${r.data['operationId']}');
        return response({...r.data as Map, 'id': 'confirmed-entry'});
      }
      if (r.path == '/api/subscription') {
        return response({
          'id': 'shop-1', 'userId': 'owner-1', 'isOwner': true, 'name': 'محل', 'active': true,
          'paidUntil': DateTime.now().toUtc().add(const Duration(days: 10)).toIso8601String(),
        });
      }
      if (r.path == '/api/customers') return response(page([party()]));
      if (r.path == '/api/parties/customer-1') return response(party());
      if (r.path == '/api/parties/customer-1/statement') {
        return response({
          'party': party(), 'entries': <dynamic>[],
          'openingBalance': 125.5, 'closingBalance': 125.5,
        });
      }
      return response({});
    });

    final api = Api(memory, client: dio);
    await api.login('0599000001', 'password');
    await api.get('/api/subscription');
    await api.get('/api/customers', query: {
      'search': '', 'sort': 'balance', 'page': 1, 'size': 30,
    });
    await api.get('/api/parties/customer-1/statement');
    internet = false;
    final locallySaved = await api.request('POST', '/api/transactions', body: {
      'operationId': 'offline-one', 'partyId': 'customer-1',
      'kind': 'Debt', 'amount': 70, 'paidNow': 10,
      'method': 'Cash', 'occurredAt': '2026-11-13T20:00:00Z',
    });
    expect(locallySaved['queued'], true);
    expect(await api.pendingCount(), 1);
    final customers = await api.get('/api/customers', query: {
      'search': 'أحمد', 'sort': 'name', 'page': 1, 'size': 30,
    });
    expect((customers['items'] as List).single['balance'], 185.5);
    final statement = await api.get('/api/parties/customer-1/statement');
    expect((statement['entries'] as List).single['offlinePending'], true);
    expect(statement['closingBalance'], 185.5);

    internet = true;
    expect(await api.synchronize(), 1);
    expect(await api.pendingCount(), 0);
    expect(posted, ['offline-one']);
  });

  test('online confirmation errors retain the queue and show the cause', () async {
    final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
    final api = Api(MemoryStorage(), client: dio);
    final posted = <String>[];
    var validReceipt = false;
    var canReadParty = false;
    dio.httpClientAdapter = Adapter((request) {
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
          });
        case '/api/transactions':
          posted.add(request.data['operationId'] as String);
          return response({
            if (validReceipt) ...request.data as Map,
            'id': 'confirmed-entry',
          });
        case '/api/parties/customer-1':
          return canReadParty
              ? response(party())
              : response({'message': 'تعذّر قراءة الحساب'}, status: 404);
        case '/api/settings':
          return response({});
        default:
          throw StateError('Unexpected request: ${request.path}');
      }
    });
    final session = Session(api);
    addTearDown(session.dispose);
    await api.login('0599000001', 'password');
    session.status = await api.get('/api/subscription');
    final saved = await api.request('POST', '/api/transactions', body: {
      'operationId': 'same-id',
      'partyId': 'customer-1',
      'kind': 'Debt',
      'amount': 20,
    });
    expect(saved['queued'], isTrue);
    expect(api.isOffline, isFalse);

    expect(await session.synchronize(), 0);
    expect(session.syncError, contains('رد حفظ الحركة غير مطابق'));
    expect(session.pendingSync, 1);
    expect(api.isOffline, isFalse);

    validReceipt = true;
    expect(await session.synchronize(), 0);
    expect(session.syncError, contains('تعذّر قراءة الحساب'));
    expect(session.pendingSync, 1);
    expect(api.isOffline, isFalse);

    canReadParty = true;
    expect(await session.synchronize(), 1);
    expect(session.syncError, isNull);
    expect(session.pendingSync, 0);
    expect(posted, ['same-id', 'same-id', 'same-id', 'same-id']);
  });
}
