import 'package:deenbook/core/app_version.dart';
import 'package:deenbook/core/ledger.dart';
import 'package:deenbook/core/voice_command.dart';
import 'package:deenbook/features/profile.dart';
import 'package:deenbook/features/supplier_invoice_items.dart';
import 'package:deenbook/services/subscription_contact.dart';
import 'package:deenbook/ui/password_strength.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'phase5_home_test.dart' show mount, settle;
import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only new credentials require all server character classes', () {
    for (final value in [
      'Aa1!',
      'abcdefghijkl',
      'ABCDEFGHI123!',
      'abcdefghi123!',
      'Flowers9abc4',
      'abcdefghijkA!',
      'abcdefghijkA!١',
    ]) {
      expect(newPasswordError(value), isNotNull);
    }
    expect(newPasswordError('Testing-1234!'), isNull);
  });
  test('build overrides come from the installed package', () async {
    const channel = MethodChannel('deenbook/app_info');
    final binary =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => binary.setMockMethodCallHandler(channel, null));
    binary.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'version');
      return {'name': '2.8.1', 'build': '72'};
    });
    expect(await installedVersion(), '2.8.1+72');
    binary.setMockMethodCallHandler(channel, null);
    expect(await installedVersion(), isNull);
  });
  testWidgets(
    'store recovery shows number and a non-WhatsApp path before entering credentials',
    (t) async {
      final s = (await t.runAsync(() => fakeSession(login: false)))!;
      await mount(t, s, const AccountHelp(reset: true));
      expect(find.text(supportNumber), findsOneWidget);
      await t.tap(find.text('اتصل بالدعم أو انسخ الرقم'));
      await t.pumpAndSettle();
      expect(find.text('اتصال هاتفي'), findsOneWidget);
      expect(find.byTooltip('نسخ رقم الدعم'), findsOneWidget);
    },
  );
  testWidgets(
    'trial activation replaces signup and back cannot submit it again',
    (t) async {
      var sent = 0;
      final s = (await t.runAsync(
        () => fakeSession(
          login: false,
          override: (r) {
            if (r.path != '/api/registration') return null;
            sent++;
            return response({
              'state': 'TrialActive',
              'trialStartedAt': '2026-01-01',
              'trialEndsAt': '2026-01-15',
            });
          },
        ),
      ))!;
      await mount(
        t,
        s,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const AccountHelp()),
              ),
              child: const Text('الدخول'),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        final target = find.text(label).first;
        await t.ensureVisible(target);
        await t.tap(target);
        await settle(t);
        await t.pumpAndSettle();
      }

      await tap('الدخول');
      await t.enterText(
        find.widgetWithText(TextFormField, 'اسم صاحب المحل'),
        'صاحب الاختبار',
      );
      await t.enterText(
        find.widgetWithText(TextFormField, 'اسم المحل'),
        'محل تجريبي',
      );
      await t.enterText(
        find.widgetWithText(TextFormField, 'رقم الجوال'),
        '0599000001',
      );
      final pass = find.byKey(const Key('registration-password'));
      await t.enterText(pass, 'testing-1234!');
      t.testTextInput.hide();
      await tap('متابعة ←');
      expect(sent, 0);
      expect(pass, findsOneWidget);
      expect(find.text(passwordRules), findsOneWidget);
      await t.enterText(pass, 'Testing-1234!');
      t.testTextInput.hide();
      await tap('متابعة ←');
      await tap('متابعة ←');
      await tap('طلب بدء تجربة مجانية');
      expect(find.text('تم تفعيل التجربة المجانية'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('طلب بدء تجربة مجانية'), findsNothing);
      expect(find.text('الدخول'), findsOneWidget);
      expect(sent, 1);
    },
  );
  testWidgets('worker form refuses an incomplete new password before sending', (
    t,
  ) async {
    var sent = 0;
    final s = (await t.runAsync(
      () => fakeSession(
        override: (r) {
          if (r.path != '/api/workers') return null;
          if (r.method == 'POST') sent++;
          return response({'workers': [], 'limit': 2});
        },
      ),
    ))!;
    await mount(t, s, const WorkersScreen());
    expect(find.text(passwordRules), findsOneWidget);
    for (final line in [
      ('اسم العامل', 'عامل تجريبي'),
      ('رقم جوال العامل', '0599000003'),
      ('كلمة مرور العامل · 12 حرفاً أو أكثر', 'onlylowercase'),
    ]) {
      await t.enterText(find.widgetWithText(TextField, line.$1), line.$2);
    }
    t.testTextInput.hide();
    await t.ensureVisible(find.text('إضافة عامل').last);
    await t.tap(find.text('إضافة عامل').last);
    await settle(t);
    expect(sent, 0);
    expect(find.text('أضف حرفًا إنجليزيًا كبيرًا'), findsOneWidget);
  });
  for (final unit in ['كيس', 'كغم', 'علبة', 'ربطة']) {
    testWidgets(
      'voice supplier line $unit opens, edits and serializes on narrow RTL screens',
      (t) async {
        final supplier = party(supplier: true);
        final parsed = parseVoiceCommand(
          'كيس سكر بسعر 10',
          customers: [],
          suppliers: [supplier],
          products: [],
          fixedSupplier: true,
          fixedKind: 'Purchase',
          fixedParty: supplier,
        );
        expect(parsed.lines.single.unit, 'كيس');
        final lines = <InvoiceLine>[parsed.lines.single.withUnit(unit)];
        final id = lines.single.id;
        t.view.physicalSize = const Size(360, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        await t.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: StatefulBuilder(
                  builder: (ctx, update) => SingleChildScrollView(
                    child: SupplierInvoiceItems(
                      lines: lines,
                      packCounts: {},
                      onPackCountChanged: (_, _) {},
                      onChanged: () => update(() {}),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byType(DropdownButtonFormField<String>));
        await t.pumpAndSettle();
        await t.tap(find.text(unit).last);
        await t.pumpAndSettle();
        await t.enterText(
          find.byKey(ValueKey('supplier-name-$id')),
          'سكر ناعم',
        );
        await t.pumpAndSettle();
        final line = lines.single.toSupplierInvoiceJson();
        expect(line['unit'], unit);
        expect(line['name'], 'سكر ناعم');
        expect(line['total'], 10);
        expect(t.takeException(), isNull);
      },
    );
  }
}
