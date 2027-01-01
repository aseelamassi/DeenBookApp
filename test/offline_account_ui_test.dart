import 'package:deenbook/core/api.dart';
import 'package:deenbook/core/ledger.dart';
import 'package:deenbook/core/offline_projection.dart';
import 'package:deenbook/core/session.dart';
import 'package:deenbook/features/catalog.dart';
import 'package:deenbook/features/shell.dart';
import 'package:deenbook/features/sync_center.dart';
import 'package:deenbook/ui/theme.dart';
import 'package:deenbook/ui/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _AccountApi extends Api {
  _AccountApi({this.offline = true, this.data}) : super(MemoryStorage());

  final bool offline;
  final Json? data;

  @override
  bool get isOffline => offline;

  @override
  Future<Json> get(String path, {Json? query}) async {
    if (path.endsWith('/statement')) return data!;
    if (path == '/api/dashboard') return {'summary': <String, dynamic>{}};
    if (path == '/api/transactions') return page([]);
    throw StateError(path);
  }
}

Json _statement({bool supplier = false, bool blocked = false}) {
  final account = {...party(supplier: supplier), 'balance': 100, 'phone': ''};
  final kind = supplier ? 'Purchase' : 'Debt';
  final opening = {
    ...entry(),
    'partyId': account['id'],
    'kind': kind,
    'amount': 100,
    'delta': 100,
    'createdByName': 'مالك المحل',
  };
  final pending = OfflineProjection.pendingEntries([
    for (final (id, type, amount) in [
      ('second', kind, 20),
      ('third', 'Payment', 30),
    ])
      {
        'blocked': blocked && type == 'Payment',
        'body': {
          'operationId': id,
          'partyId': account['id'],
          'amount': amount,
          'kind': type,
          'method': 'Cash',
          'occurredAt': '2026-10-20T10:00:00Z',
        },
      },
  ]);
  return OfflineProjection.statement(
    {
      'party': account,
      'openingBalance': 0,
      'closingBalance': 100,
      'entries': [opening],
      'offlinePartial': true,
    },
    account['id'] as String,
    pending,
    null,
  );
}

