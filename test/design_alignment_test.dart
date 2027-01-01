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
    expect(find.text('فاتورة شراء'),findsNothing);
    await t.tap(find.text('شركة النور للتوريد'));
    await pumpNetwork(t);
    expect(find.text('فاتورة شراء'),findsOneWidget);
    expect(find.text('دفع للمورد'),findsOneWidget);
    expect(find.text('كشف الحساب'),findsOneWidget);
    expect(find.text('تفاصيل المورد'),findsOneWidget);
    expect(calls.where((p)=>p.endsWith('/statement')),isEmpty);
    await t.tap(find.byKey(const Key('open-account-statement')));
    await pumpNetwork(t);
    expect(find.byType(PartyDetail),findsOneWidget);
    expect(calls,contains('/api/parties/supplier-1/statement'));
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
    expect(find.text('فتح مسودة إيصال عبر واتساب بعد الحفظ'), findsNothing);
    expect(find.text('دفع للمورد'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
