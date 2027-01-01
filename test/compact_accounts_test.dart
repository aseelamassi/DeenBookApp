import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/credit_limit.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/catalog.dart';
import 'package:deenbook/features/transaction.dart';
import 'package:deenbook/ui/account_row.dart';
import 'package:deenbook/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';
import 'support/network_frames.dart';

void main() {
  final people = <Json>[
    {
      ...party(),
      'id': 'first',
      'name': 'أحمد سالم',
      'nickname': 'أبو علي',
      'phone': '+970590004123',
    },
    {
      ...party(),
      'id': 'second',
      'name': 'احمد سالم',
      'phone': '0590007095',
      'balance': -25,
    },
    {
      ...party(),
      'id': 'third',
      'name': 'ليلى حسن',
      'balance': 0,
      'creditLimit': 100,
    },
    for (var i = 4; i <= 28; i++)
      {...party(), 'name': 'حساب تجريبي $i', 'id': 'person$i'},
  ];
  test(
    'Only expose the identifying suffix when needed and distinguish collisions',
    () {
      final rows = [
        ...people,
        {...people.first, 'phone': '+970596004123', 'id': 'new'},
      ];
      final hints = AccountHints(rows, '');
      expect(hints.subtitle(rows.first), contains('970590004123'));
      expect(hints.subtitle(rows[1]), contains('7095'));
      expect(hints.subtitle(rows[2]), isEmpty);
      expect(
        AccountHints(people, '٠٥٩').subtitle(people.first),
        contains('4123'),
      );
      expect(AccountHints(people, 'ليلى').subtitle(people[2]), isEmpty);
      final alt = {...people[2], 'alternatePhone': '0590002525'};
      expect(AccountHints([alt], '٢٥٢٥').subtitle(alt), contains('2525'));
    },
  );
  test(
    'Credit threshold uses rounded currency amounts and equality has its own wording',
    () {
      expect(creditLimitStatus(79.99, 100).needsWarning, isFalse);
      expect(creditLimitStatus(80, 100).label, 'اقترب من الحدّ');
      expect(creditLimitStatus(100, 100).label, 'بلغ حدّ الدين');
      expect(creditLimitStatus(100.01, 100).label, 'تجاوز حدّ الدين');
      expect(creditLimitStatus(100, 0).needsWarning, isFalse);
    },
  );

  Future<void> mount(
    WidgetTester t, {
    bool picker = false,
    bool suppliers = false,
    double scale = 1,
    Map<String, dynamic>? query,
  }) async {
    t.view.physicalSize = Size(scale > 1 ? 320 : 360, 780);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final mode = suppliers ? 'suppliers' : 'customers';
    final session = (await t.runAsync(
      () => fakeSession(
        populated: true,
        override: (r) {
          if (r.path.startsWith('/api/parties/')) {
            final id = r.path.split('/')[3];
            final account = suppliers ? party(supplier:true) : people.singleWhere((p)=>p['id']==id);
            if (r.path.endsWith('/statement')) {
              return response({
                'party':account,
                'entries':[],
                'openingBalance':0,
                'closingBalance':account['balance'],
              });
            }
            return response(account);
          }
          if (r.path == '/api/$mode/overview') {
            return response({
              'total': people.length,
              'categories': ['ألبان', 'أغذية'],
            });
          }
          if (r.path != '/api/$mode' || r.queryParameters['size'] != 30) {
            return null;
          }
          query
            ?..clear()
            ..addAll(r.queryParameters);
          return response(page(suppliers ? [party(supplier: true)] : people));
        },
      ),
    ))!;
    await t.pumpWidget(
      Scope(
        session: session,
        child: MaterialApp(
          theme: appTheme(Brightness.dark),
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (c, w) => MediaQuery(
            data: MediaQuery.of(
              c,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: w!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (c) => picker
                  ? TextButton(
                      onPressed: () async {
                        final p = await Navigator.of(c).push<Json>(
                          MaterialPageRoute(
                            builder: (_) =>
                                CatalogScreen(mode: mode, picker: true),
                          ),
                        );
                        if (c.mounted) {
                          ScaffoldMessenger.of(c).showSnackBar(
                            SnackBar(content: Text('chosen ${p?['id']}')),
                          );
                        }
                      },
                      child: const Text('pick'),
                    )
                  : CatalogScreen(mode: mode),
            ),
          ),
        ),
      ),
    );
    await pumpNetwork(t);
  }

  testWidgets(
    'Duplicate names route to the selected account, keep the search, and clear safely',
    (t) async {
      await mount(t);
      final field = find.byKey(const Key('catalog-search'));
      await t.enterText(field, 'احمد');
      await t.pump(const Duration(milliseconds: 380));
      await pumpNetwork(t);
      expect(find.textContaining('4123'), findsOneWidget);
      expect(find.textContaining('7095'), findsOneWidget);
      expect(find.text('الحساب صافٍ'), findsOneWidget);
      await t.tap(find.byKey(const Key('account-row-second')));
      await pumpNetwork(t);
      expect(find.text('بطاقة حساب زبون'), findsOneWidget);
      expect(find.byType(BottomSheet),findsNothing);
      expect(find.text('زيادة الرصيد'), findsOneWidget);
      await t.tap(find.byKey(const Key('account-payment')));
      await pumpNetwork(t);
      final target = t.widget<TransactionScreen>(
        find.byType(TransactionScreen),
      );
      expect(target.party?['id'], 'second');
      expect(target.kind, 'Payment');
      expect(find.textContaining('7095'), findsOneWidget);
      Navigator.of(t.element(find.byType(TransactionScreen))).pop();
      await pumpNetwork(t);
      expect(find.text('بطاقة حساب زبون'), findsOneWidget);
      await t.tap(find.byType(BackButton));
      await pumpNetwork(t);
      expect(t.widget<TextField>(field).controller!.text, 'احمد');
      await t.tap(find.byTooltip('مسح البحث'));
      await pumpNetwork(t);
      expect(t.widget<TextField>(field).controller!.text, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Picker returns the tapped ID immediately, with no actions sheet',
    (t) async {
      await mount(t, picker: true);
      await t.tap(find.text('pick'));
      await pumpNetwork(t);
      expect(find.byKey(const Key('catalog-summary')), findsNothing);
      await t.tap(find.byKey(const Key('account-row-first')));
      await pumpNetwork(t);
      expect(find.text('chosen first'), findsOneWidget);
      expect(find.byKey(const Key('account-payment')), findsNothing);
    },
  );

  testWidgets('The search stays visible and scroll position survives actions', (
    t,
  ) async {
    await mount(t);
    final list = find.byKey(const Key('catalog-scroll'));
    await t.drag(list, const Offset(0, -630));
    await pumpNetwork(t);
    final controller = t.widget<CustomScrollView>(list).controller!;
    final before = controller.offset;
    expect(before, greaterThan(200));
    expect(
      find.byKey(const Key('catalog-search')).hitTestable(),
      findsOneWidget,
    );
    await t.tap(find.byType(AccountRow).hitTestable().at(1));
    await pumpNetwork(t);
    await t.tap(find.byKey(const Key('account-invoice')));
    await pumpNetwork(t);
    Navigator.of(t.element(find.byType(TransactionScreen))).pop();
    await pumpNetwork(t);
    expect(find.byType(PartyDetail),findsOneWidget);
    await t.tap(find.byType(BackButton));
    await pumpNetwork(t);
    expect(find.byKey(const Key('catalog-scroll')),findsOneWidget);
    expect(controller.offset, closeTo(before, 1));
  });

  testWidgets(
    'More options send original supplier category and filter values at large text',
    (t) async {
      final query = <String, dynamic>{};
      await mount(t, suppliers: true, scale: 1.35, query: query);
      await t.tap(find.text('المزيد'));
      await pumpNetwork(t);
      for (final text in ['توريد اليوم', 'ألبان', 'الاسم', 'عرض النتائج']) {
        final f = find.text(text).last;
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await pumpNetwork(t);
      }
      expect(query['category'], 'ألبان');
      expect(query['filter'], 'today');
      expect(query['sort'], 'name');
      await t.tap(find.byKey(const Key('clear-view-options')));
      await pumpNetwork(t);
      expect(query['category'], isNull);
      expect(query['filter'], isNull);
      expect(query['sort'], 'balance');
      expect(t.takeException(), isNull);
    },
  );
}
