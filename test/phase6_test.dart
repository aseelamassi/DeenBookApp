import 'dart:convert';

import 'package:deenbook/core/api.dart';
import 'package:deenbook/features/profile.dart';
import 'package:deenbook/main.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fakes.dart';
import 'support/network_frames.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'archive goes to the share sheet as original bytes without a snapshot',
    () async {
      final store = MemoryStorage();
      final raw = utf8.encode(
        '{"schemaVersion":2,"shop":{"name":"متجر النجاح"},"entries":[]}',
      );
      var exports = 0;
      final session = await fakeSession(
        store: store,
        override: (request) {
          if (request.path != '/api/backup/export') return null;
          exports++;
          expect(request.responseType, ResponseType.bytes);
          expect(request.headers['Authorization'], isNotEmpty);
          return ResponseBody.fromBytes(
            raw,
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json; charset=utf-8'],
            },
          );
        },
      );
      expect(await session.api.downloadArchive(), raw);
      expect(exports, 1);
      expect(
        store.values.values.any((v) => v.contains('متجر النجاح')),
        isFalse,
      );
      expect(
        await session.api.offlineVault.readSnapshot(
          session.shopId,
          '/api/backup/export',
          null,
        ),
        isNull,
      );
    },
  );

  test('an HTML error page is never shared as a JSON archive', () async {
    final session = await fakeSession(
      override: (r) => r.path == '/api/backup/export'
          ? ResponseBody.fromString(
              '<html/>',
              200,
              headers: {
                Headers.contentTypeHeader: ['text/html'],
              },
            )
          : null,
    );
    await expectLater(
      session.api.downloadArchive(),
      throwsA(isA<ApiFailure>()),
    );
  });

  for (final available in [true, false]) {
    testWidgets(
      'conflict checks the actual pending request, online=$available',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var submissions = 0;
        var statusReads = 0;
        final s = (await tester.runAsync(
          () => fakeSession(
            active: false,
            override: (r) {
              if (r.path == '/api/subscription/activation') {
                statusReads++;
                if (statusReads == 1) return response({'request': null});
                if (!available) {
                  return response({'message': 'unavailable'}, status: 503);
                }
                return response({
                  'request': {
                    'status': 'Pending',
                    'id': 'server-id',
                    'months': 1,
                    'amount': 60,
                    'senderName': 'المرسل المسجل',
                    'createdAt': '2026-12-15T19:01:00Z',
                  },
                });
              }
              if (r.path == '/api/subscription/activation-request' &&
                  r.method == 'POST') {
                submissions++;
                return response({'message': 'طلب سابق'}, status: 409);
              }
              return null;
            },
          ),
        ))!;
        await tester.pumpWidget(DeenBookApp(session: s));
        await pumpNetwork(tester);
        await tester.scrollUntilVisible(
          find.byType(TextField).first,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(find.byType(TextField).first, 'طلب ثان');
        tester.testTextInput.hide();
        await pumpNetwork(tester);
        final submit = find.text('أرسلت التحويل — إرسال طلب التفعيل');
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await pumpNetwork(tester);
        expect(submissions, 1);
        expect(statusReads, 2);
        expect(submit, findsNothing);
        expect(find.textContaining('طلب ثان'), findsNothing);
        if (available) {
          expect(find.text('طلب اشتراك قيد المراجعة'), findsOneWidget);
          expect(find.textContaining('المرسل المسجل'), findsOneWidget);
          expect(find.textContaining('وقت الطلب'), findsOneWidget);
          expect(find.textContaining('شهر واحد · 60'), findsOneWidget);
        } else {
          expect(
            find.text('تعذّر التحقق من حالة طلب الاشتراك'),
            findsOneWidget,
          );
          expect(find.text('إعادة التحقق'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
      skip: playConsumptionOnly,
    );
  }
}
