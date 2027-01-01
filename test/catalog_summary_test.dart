import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/catalog.dart';
import 'package:deenbook/features/transaction.dart';
import 'package:deenbook/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';
import 'support/network_frames.dart';

void main() {
  final panel = find.byKey(const Key('catalog-summary'));
  final search = find.byKey(const Key('catalog-search'));
  Finder metric(String label) => find.descendant(
    of: panel,
    matching: find.text(label, findRichText: true),
  );
  Future<void> mount(
    WidgetTester t,
    Session session,
    Widget child, {
    double scale = 1,
    Brightness mode = Brightness.dark,
  }) async {
    t.view.physicalSize = const Size(320, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      Scope(
        session: session,
        child: MaterialApp(
          theme: appTheme(mode),
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (c, w) => MediaQuery(
            data: MediaQuery.of(
              c,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: w!,
          ),
          home: Scaffold(body: child),
        ),
      ),
    );
    await pumpNetwork(t);
    expect(t.takeException(), isNull);
  }

  for (final supplier in [true, false]) {
    final mode = supplier ? 'suppliers' : 'customers';
    testWidgets('Full $mode overview, independent of visible page or query', (
      t,
    ) async {
      final s = (await t.runAsync(
        () => fakeSession(
          override: (r) {
            if (r.path == '/api/$mode/overview') {
              return response({
                'total': 151,
                'outstanding': 92134.88,
                'owing': 74,
                'credit': 33,
                'settled': 44,
              });
            }
            if (r.path == '/api/$mode') {
              final filtered = r.queryParameters['search'] == 'يوسف';
              return response({
                ...page([
                  {
                    ...party(supplier: supplier),
                    'name': 'يوسف',
                    'balance': 50.25,
                  },
                ]),
                'total': filtered ? 1 : 151,
              });
            }
            return null;
          },
        ),
      ))!;
      await mount(t, s, CatalogScreen(mode: mode), scale: 1.35);
      expect(metric('151'), findsOneWidget);
      expect(metric('92,134.88 ₪'), findsOneWidget);
      expect(metric('50.25 ₪'), findsNothing);
      expect(
        t.getTopLeft(search).dy,
        greaterThanOrEqualTo(t.getBottomLeft(panel).dy),
      );
      await t.enterText(search, 'يوسف');
      await t.pump(const Duration(milliseconds: 400));
      await pumpNetwork(t);
      expect(panel, findsNothing);
      expect(find.text('النتائج  1'), findsOneWidget);
      await t.tap(find.byTooltip('مسح البحث'));
      await pumpNetwork(t);
      expect(metric('151'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'Direct $mode actions keep the party unset and choose the correct ledger',
      (t) async {
        final s = (await t.runAsync(() => fakeSession(populated: true)))!;
        await mount(t, s, CatalogScreen(mode: mode, showVoice: false));
        for (final pair in [
          ('accounts-invoice', supplier ? 'Purchase' : 'Debt'),
          ('accounts-payment', 'Payment'),
          ('accounts-return', 'Return'),
        ]) {
          await t.tap(find.byKey(Key(pair.$1)));
          await pumpNetwork(t);
          final form = t.widget<TransactionScreen>(
            find.byType(TransactionScreen),
          );
          expect(form.kind, pair.$2);
          expect(form.supplier, supplier);
          expect(form.party, isNull);
          Navigator.of(t.element(find.byType(TransactionScreen))).pop();
          await pumpNetwork(t);
          expect(t.takeException(), isNull);
        }
      },
    );
  }
  testWidgets(
    'Products use full count and categories, keep search scoped, open supplier purchase',
    (t) async {
      final s = (await t.runAsync(
        () => fakeSession(
          override: (r) {
            if (r.path == '/api/products/categories') {
              return response({
                'items': ['ألبان', 'حبوب', 'مخبوزات'],
              });
            }
            if (r.path == '/api/products') {
              return response({
                ...page([
                  {
                    'id': 'test',
                    'name': 'خبز',
                    'unit': 'ربطة',
                    'salePrice': 3,
                    'category': 'مخبوزات',
                  },
                ]),
                'total': r.queryParameters['category'] == null ? 70 : 1,
              });
            }
            return null;
          },
        ),
      ))!;
      await mount(
        t,
        s,
        const CatalogScreen(mode: 'products'),
        mode: Brightness.light,
      );
      expect(metric('70'), findsOneWidget);
      expect(metric('3'), findsOneWidget);
      await t.tap(find.text('ألبان'));
      await pumpNetwork(t);
      expect(panel, findsNothing);
      expect(find.text('النتائج  1'), findsOneWidget);
      await t.tap(find.text('الكل'));
      await pumpNetwork(t);
      expect(metric('70'), findsOneWidget);
      await t.tap(find.byKey(const Key('product-edit')));
      await pumpNetwork(t);
      expect(find.text('تعديل'), findsOneWidget);
      await t.tap(find.byKey(const Key('product-edit')));
      await pumpNetwork(t);
      expect(find.text('بيع بالدين'), findsOneWidget);
      await t.tap(find.byKey(const Key('product-purchase')));
      await pumpNetwork(t);
      final form = t.widget<TransactionScreen>(find.byType(TransactionScreen));
      expect(form.kind, 'Purchase');
      expect(form.supplier, isTrue);
      expect(form.party, isNull);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Missing overview never reports a zero balance or hides accounts',
    (t) async {
      final s = (await t.runAsync(
        () => fakeSession(
          populated: true,
          override: (r) {
            if (r.path == '/api/customers/overview') {
              return response({}, status: 404);
            }
            return null;
          },
        ),
      ))!;
      await mount(t, s, const CatalogScreen(mode: 'customers'));
      expect(metric('—'), findsOneWidget);
      expect(metric('0 ₪'), findsNothing);
      expect(metric('1'), findsOneWidget);
      expect(find.text('أحمد محمود'), findsOneWidget);
    },
  );
  testWidgets(
    'A partial view has a quiet local-data label, a real zero is shown',
    (t) async {
      final s = (await t.runAsync(
        () => fakeSession(
          override: (r) {
            if (r.path == '/api/customers/overview') {
              return response({
                'total': 0,
                'outstanding': 0,
                'offlinePartial': true,
              });
            }
            return null;
          },
        ),
      ))!;
      await mount(t, s, const CatalogScreen(mode: 'customers'));
      expect(metric('0 ₪'), findsOneWidget);
      expect(metric('حسب البيانات على الجهاز'), findsOneWidget);
    },
  );
  testWidgets(
    'No contact number uses the optional share action, not a WhatsApp promise',
    (t) async {
      final s = (await t.runAsync(() => fakeSession()))!;
      final Json p = {...party(), 'phone': ''};
      await mount(t, s, TransactionScreen(kind: 'Payment', party: p));
      expect(find.text('مشاركة الإيصال'), findsOneWidget);
      expect(find.text('فتح الإيصال في واتساب'), findsNothing);
      expect(find.byKey(const Key('wait-for-transfer')), findsNothing);
    },
  );
}
