import 'package:flutter/services.dart';
import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/format.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/catalog.dart';
import 'package:deenbook/services/receipts.dart';
import 'package:deenbook/ui/account_actions.dart';
import 'package:deenbook/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';
import 'support/network_frames.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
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
      'Symbols',
    )..addFont(rootBundle.load('assets/fonts/Symbols.ttf'))).load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  final dates = DateTimeRange(
    start: DateTime(2024, 4, 2),
    end: DateTime(2024, 4, 9),
  );
  for (final supplier in [false, true]) {
    final person = {
      ...party(supplier: supplier),
      'nickname': supplier ? '' : 'أبو علي',
    };
    final mode = supplier ? 'suppliers' : 'customers';
    final card = supplier ? 'بطاقة حساب مورد' : 'بطاقة حساب زبون';
    final path = "/api/parties/${person['id']}/statement";
    final record = {
      'party': person,
      'openingBalance': 0,
      'closingBalance': 125.5,
      'entries': [
        {
          ...entry(),
          'kind': supplier ? 'Purchase' : 'Debt',
          'partyId': person['id'],
        },
      ],
    };
    testWidgets(
      '$mode row opens its own card then a read-only, date-filterable statement',
      (t) async {
        t.view.physicalSize = const Size(320, 860);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final requests = <Json>[];
        final session = (await t.runAsync(
          () => fakeSession(
            populated: true,
            override: (r) {
              if (r.path == path) {
                requests.add(Json.from(r.queryParameters));
                return response(
                  r.queryParameters.containsKey('from')
                      ? {
                          ...record,
                          'entries': [],
                          'openingBalance': 10,
                          'closingBalance': 10,
                        }
                      : record,
                );
              }
              return null;
            },
          ),
        ))!;
        await t.pumpWidget(
          Scope(
            session: session,
            child: MaterialApp(
              theme: appTheme(supplier ? Brightness.light : Brightness.dark),
              locale: const Locale('ar'),
              supportedLocales: const [Locale('ar')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              builder: (c, w) => MediaQuery(
                data: MediaQuery.of(
                  c,
                ).copyWith(textScaler: TextScaler.linear(1.25)),
                child: w!,
              ),
              home: Scaffold(body: CatalogScreen(mode: mode)),
            ),
          ),
        );
        await pumpNetwork(t);
        requests.clear();
        final row = find.byKey(Key("account-row-${person['id']}"));
        await t.tap(row);
        await pumpNetwork(t);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.text(card), findsOneWidget);
        expect(requests, hasLength(1));
        final statement = find.byKey(const Key('open-account-statement'));
        await t.ensureVisible(statement);
        await t.pumpAndSettle();
        await t.tap(statement);
        await pumpNetwork(t);
        expect(requests, hasLength(1));
        expect(find.text('كشف الحساب'), findsOneWidget);
        expect(find.byType(AccountActions), findsNothing);
        expect(find.text('مشاركة'), findsOneWidget);
        expect(find.text('طباعة'), findsOneWidget);
        expect(find.text('شطب الحركة'), findsNothing);
        expect(
          find.textContaining(supplier ? 'شركة النور' : 'أبو علي'),
          findsOneWidget,
        );
        await t.tap(find.byKey(const Key('statement-period')));
        await t.pumpAndSettle();
        Navigator.of(t.element(find.byType(DateRangePickerDialog))).pop(dates);
        await pumpNetwork(t);
        expect(requests.last, period(dates.start, dates.end));
        expect(find.textContaining(day(dates.start)), findsOneWidget);
        expect(find.text('10 ₪', findRichText: true), findsNWidgets(2));
        await t.tap(find.byKey(const Key('statement-period')));
        await t.pumpAndSettle();
        final picker = find.byType(DateRangePickerDialog);
        expect(t.widget<DateRangePickerDialog>(picker).initialDateRange, dates);
        Navigator.of(t.element(picker)).pop();
        await pumpNetwork(t);
        expect(requests, hasLength(2));
        await t.tap(find.byTooltip('كل الفترات'));
        await pumpNetwork(t);
        expect(requests.last, isEmpty);
        expect(requests, hasLength(3));
        await t.tap(find.byType(BackButton));
        await pumpNetwork(t);
        expect(find.text(card), findsOneWidget);
        expect(find.byKey(const Key('open-account-statement')), findsOneWidget);
        await t.tap(find.byType(BackButton));
        await pumpNetwork(t);
        expect(row, findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
    test(
      'Shared $mode statement names the selected period only when filtered',
      () {
        expect(
          Receipts.statementText(record, 'متجر', range: dates),
          contains('من 02/04/2024 إلى 09/04/2024'),
        );
        expect(
          Receipts.statementText(record, 'متجر'),
          isNot(contains('من 02/04/2024')),
        );
      },
    );
  }
}
