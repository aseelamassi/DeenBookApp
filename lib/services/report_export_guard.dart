import 'package:flutter/material.dart';

import '../core/session.dart';
import '../ui/widgets.dart';

/// Exports are based on server records only; an outbox pending sync does not
/// invalidate already confirmed server transactions. Never silently mix the
/// local outbox into the authoritative financial report.
class ReportExportGuard {
  const ReportExportGuard._();

  static bool available({
    required bool loading,
    required bool exporting,
    required String? error,
  }) => !loading && !exporting && error == null;

  static String pendingNotice(int count) =>
      'هناك $count حركة محفوظة على الجهاز بانتظار التأكيد. '
      'هذه الحركات غير مشمولة في التقرير.';

  static Future<bool> confirmServerOnly(
    BuildContext context,
    Session session,
  ) async {
    if (session.isOffline) {
      return confirm(
        context,
        'تصدير نسخة محلية غير مكتملة',
        'ستشمل النسخة الحركات المؤكدة الموجودة على الجهاز فقط. قد تكون قديمة أو ناقصة. هل تريد المتابعة؟',
      );
    }
    if (session.pendingFinancialSync == 0) return true;
    return confirm(
      context,
      'تصدير الحركات المؤكدة فقط',
      '${pendingNotice(session.pendingFinancialSync)}\n\n'
          'هل تريد المتابعة بالحركات المؤكدة فقط؟ '
          'يمكنك الإلغاء وإكمال المزامنة أولًا.',
    );
  }
}
