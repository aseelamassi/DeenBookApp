import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/catalog.dart';
import 'package:deenbook/features/profile.dart';
import 'package:deenbook/features/reports.dart';
import 'package:deenbook/features/sync_center.dart';
import 'package:deenbook/features/transaction.dart';
import 'package:deenbook/main.dart';
import 'package:deenbook/ui/account_actions.dart';
import 'package:deenbook/ui/appearance.dart';
import 'package:deenbook/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/network_frames.dart';

void viewport(WidgetTester t, double width) {
  t.view.physicalSize = Size(width, 850);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
}

Widget screen(Session session, Widget child, Brightness brightness) => Scope(
  session: session,
  child: MaterialApp(
    theme: appTheme(brightness),
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: child,
  ),
);

Future<void> closeScreen(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await pumpNetwork(t);
}

void main() {
  for (final dark in [true, false]) {
    test('Text and button contrast in the palette, dark=$dark', () {
      final p = DeenColors(dark);
      for (final pair in [
        (p.text, p.page),
        (p.text, p.surface),
        (p.primary, p.soft),
        (p.secondary, p.panel),
        (p.muted, p.surface),
        (p.warm, p.peach),
        (p.success, p.mint),
        (p.danger, p.dangerSoft),
        (Colors.white, p.solid),
        (Colors.white, p.paid),
      ]) {
        final a = pair.$1.computeLuminance() + .05;
        final b = pair.$2.computeLuminance() + .05;
        expect(
          a > b ? a / b : b / a,
          greaterThanOrEqualTo(4.5),
          reason: pair.toString(),
        );
      }
    });
  }
  test('Missing or corrupt appearance preference follows the device', () async {
    final store = MemoryStorage();
    expect(await Appearance.restore(store), ThemeMode.system);
    await store.write(Appearance.storageKey, 'unknown');
    expect(await Appearance.restore(store), ThemeMode.system);
  });

  testWidgets(
    'Appearance persists before sign-in and system mode follows brightness changes',
    (t) async {
      viewport(t, 360);
      final store = MemoryStorage();
      final s = (await t.runAsync(
        () => fakeSession(login: false, store: store),
      ))!;
      final device = t.platformDispatcher;
      device.platformBrightnessTestValue = Brightness.light;
      addTearDown(device.clearPlatformBrightnessTestValue);
      await t.pumpWidget(DeenBookApp(session: s));
      await pumpNetwork(t);
      Brightness current() =>
          Theme.of(t.element(find.byType(Scaffold).first)).brightness;
      Future<void> select(ThemeMode mode) async {
        await t.tap(find.byTooltip('مظهر التطبيق').first);
        await t.pumpAndSettle();
        await t.tap(find.byKey(ValueKey('appearance-${mode.name}')));
        await t.pumpAndSettle();
        expect(await Appearance.restore(store), mode);
      }

      expect(current(), Brightness.light);
      await select(ThemeMode.dark);
      expect(current(), Brightness.dark);
      await closeScreen(t);
      await t.pumpWidget(
        DeenBookApp(
          session: s,
          initialThemeMode: await Appearance.restore(store),
        ),
      );
      await pumpNetwork(t);
      expect(current(), Brightness.dark);
      await select(ThemeMode.light);
      device.platformBrightnessTestValue = Brightness.dark;
      await t.pumpAndSettle();
      expect(current(), Brightness.light);
      await select(ThemeMode.system);
      expect(current(), Brightness.dark);
      device.platformBrightnessTestValue = Brightness.light;
      await t.pumpAndSettle();
      expect(current(), Brightness.light);
      await closeScreen(t);
    },
  );

  testWidgets(
    'Switching from the drawer keeps the current account list and search text',
    (t) async {
      viewport(t, 360);
      final s = (await t.runAsync(() => fakeSession(populated: true)))!;
      await t.pumpWidget(
        DeenBookApp(session: s, initialThemeMode: ThemeMode.light),
      );
      await pumpNetwork(t);
      await t.tap(find.text('الزبائن').last);
      await pumpNetwork(t);
      const search = Key('catalog-search');
      await t.enterText(find.byKey(search), 'أحمد');
      await t.pump(const Duration(milliseconds: 400));
      await pumpNetwork(t);
      await t.tap(find.byTooltip('البروفايل'));
      await pumpNetwork(t);
      await t.tap(find.byKey(const Key('appearance-picker')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('appearance-dark')));
      await t.pumpAndSettle();
      Navigator.of(t.element(find.byType(Drawer))).pop();
      await pumpNetwork(t);
      expect(
        Theme.of(t.element(find.byKey(search))).brightness,
        Brightness.dark,
      );
      expect(t.widget<TextField>(find.byKey(search)).controller!.text, 'أحمد');
      expect(await Appearance.restore(s.api.storage), ThemeMode.dark);
      await closeScreen(t);
    },
  );

  for (final supplier in [true, false]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'Equal RTL account buttons and paired statement button, supplier=$supplier $brightness',
        (t) async {
          viewport(t, 320);
          final s = (await t.runAsync(
            () => fakeSession(
              populated: true,
              override: (r) {
                if (!r.path.endsWith('/statement')) return null;
                return response({
                  'party': party(supplier: supplier),
                  'entries': [],
                  'openingBalance': 0,
                  'closingBalance': 125.5,
                });
              },
            ),
          ))!;
          await t.pumpWidget(
            screen(
              s,
              supplier
                  ? const SupplierDetail(id: 'supplier-1')
                  : const PartyDetail(id: 'customer-1'),
              brightness,
            ),
          );
          await pumpNetwork(t);
          final actions = find.byType(AccountActions);
          expect(actions, findsOneWidget);
          final a = t.getRect(find.byKey(const Key('account-invoice')));
          final b = t.getRect(find.byKey(const Key('account-payment')));
          final c = t.getRect(
            find.byKey(
              ValueKey(
                supplier ? 'supplier-detail-return' : 'customer-detail-return',
              ),
            ),
          );
          expect(a.size, b.size);
          expect(a.top, b.top);
          expect(a.left, greaterThan(b.right));
          expect(a.height, greaterThanOrEqualTo(48));
          final d = t.getRect(find.byKey(const Key('open-account-statement')));
          expect(c.left, a.left);
          expect(c.right, a.right);
          expect(d.left,b.left);
          expect(d.right,b.right);
          expect(d.size,c.size);
          expect(d.top,c.top);
          expect(c.top, greaterThan(a.bottom));
          expect(Theme.of(t.element(actions)).brightness, brightness);
          expect(t.takeException(), isNull);
          await closeScreen(t);
        },
      );
    }

    testWidgets(
      'Account shortcuts keep the party and type, supplier=$supplier',
      (t) async {
        viewport(t, 360);
        final s = (await t.runAsync(
          () => fakeSession(
            populated: true,
            override: (r) {
              if (!r.path.endsWith('/statement')) return null;
              return response({
                'party': party(supplier: supplier),
                'entries': [],
                'openingBalance': 0,
                'closingBalance': 125.5,
              });
            },
          ),
        ))!;
        await t.pumpWidget(
          screen(
            s,
            supplier
                ? const SupplierDetail(id: 'supplier-1')
                : const PartyDetail(id: 'customer-1'),
            Brightness.dark,
          ),
        );
        await pumpNetwork(t);
        for (final item in [
          ('account-invoice', supplier ? 'Purchase' : 'Debt'),
          ('account-payment', 'Payment'),
          (
            supplier ? 'supplier-detail-return' : 'customer-detail-return',
            'Return',
          ),
        ]) {
          final target = find.byKey(ValueKey(item.$1));
          await t.ensureVisible(target);
          await t.pumpAndSettle();
          await t.tap(target);
          await pumpNetwork(t);
          final form = t.widget<TransactionScreen>(
            find.byType(TransactionScreen),
          );
          expect(form.kind, item.$2);
          expect(form.supplier, supplier);
          expect(form.party?['id'], supplier ? 'supplier-1' : 'customer-1');
          expect(t.takeException(), isNull);
          Navigator.of(t.element(find.byType(TransactionScreen))).pop();
          await pumpNetwork(t);
        }
        await closeScreen(t);
      },
    );

    testWidgets(
      'Account history opens with the correct party filter, supplier=$supplier',
      (t) async {
        viewport(t, 360);
        final kinds = <String>[];
        final s = (await t.runAsync(
          () => fakeSession(
            populated: true,
            override: (r) {
              if (r.path == '/api/transactions' && r.queryParameters['includeVoided']==true) {
                kinds.add('${r.queryParameters['partyKind']}');
              }
              return null;
            },
          ),
        ))!;
        await t.pumpWidget(
          screen(
            s,
            Scaffold(
              body: CatalogScreen(mode: supplier ? 'suppliers' : 'customers'),
            ),
            Brightness.dark,
          ),
        );
        await pumpNetwork(t);
        expect(find.byKey(const Key('catalog-summary')), findsOneWidget);
        expect(find.byKey(const Key('account-history')).hitTestable(), findsOneWidget);
        await t.tap(find.byKey(const Key('account-history')));
        await pumpNetwork(t);
        expect(find.byType(HistoryScreen), findsOneWidget);
        expect(kinds.last, supplier ? 'Supplier' : 'Customer');
        expect(t.takeException(), isNull);
        await closeScreen(t);
      },
    );
  }

  final pages = <String, Widget>{
    'registration': const AccountHelp(),
    'customers': const Scaffold(body: CatalogScreen(mode: 'customers')),
    'suppliers': const Scaffold(body: CatalogScreen(mode: 'suppliers')),
    'products': const Scaffold(body: CatalogScreen(mode: 'products')),
    'debt': TransactionScreen(party: party()),
    'payment': TransactionScreen(kind: 'Payment', party: party()),
    'purchase': TransactionScreen(
      kind: 'Purchase',
      supplier: true,
      party: party(supplier: true),
    ),
    'customer form': const PartyForm(supplier: false),
    'supplier form': const PartyForm(supplier: true),
    'product form': const ProductForm(),
    'history': const HistoryScreen(),
    'subscription': const SubscriptionScreen(),
    'workers': const WorkersScreen(),
    'settings': const SettingsScreen(),
    'backup': const BackupScreen(),
    'sync': const SyncCenterScreen(),
  };
  for (final page in pages.entries) {
    testWidgets('Dark appearance on a narrow screen - ${page.key}', (t) async {
      viewport(t, 320);
      final s = (await t.runAsync(() => fakeSession(populated: true)))!;
      await t.pumpWidget(screen(s, page.value, Brightness.dark));
      await pumpNetwork(t);
      final theme = Theme.of(t.element(find.byType(Scaffold).first));
      expect(theme.brightness, Brightness.dark);
      expect(theme.scaffoldBackgroundColor, const DeenColors(true).page);
      expect(t.takeException(), isNull);
      await closeScreen(t);
    });
  }
}
