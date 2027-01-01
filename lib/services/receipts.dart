import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/api.dart';
import '../core/collection_accounts.dart';
import '../core/contact_phone.dart';
import '../core/format.dart';
import '../core/ledger.dart';
import '../core/session.dart';
import '../ui/widgets.dart';

class Receipts {
  static Future<void> draft(
    BuildContext context,
    String text,
    String phone,
  ) async {
    final uri = whatsappContactUri(phone, text);
    if (uri != null) {
      try {
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          return;
        }
      } catch (_) {
        // A missing WhatsApp handler must not lose the statement text.
      }
    }
    if (!context.mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        text: text,
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }

  static Future<void> payment(
    BuildContext context,
    Json party,
    Json e,
    String shop,
  ) async {
    if (!canIssuePaymentReceipt(e) || e['partyId'] != party['id']) {
      message(context, 'الإيصال متاح بعد تأكيد الدفعة على الخادم.');
      return;
    }
    await draft(
      context,
      '$shop\nتم تسجيل الدفعة\n${party['name']}\n${money(e['amount'])} · ${dateTimeStamp(e['occurredAt'])}\nرقم الحركة: ${e['id']}',
      '${party['phone'] ?? ''}',
    );
  }

  static String statementText(
    Json source,
    String shop, {
    DateTimeRange? range,
    List<ShopCollectionAccount> collectionAccounts = const [],
  }) {
    final s = confirmedStatement(source);
    String balance(dynamic value) => value == null ? 'غير متاح' : money(value);
    return [
      shop,
      'كشف حساب ${s['party']['name']}',
      if (range != null) 'من ${day(range.start)} إلى ${day(range.end)}',
      ...statementNotices(s),
      'رصيد بداية الفترة: ${balance(s['openingBalance'])}',
      for (final e in s['entries'] as List<Json>)
        [
          dateTimeStamp(e['occurredAt']),
          kinds[e['kind']] ?? 'حركة',
          money(netCents(e) / 100),
          if (amountCents(e['paidNow']) != 0) 'دفع فوري ${money(e['paidNow'])}',
        ].join(' · '),
      'رصيد نهاية الفترة: ${balance(s['closingBalance'])}',
      if (s['party']['kind'] == 'Customer' && collectionAccounts.isNotEmpty)
        ...collectionAccountLines(collectionAccounts),
    ].join('\n');
  }

  static Future<void> statement(
    BuildContext context,
    Json s,
    String shop, {
    DateTimeRange? range,
    List<ShopCollectionAccount> collectionAccounts = const [],
  }) => draft(
    context,
    statementText(
      s,
      shop,
      range: range,
      collectionAccounts: collectionAccounts,
    ),
    '${s['party']['phone'] ?? ''}',
  );
  static Future<bool> confirmTransfer(BuildContext context, Json entry) async {
    if (!await confirm(
      context,
      'تأكيد وصول الحوالة',
      'هل وصلت حوالة ${money(entry['amount'])} فعلياً؟ تُقيد في الحساب والمقبوضات بتاريخ تأكيد الخادم. إذا كنت دون إنترنت، يُعتمد وقت وصول التأكيد إلى الخادم.',
    )) {
      return false;
    }
    if (!context.mounted) return false;
    final session = Scope.of(context);
    try {
      final updated = await session.api.request(
        'POST',
        '/api/transactions/${entry['id']}/confirm',
      );
      if (updated is Map && updated['queued'] == true) {
        entry['offlineLedgerAction'] = 'confirm';
        await session.updatePending();
        session.changed();
        if (context.mounted) {
          message(context, 'حُفظ طلب التأكيد. سيُعتمد الرصيد بعد المزامنة.');
        }
        return true;
      }
      if (updated is! Map ||
          updated['id'] != entry['id'] ||
          updated['partyId'] != entry['partyId'] ||
          updated['pendingConfirmation'] != false ||
          !canIssuePaymentReceipt(updated)) {
        throw ApiFailure('تعذّر التحقق من وصول الحوالة. راجع كشف الحساب.');
      }
      entry.remove('offlineLedgerAction');
      entry.addAll(Map<String, dynamic>.from(updated));
      // Re-fetch balances and statements from the backend after confirmation.
      session.changed();
      return true;
    } catch (e) {
      if (context.mounted) message(context, e);
      return false;
    }
  }
}
