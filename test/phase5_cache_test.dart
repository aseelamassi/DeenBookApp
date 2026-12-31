import 'dart:convert';
import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/offline.dart';
import 'package:deenbook/core/storage.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';

class Device extends MemoryStorage implements CacheKeySource {
  bool full = false;
  bool refuseOutbox = false;
  @override
  Future<Iterable<String>> storedKeys() async => values.keys.toList();
  @override
  Future<void> write(String key, String value) async {
    if ((full && values.keys.any((k) => k.startsWith('cache.v5.photo.'))) ||
        (refuseOutbox && key.startsWith('outbox.')))
      throw StateError('full');
    await super.write(key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'bounded cache expires without touching financial records, unknown keys or the offline index',
    () async {
      final storage = Device();
      var now = DateTime.utc(2026, 1, 1);
      final cache = ReadCache(storage, now: () => now);
      final vault = OfflineVault(storage, reader: 'a');
      final body = {
        'operationId': 'one',
        'invoicePhotoBase64': 'UNSENT',
        'amount': 23,
      };
      await vault.addTransaction('s', body, userId: 'a');
      await PendingOperation(storage, 's', userId: 'a').save(body);
      await vault.indexResponse('s', '/api/customers', null, page([party()]));
      await vault.saveSnapshot('s', '/api/subscription', null, {'userId': 'a'});
      await storage.write('outbox.catalog.s.a', 'untouched');
      await storage.write('session', 'token');
      final retained = Map.of(storage.values);
      for (var i = 0; i < 65; i++) {
        await cache.put(ReadCache.key('s', 'a', 'p$i', photo: true), 'photo');
        await cache.put(ReadCache.key('s', 'a', 'q$i'), 'page');
      }
      expect(
        storage.values.keys
            .where((k) => k.startsWith('cache.v5.query.'))
            .length,
        ReadCache.maxQueries,
      );
      expect(
        storage.values.keys
            .where((k) => k.startsWith('cache.v5.photo.'))
            .length,
        ReadCache.maxPhotos,
      );
      expect(
        await cache.read(ReadCache.key('s', 'a', 'p0', photo: true)),
        isNull,
      );
      expect(
        await cache.read(ReadCache.key('s', 'a', 'p64', photo: true)),
        'photo',
      );
      now = now.add(const Duration(days: 15));
      await cache.prune();
      expect(storage.values, retained);
    },
  );
  test(
    'legacy cleanup targets confirmed downloads and GETs, never drafts or the queue',
    () async {
      final device = Device();
      String old(String value) =>
          'snapshot.s.${base64Url.encode(utf8.encode(value))}';
      final fixed = old('/api/subscription|{}');
      final oldPage = old('/api/customers|{"page":1}');
      device.values.addAll({
        fixed: 'status',
        oldPage: 'old',
        'invoice.photo.s.id': 'copy',
        'outbox.s': 'pendingPhoto',
        'pending.s.u': 'draft',
        'snapshot.s.malformed': 'unknown',
      });
      await ReadCache(device).prune(legacy: true);
      expect(device.values.containsKey(oldPage), false);
      expect(device.values.containsKey('invoice.photo.s.id'), false);
      expect(device.values[fixed], 'status');
      expect(device.values['outbox.s'], 'pendingPhoto');
      expect(device.values['pending.s.u'], 'draft');
      expect(device.values['snapshot.s.malformed'], 'unknown');
    },
  );
  test(
    'low space frees disposable copies first, and a persistent failure retains earlier unsent data',
    () async {
      final d = Device();
      final vault = OfflineVault(d, reader: 'a');
      await vault.cache.put(
        ReadCache.key('s', 'a', 'download', photo: true),
        'large',
      );
      d.full = true;
      final first = {'operationId': 'a', 'invoicePhotoBase64': 'pending'};
      await vault.addTransaction('s', first, userId: 'a');
      expect((await vault.readOutbox('s')).single['body'], first);
      expect(
        d.values.keys.where((k) => k.startsWith('cache.v5.photo.')),
        isEmpty,
      );
      d.refuseOutbox = true;
      await expectLater(
        vault.addTransaction('s', {'operationId': 'b'}, userId: 'a'),
        throwsStateError,
      );
      expect((await OfflineVault(d).readOutbox('s')).single['body'], first);
    },
  );
  test(
    'switching workers or shops cannot expose cached images, drafts or unconfirmed operations',
    () async {
      final mem = Device();
      var shop = 's', user = 'a', online = true;
      final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
      dio.httpClientAdapter = Adapter((r) {
        if (!online)
          throw DioException(
            requestOptions: r,
            type: DioExceptionType.connectionError,
          );
        if (r.path == '/api/auth/login') return response(token(user));
        if (r.path == '/api/subscription')
          return response({
            'id': shop,
            'userId': user,
            'active': true,
            'paidUntil': '2099-01-01T00:00:00Z',
          });
        if (r.path.endsWith('/invoice-photo'))
          return ResponseBody.fromBytes([1, 2, 3], 200);
        return response({});
      });
      final api = Api(mem, client: dio);
      Future<void> login() async {
        online = true;
        await api.login('0599000001', 'test');
        await api.get('/api/subscription');
      }

      await login();
      expect(await api.getInvoicePhoto('inv'), [1, 2, 3]);
      final unsent = {
        'operationId': 'x',
        'kind': 'Purchase',
        'invoicePhotoBase64': 'unsent',
      };
      await api.offlineVault.addTransaction(shop, unsent, userId: user);
      await PendingOperation(mem, shop, userId: user).save(unsent);
      online = false;
      expect(await api.getInvoicePhoto('inv'), [1, 2, 3]);
      for (final pair in [('s', 'b'), ('other', 'a')]) {
        shop = pair.$1;
        user = pair.$2;
        await login();
        online = false;
        await expectLater(
          api.getInvoicePhoto('inv'),
          throwsA(isA<ApiFailure>()),
        );
        expect(await api.currentOutbox(), isEmpty);
        expect(await PendingOperation(mem, shop, userId: user).read(), isNull);
      }
      shop = 's';
      user = 'a';
      await login();
      expect((await api.currentOutbox()).single['body'], unsent);
      expect(await PendingOperation(mem, shop, userId: user).read(), unsent);
      await expectLater(api.logout(), throwsA(isA<ApiFailure>()));
    },
  );
  test(
    'offline search handles both contact fields and a pending balance without modifying original data',
    () async {
      var online = true;
      final session = await fakeSession(
        override: (r) {
          if (!online)
            throw DioException(
              requestOptions: r,
              type: DioExceptionType.connectionError,
            );
          if (r.path == '/api/customers')
            return response(
              page([
                {
                  ...party(),
                  'name': 'أحمد',
                  'nickname': 'إياد',
                  'phone': '+972 ٥٩٩-١١٢٢٣٣',
                  'alternatePhone': '0599112234',
                },
                {
                  ...party(),
                  'name': 'آخر',
                  'id': 'p2',
                  'phone': '+970599112233',
                },
              ]),
            );
          return null;
        },
      );
      final api = session.api;
      await api.get('/api/customers', query: {'page': 1, 'size': 30});
      online = false;
      Future<List> lookup(String q) async => (await api.get(
        '/api/customers',
        query: {'page': 1, 'size': 30, 'search': q},
      ))['items'];
      for (final pending in [false, true]) {
        if (pending)
          await api.offlineVault.addTransaction(api.savedShopId, {
            ...entry(),
            'amount': 4,
            'delta': 4,
          }, userId: api.verifiedUserId);
        for (final term in [
          'احمد',
          'أحمد',
          'اياد',
          '+972599112233',
          '00972599112233',
          '+970599112234',
        ]) {
          final result = await lookup(term);
          expect(result.single['phone'], '+972 ٥٩٩-١١٢٢٣٣');
        }
        for (final term in ['059', '٠٥٩٩١١٢٢٣٣', '۰۵۹۹۱۱۲۲۳۳']) {
          expect(await lookup(term), hasLength(2));
        }
        expect((await lookup('+970599112233')).single['id'], 'p2');
      }
    },
  );
}
