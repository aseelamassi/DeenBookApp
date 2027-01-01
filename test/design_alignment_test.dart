import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/catalog.dart';
import 'package:deenbook/features/transaction.dart';
import 'package:deenbook/ui/theme.dart';
import 'support/fakes.dart';
import 'support/network_frames.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await (FontLoader(
      'Symbols',
    )..addFont(rootBundle.load('assets/fonts/Symbols.ttf'))).load();
    await (FontLoader('Cairo')
          ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Cairo-SemiBold.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Cairo-Bold.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Cairo-ExtraBold.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Cairo-Black.ttf')))
        .load();
    await (FontLoader(
      'Money',
    )..addFont(rootBundle.load('assets/fonts/Money.ttf'))).load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  Widget wrap(Session s, Widget child) => Scope(
    session: s,
    child: MaterialApp(
      theme: appTheme(),
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: child,
    ),
  );

  testWidgets('supplier exposes statement beside invoice and payment', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final calls = <String>[];
    final session = (await t.runAsync(
      () => fakeSession(
        populated: true,
        override: (r) {
          calls.add(r.path);
          if (r.path == '/api/parties/supplier-1/statement') {
            return response({'party':party(supplier:true),'entries':[],'openingBalance':0,'closingBalance':125.50});
          }
          return null;
        },
      ),
    ))!;

    await t.pumpWidget(
      wrap(
        session,
        const Scaffold(
          body: SafeArea(child: CatalogScreen(mode: 'suppliers')),
        ),
      ),
    );
    await pumpNetwork(t);
    expect(find.byKey(const Key('accounts-invoice')),findsOneWidget);
    expect(find.byKey(const Key('account-invoice')),findsNothing);
    await t.tap(find.text('شركة النور للتوريد'));
    await pumpNetwork(t);
    expect(find.widgetWithText(FilledButton, 'فاتورة شراء').hitTestable(),findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'دفع للمورد').hitTestable(),findsOneWidget);
    expect(find.text('كشف الحساب'),findsOneWidget);
    expect(find.byType(BottomSheet),findsNothing);
    expect(find.byType(SupplierDetail),findsOneWidget);
    expect(find.text('بطاقة حساب مورد'),findsOneWidget);
    expect(calls.where((p)=>p.endsWith('/statement')),['/api/parties/supplier-1/statement']);
    await t.tap(find.byKey(const Key('open-account-statement')));
    await pumpNetwork(t);
    expect(find.byType(PartyDetail),findsOneWidget);
    expect(find.text('شركة النور للتوريد'),findsOneWidget);
    expect(find.byKey(const Key('statement-header')),findsOneWidget);
    expect(find.text('مدفوع للمورد'),findsOneWidget);
    expect(calls.where((p)=>p.endsWith('/statement')),['/api/parties/supplier-1/statement']);
    await t.tap(find.byType(BackButton));
    await pumpNetwork(t);
    expect(find.byType(SupplierDetail),findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('supplier payment does not show customer receipt prompt', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final session = (await t.runAsync(() => fakeSession()))!;
    await t.pumpWidget(
      wrap(
        session,
        TransactionScreen(
          kind: 'Payment',
          party: party(supplier: true),
          supplier: true,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const Key('payment-receipt')), findsNothing);
    expect(find.text('دفع للمورد'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
