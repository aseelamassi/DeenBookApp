import 'package:deenbook/core/api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';
import '../test/support/fakes.dart' show MemoryStorage;

void main() {
  test('isolated pilot across Flutter, ASP.NET and SQLite', () async {
    const port = int.fromEnvironment('DEENBOOK_TEST_PORT');
    expect(port, inInclusiveRange(1, 65535));
    final client = Dio(
      BaseOptions(baseUrl: 'http://127.0.0.1:$port', followRedirects: false),
    );
    addTearDown(() => client.close(force: true));
    final storage = MemoryStorage();
    var api = Api(storage, client: client);
    const uuid = Uuid();
    await api.login('0599000001', 'Strong-test-password-123!');
    final status = await api.get('/api/subscription');
    expect(status['offlineCatalogVersion'], 1);
    final customer = await api.request(
      'POST',
      '/api/customers',
      body: {'name': 'حساب الاختبار المعزول', 'openingBalance': 0},
    );
    final party = customer['id'] as String;
    expect(await api.synchronize(), 1);
    final badProduct = <String, dynamic>{
      'name': 'شاي',
      'category': 'عام',
      'unit': 'قطعة',
      'salePrice': 5,
      'purchasePrice': -1,
      'pricingMode': 'Piece',
    };
    final local = await api.request('POST', '/api/products', body: badProduct);
    final product = local['id'] as String;
    final time = DateTime.now().toUtc().toIso8601String();
    final base = <String, dynamic>{
      'partyId': party,
      'paidNow': 0,
      'method': 'Cash',
      'occurredAt': time,
    };
    final debt = {
      ...base,
      'kind': 'Debt',
      'operationId': uuid.v4(),
      'amount': 10,
      'items': [
        {
          'productId': product,
          'name': 'شاي',
          'unit': 'قطعة',
          'quantity': 2,
          'unitPrice': 5,
          'total': 10,
        },
      ],
    };
    expect(
      (await api.request('POST', '/api/transactions', body: debt))['queued'],
      true,
    );
    final payment = {
      ...base,
      'kind': 'Payment',
      'operationId': uuid.v4(),
      'amount': 3,
    };
    await api.offlineVault.addTransaction(
      api.savedShopId,
      payment,
      userId: api.verifiedUserId,
    );
    await expectLater(
      api.synchronize(),
      throwsA(isA<ApiFailure>().having((e) => e.completed, 'sent', 1)),
    );
    final rejected = await api.pendingCatalog();
    final held = await api.currentOutbox();
    expect(rejected, hasLength(1));
    expect(rejected.single['lastError'], isNotNull);
    expect(held.single['operationId'], debt['operationId']);
    final path = '/api/parties/$party/statement';
    final interim = await api.get(path);
    expect(interim['party']['confirmedBalance'], -3);
    expect(interim['closingBalance'], 7);
    final oldest = [
      rejected.single['savedAt'] as String,
      held.single['savedAt'] as String,
    ]..sort();
    print(
      'BEFORE oldest=${oldest.first} rejected=1 waiting=1 confirmed=-3 projected=7',
    );
    api = Api(storage, client: client);
    await api.restore();
    await api.get('/api/subscription');
    final fixed = await api.request(
      'PUT',
      '/api/products/$product',
      body: {...badProduct, 'purchasePrice': 2},
    );
    expect(fixed['id'], product);
    expect(await api.synchronize(), 2);
    expect(await api.synchronize(), 0);
    for (final body in [debt, payment]) {
      final replay = await api.request('POST', '/api/transactions', body: body);
      expect(replay['operationId'], body['operationId']);
    }
    final finalStatement = await api.get(path);
    expect(finalStatement['entries'], hasLength(2));
    expect(finalStatement['closingBalance'], 7);
    expect(finalStatement['party']['balance'], 7);
    expect((await api.get('/api/parties/$party'))['balance'], 7);
    expect(await api.pendingCount(), 0);
    print(
      'AFTER oldest=none rejected=0 waiting=0 entries=2 confirmed=7 projected=7',
    );
    await api.logout();
    expect(api.signedIn, isFalse);
  });
}