Future<void> _show(
  WidgetTester t,
  Session s,
  Widget home, {
  double width = 360,
}) async {
  t.view.physicalSize = Size(width, 1500);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    Scope(
      session: s,
      child: MaterialApp(
        theme: appTheme(),
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: home,
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  for (final supplier in [false, true]) {
    testWidgets(
      'offline ${supplier ? "supplier" : "customer"} shows one balance and puts the last sync behind a tap',
      (t) async {
        final data = _statement(supplier: supplier);
        await _show(
          t,
          Session(_AccountApi(data: data)),
          supplier
              ? const SupplierDetail(id: 'supplier-1')
              : const PartyDetail(id: 'customer-1'),
          width: supplier ? 390 : 320,
        );
        expect(t.takeException(), isNull);
        expect(find.textContaining('آخر رصيد'), findsNothing);
        expect(find.textContaining('هذا كشف محلي جزئي'), findsNothing);
        expect(find.textContaining('الرصيد المعروض تقديري'), findsNothing);
        expect(find.text('كل الحركات'), findsNothing);
        expect(find.text('الحركات على الجهاز'), findsOneWidget);
        expect(
          find.text(supplier ? 'الفواتير المؤكدة' : 'المشتريات المؤكدة'),
          findsOneWidget,
        );
        expect(find.text('الدفعات المؤكدة'), findsOneWidget);
        expect(find.text('90 ₪', findRichText: true), findsWidgets);
        expect(find.textContaining('سجّلها: محفوظ'), findsNothing);
        expect(find.textContaining('حركة محلية بانتظار'), findsNothing);
        await t.tap(find.byIcon(Icons.info_outline_rounded).first);
        await t.pump(const Duration(milliseconds: 300));
        expect(
          find.textContaining(
            'آخر رصيد مؤكّد بعد المزامنة 100.00 ₪',
            findRichText: true,
          ),
          findsOneWidget,
        );
        await t.pump(const Duration(seconds: 6));
        await t.pumpAndSettle();
        expect(
          find.textContaining('آخر رصيد', findRichText: true),
          findsNothing,
        );
        final share = confirmedStatement(data);
        expect(share['closingBalance'], 100);
        expect(share['omittedCount'], 2);
        expect(statementNotices(share), hasLength(2));
      },
    );
    testWidgets(
      'empty partial ${supplier ? "supplier" : "customer"} never claims full history',
      (t) async {
        final data = {
          'party': party(supplier: supplier),
          'entries': [],
          'offlinePartial': true,
        };
        await _show(
          t,
          Session(_AccountApi(data: data)),
          supplier
              ? const SupplierDetail(id: 'supplier-1')
              : const PartyDetail(id: 'customer-1'),
        );
        expect(
          find.text('لا توجد حركات محفوظة على هذا الجهاز.'),
          findsOneWidget,
        );
        expect(find.textContaining('سجّل أول عملية'), findsNothing);
        expect(find.textContaining('للمورد بعد'), findsNothing);
      },
    );
  }

  testWidgets('a new account never claims its opening balance was confirmed', (
    t,
  ) async {
    final data = _statement()..['unconfirmedParty'] = true;
    await _show(
      t,
      Session(_AccountApi(data: data)),
      const PartyDetail(id: 'customer-1'),
    );
    await t.tap(find.byIcon(Icons.info_outline_rounded).first);
    await t.pump(const Duration(milliseconds: 300));
    expect(
      find.textContaining('هذا الحساب محفوظ على الجهاز.', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('آخر رصيد', findRichText: true), findsNothing);
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
  });

  testWidgets(
    'complete synced account keeps normal titles and staff attribution',
    (t) async {
      final data = {
        'party': party(),
        'entries': [
          {...entry(), 'createdByName': 'مالك المحل'},
        ],
        'openingBalance': 0,
        'closingBalance': 125.5,
      };
      await _show(
        t,
        Session(_AccountApi(data: data, offline: false)),
        const PartyDetail(id: 'customer-1'),
      );
      expect(find.text('كل الحركات'), findsOneWidget);
      expect(find.text('سجّلها: مالك المحل'), findsOneWidget);
      expect(find.text('محفوظة على الجهاز'), findsNothing);
      expect(find.byIcon(Icons.info_outline_rounded), findsNothing);
    },
  );

  testWidgets(
    'normal local rows have one neutral status, blocked rows still require review',
    (t) async {
      final data = _statement(blocked: true);
      expect(data['party']['balance'], 120);
      await _show(
        t,
        Session(_AccountApi()),
        Scaffold(
          body: ListView(
            children: [
              for (final row in data['entries'] as List) entryTile(row as Json),
            ],
          ),
        ),
      );
      expect(find.text('محفوظة على الجهاز'), findsOneWidget);
      expect(find.textContaining('رُفضت الحركة ولم تُحتسب'), findsOneWidget);
      expect(find.textContaining('سجّلها: محفوظ'), findsNothing);
      expect(find.text('سجّلها: مالك المحل'), findsOneWidget);
    },
  );

  for (final count in [0, 2]) {
    testWidgets(
      'offline home has no connection warning with $count pending and keeps the sync centre',
      (t) async {
        final session = Session(_AccountApi())
          ..pendingSync = count
          ..syncError = 'temporary network loss';
        await _show(t, session, const AppShell(), width: 390);
        expect(find.textContaining('تعذّر الوصول إلى الخادم'), findsNothing);
        expect(find.byIcon(Icons.cloud_off_outlined), findsNothing);
        expect(find.text('على الجهاز'), findsOneWidget);
        await t.tap(find.text('على الجهاز'));
        await t.pumpAndSettle();
        expect(find.byType(SyncCenterScreen), findsOneWidget);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('an actual sync error still has a review action online', (
    t,
  ) async {
    final session = Session(_AccountApi(offline: false))
      ..pendingSync = 1
      ..syncError = 'rejected';
    await _show(t, session, const AppShell(), width: 390);
    expect(find.textContaining('تحتاج إلى مراجعتك'), findsOneWidget);
    expect(find.text('التفاصيل'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
