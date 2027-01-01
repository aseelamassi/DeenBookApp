import 'package:deenbook/features/catalog.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';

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
  await settle(t);
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 15; i++) {
    await t.pump(const Duration(milliseconds: 16));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
  }
}

void main() {
  for (final bundled in [true, false]) {
    testWidgets(
      'idle minute with 5 recent customers, bundled names = $bundled',
      (t) async {
        final calls = <String>[];
        final session = (await t.runAsync(
          () => fakeSession(
            override: (r) {
              calls.add(r.path);
              if (r.path == '/api/transactions') {
                return response({
                  ...page(
                    List.generate(
                      5,
                      (i) => {
                        ...entry(),
                        'partyId': 'p$i',
                        'id': 'e$i',
                        'operationId': 'op$i',
                      },
                    ),
                  ),
                  if (bundled)
                    'partyNames': {
                      for (var i = 0; i < 5; i++) 'p$i': 'زبون $i',
                    },
                });
              }
              if (r.path.startsWith('/api/parties/')) {
                return response({
                  ...party(),
                  'id': r.path.split('/').last,
                  'name': 'زبون ${r.path.substring(r.path.length - 1)}',
                });
              }
              return null;
            },
          ),
        ))!;
        await mount(t, session, const AppShell());
        calls.clear();
        for (var n = 0; n < 4; n++) {
          await t.pump(const Duration(seconds: 15));
          await settle(t);
        }
        print('idle/60s, bundled=$bundled: ${calls.length} requests');
        expect(calls.length, lessThanOrEqualTo(8));
        expect(calls, contains('/api/dashboard'));
        if (bundled)
          expect(calls.where((p) => p.startsWith('/api/parties/')), isEmpty);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'page 2 and scroll survive two timed reloads, new search starts at page 1',
    (t) async {
      final calls = <int>[];
      final session = (await t.runAsync(
        () => fakeSession(
          override: (r) {
            if (r.path != '/api/customers') return null;
            final number = r.queryParameters['page'] as int;
            final size = r.queryParameters['size'] as int;
            final search = r.queryParameters['search'];
            final count = search == 'جديد' ? 1 : 60;
            if (size == 30) calls.add(number);
            final list = List.generate(
              count,
              (i) => {
                ...party(),
                'id': 'c$i',
                'name': search == 'جديد' ? 'نتيجة جديدة' : 'حساب رقم ${i + 1}',
              },
            );
            return response({
              ...page(list.skip((number - 1) * size).take(size).toList()),
              'total': count,
              'pageSize': size,
              'pageNumber': number,
            });
          },
        ),
      ))!;
      await mount(t, session, const AppShell());
      await t.tap(find.text('الزبائن').last);
      await settle(t);
      final list = find.descendant(
        of: find.byType(CatalogScreen),
        matching: find.byKey(const Key('catalog-scroll')),
      );
      final scroll = t.widget<CustomScrollView>(list).controller!;
      Future<void> end() async {
        for (var i = 0; i < 8; i++) {
          scroll.jumpTo(scroll.position.maxScrollExtent);
          await t.pump();
        }
        await settle(t);
      }

      await end();
      final more = find.textContaining('عرض المزيد');
      expect(more, findsOneWidget);
      await t.ensureVisible(more);
      await t.tap(more);
      await settle(t);
      await end();
      expect(find.text('حساب رقم 60'), findsOneWidget);
      final offset = scroll.offset;
      calls.clear();
      for (var i = 0; i < 2; i++) {
        await t.pump(const Duration(seconds: 15));
        await settle(t);
        expect(scroll.offset, closeTo(offset, 1));
        expect(find.text('حساب رقم 60'), findsOneWidget);
      }
      expect(calls, [1, 2, 1, 2]);
      scroll.jumpTo(0);
      await t.pump();
      calls.clear();
      await t.enterText(find.byKey(const Key('catalog-search')), 'جديد');
      await t.pump(const Duration(milliseconds: 400));
      await settle(t);
      expect(calls, [1]);
      expect(find.text('نتيجة جديدة'), findsOneWidget);
      expect(scroll.offset, 0);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('an unsent movement is pushed immediately while Home is idle', (
    t,
  ) async {
    var sends = 0;
    final session = (await t.runAsync(
      () => fakeSession(
        override: (r) {
          if (r.method == 'POST' && r.path == '/api/transactions') {
            sends++;
            return response({...entry(), ...r.data as Map, 'id': 'saved'});
          }
          return null;
        },
      ),
    ))!;
    await mount(t, session, const AppShell());
    await t.runAsync(() async {
      final api = session.api;
      await api.offlineVault.addTransaction(api.savedShopId, {
        ...entry(),
        'operationId': 'due-now',
      }, userId: api.verifiedUserId);
      await session.updatePending();
    });
    await settle(t);
    expect(sends, 1);
    expect(session.syncError, isNull);
    expect(session.pendingSync, 0);
    expect(await t.runAsync(session.api.pendingCount), 0);
    await t.pumpWidget(const SizedBox());
  });
}
