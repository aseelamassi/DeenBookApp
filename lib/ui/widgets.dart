import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/format.dart';
import '../core/ledger.dart';
import '../core/session.dart';
import 'theme.dart';
import 'design.dart';

class Width extends StatelessWidget {
  const Width({super.key, required this.child, this.max = 480});
  final Widget child;
  final double max;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: max),
      child: child,
    ),
  );
}

class Surface extends StatelessWidget {
  const Surface({
    super.key,
    required this.child,
    this.color,
    this.borderColor,
    this.borderWidth = 1,
  });
  final Widget child;
  final Color? color;
  final Color? borderColor;
  final double borderWidth;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Material(
      color: color ?? context.deen.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(panelRadius),
        side: BorderSide(
          color: borderColor ?? context.deen.edge,
          width: borderWidth,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SizedBox(width: double.infinity, child: child),
      ),
    ),
  );
}

class Heading extends StatelessWidget {
  const Heading(this.text, {super.key, this.action});
  final String text;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(
      children: [
        Expanded(
          child: Text(text, style: Theme.of(context).textTheme.titleLarge),
        ),
        ?action,
      ],
    ),
  );
}

class Empty extends StatelessWidget {
  const Empty(
    this.title,
    this.message, {
    super.key,
    this.action,
    this.icon = Icons.auto_stories_outlined,
  });
  final String title, message;
  final Widget? action;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Surface(
    child: Column(
      children: [
        const SizedBox(height: 16),
        Icon(icon, size: 44, color: context.deen.muted),
        const SizedBox(height: 14),
        Text(
          title,
          style: Theme.of(context).textTheme.titleMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.deen.muted),
        ),
        const SizedBox(height: 16),
        ?action,
      ],
    ),
  );
}

class BusyButton extends StatelessWidget {
  const BusyButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
    this.icon,
    this.background,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final IconData? icon;
  final Color? background;
  @override
  Widget build(BuildContext context) => FilledButton(
    style: background == null
        ? null
        : FilledButton.styleFrom(
            backgroundColor: background,
            foregroundColor: Colors.white,
          ),
    onPressed: busy ? null : onPressed,
    child: busy
        ? const SizedBox(
            height: 22,
            width: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20),
                const SizedBox(width: 8),
              ],
              Flexible(child: Text(label, textAlign: TextAlign.center)),
            ],
          ),
  );
}

class Remote extends StatefulWidget {
  const Remote({
    super.key,
    required this.load,
    required this.builder,
    this.revision = 0,
  });
  final Future<Json> Function() load;
  final Widget Function(Json) builder;
  final int revision;
  @override
  State<Remote> createState() => _RemoteState();
}

class _RemoteState extends State<Remote> {
  late Future<Json> future;
  bool _loading = false;
  @override
  void initState() {
    super.initState();
    future = _load();
  }

  @override
  void didUpdateWidget(Remote oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision && !_loading) {
      future = _load();
    }
  }

  Future<Json> _load() async {
    final revision = widget.revision;
    _loading = true;
    try {
      return await widget.load();
    } finally {
      _loading = false;
      if (mounted && revision != widget.revision) {
        // Let FutureBuilder render this result before starting the next load.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_loading) {
            setState(() {
              future = _load();
            });
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Json>(
    future: future,
    builder: (c, s) {
      if (s.hasData) return widget.builder(s.data!);
      if (s.connectionState != ConnectionState.done) {
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(36),
            child: CircularProgressIndicator(),
          ),
        );
      }
      if (s.hasError) {
        return Empty(
          'تعذّر تحميل البيانات',
          '${s.error}',
          icon: Icons.cloud_off_outlined,
          action: OutlinedButton(
            onPressed: () => setState(() {
              future = _load();
            }),
            child: const Text('إعادة المحاولة'),
          ),
        );
      }
      return widget.builder(s.data!);
    },
  );
}

Widget field(
  TextEditingController controller,
  String label, {
  bool required = false,
  int max = 160,
  TextInputType? keyboard,
  String? Function(String?)? validator,
  int lines = 1,
  bool enabled = true,
}) => Padding(
  padding: const EdgeInsets.only(bottom: 16),
  child: TextFormField(
    controller: controller,
    enabled: enabled,
    keyboardType: keyboard,
    maxLines: lines,
    maxLength: max,
    decoration: InputDecoration(labelText: label, counterText: ''),
    validator:
        validator ??
        (required
            ? (v) => v == null || v.trim().isEmpty ? 'هذا الحقل مطلوب' : null
            : null),
  ),
);
String displayMoney(dynamic value) => money(value).replaceFirst('.00', '');
Widget amount(dynamic value, {Color? color, double size = 24}) => Text.rich(
  TextSpan(
    children: [
      TextSpan(text: displayMoney(value).replaceFirst(' ₪', '')),
      TextSpan(
        text: ' ₪',
        style: TextStyle(fontSize: size * .65, fontWeight: FontWeight.w700),
      ),
    ],
  ),
  textDirection: TextDirection.rtl,
  style: appText(size, color: color, weight: FontWeight.w900, height: 1.2),
);
Widget compactAmount(dynamic value, {double size = 17}) => ConstrainedBox(
  constraints: const BoxConstraints(maxWidth: 112),
  child: FittedBox(
    fit: BoxFit.scaleDown,
    child: amount(value, size: size),
  ),
);

Widget metric(String label, dynamic value, {Color? color}) => Builder(
  builder: (context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: TextStyle(color: context.deen.muted, fontSize: 12)),
      const SizedBox(height: 6),
      if (value == null)
        const Text('غير متاح محلياً')
      else
        FittedBox(child: amount(value, color: color)),
    ],
  ),
);
Widget partyTile(Json p, VoidCallback onTap) => Builder(
  builder: (context) => Card(
    elevation: 0,
    margin: const EdgeInsets.only(bottom: 10),
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: context.deen.primary.withValues(alpha: .07),
        child: Text((p['name'] as String? ?? '؟').characters.first),
      ),
      title: Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        balanceLabel(p),
        style: TextStyle(color: context.deen.muted, fontSize: 12),
      ),
      trailing: compactAmount(((p['balance'] as num?) ?? 0).abs()),
    ),
  ),
);

/// Supplier invoice photos must appear in both supplier statements and the
/// all-movements history. Do not show an action for invoices without a photo.
bool supplierInvoiceHasPhoto(Json entry) =>
    entry['kind'] == 'Purchase' &&
    (entry['hasInvoicePhoto'] == true ||
        (entry['invoicePhotoBase64'] is String &&
            (entry['invoicePhotoBase64'] as String).isNotEmpty));

/// Full-screen private viewer, with pinch-to-zoom and panning for receipt text.
/// The image is downloaded only after opening its attachment, not once per row.
class SupplierInvoicePhotoScreen extends StatelessWidget {
  const SupplierInvoicePhotoScreen({super.key, required this.bytes});
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) => Scaffold(
    key: const Key('supplier-invoice-photo-fullscreen'),
    backgroundColor: Colors.black,
    appBar: AppBar(
      title: const Text('صورة الفاتورة الورقية'),
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
    ),
    body: LayoutBuilder(
      builder: (context, size) => InteractiveViewer(
        minScale: 1,
        maxScale: 6,
        panEnabled: true,
        child: SizedBox(
          width: size.maxWidth,
          height: size.maxHeight,
          child: Image.memory(bytes, fit: BoxFit.contain),
        ),
      ),
    ),
  );
}

/// Request a written reason before a ledger entry is soft-voided.
/// A cancelled dialog never makes a network request.
Future<String?> askVoidReason(BuildContext context) => showDialog<String>(
  context: context,
  builder: (dialogContext) => const _VoidReasonDialog(),
);

class _VoidReasonDialog extends StatefulWidget {
  const _VoidReasonDialog();

  @override
  State<_VoidReasonDialog> createState() => _VoidReasonDialogState();
}

class _VoidReasonDialogState extends State<_VoidReasonDialog> {
  final controller = TextEditingController();
  final formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('شطب الحركة'),
    content: Form(
      key: formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'ستبقى الحركة ظاهرة في كشف الحساب وعليها خط شطب، لكن دون تأثير على الرصيد أو التقارير.',
          ),
          const SizedBox(height: 14),
          TextFormField(
            key: const Key('tc40-void-reason'),
            controller: controller,
            autofocus: true,
            maxLength: 500,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'سبب الشطب *',
              hintText: 'مثال: سُجّلت الحركة بالخطأ',
            ),
            validator: (value) => value == null || value.trim().isEmpty
                ? 'اكتب سبب الشطب أولًا'
                : null,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        key: const Key('tc40-void-only'),
        onPressed: () {
          if (formKey.currentState!.validate()) {
            Navigator.pop(context, controller.text.trim());
          }
        },
        child: const Text('شطب الحركة فقط'),
      ),
    ],
  );
}

Widget entryTile(
  Json e, {
  String? name,
  bool supplier = false,
  VoidCallback? onConfirm,
  VoidCallback? onVoid,
}) => Builder(
  builder: (context) {
    final pending = e['pendingConfirmation'] == true;
    final offlinePending = e['offlinePending'] == true;
    final voided = e['voidedAt'] != null;
    final actionPending = e['offlineLedgerAction'] != null;
    final value = netCents(e) / 100;
    final negative = ['Payment', 'Return'].contains(e['kind']);
    // A Purchase is a supplier invoice even in the global movements list.
    // The attachment must not depend on the screen passing supplier: true.
    final supplierInvoice = e['kind'] == 'Purchase';
    final supplierPayment = supplier && e['kind'] == 'Payment';
    final items = (e['items'] as List? ?? []);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name ??
                          (supplierInvoice
                              ? 'فاتورة بضاعة مورد'
                              : supplierPayment
                              ? 'سداد دفعة لمورد'
                              : kinds[e['kind']] ?? 'حركة'),
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: voided ? context.deen.muted : null,
                        decoration: voided ? TextDecoration.lineThrough : null,
                        decorationThickness: 2,
                      ),
                    ),
                    Text(
                      '${supplierInvoice ? 'فاتورة توريد' : kinds[e['kind']] ?? ''} · ${dateTimeStamp(e['occurredAt'])}'
                      '${supplierInvoice && (e['invoiceNumber'] ?? '').toString().isNotEmpty ? ' · رقم ${e['invoiceNumber']}' : ''}',
                      style: TextStyle(color: context.deen.muted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 110),
                child: FittedBox(
                  child: voided
                      ? Text(
                          money(negative ? -value : value),
                          style:
                              appText(
                                14,
                                color: context.deen.muted,
                                weight: FontWeight.w800,
                              ).copyWith(
                                decoration: TextDecoration.lineThrough,
                                decorationThickness: 2,
                              ),
                        )
                      : amount(
                          negative ? -value : value,
                          size: 14,
                          color: negative
                              ? context.deen.success
                              : context.deen.warm,
                        ),
                ),
              ),
            ],
          ),
          if (voided) ...[
            const SizedBox(height: 8),
            Text(
              'مشطوبة — لا تدخل في الرصيد أو التقارير',
              key: const Key('tc40-voided-label'),
              style: appText(
                11,
                color: context.deen.danger,
                weight: FontWeight.w800,
              ),
            ),
            if ((e['voidReason'] ?? '').toString().trim().isNotEmpty)
              Text(
                'سبب الشطب: ${e['voidReason']}',
                style: appText(11, color: context.deen.muted),
              ),
          ],
          const SizedBox(height: 8),
          if (e['kind'] == 'Payment' || amountCents(e['paidNow']) > 0)
            Text(
              methods[e['method']] ?? 'وسيلة قديمة',
              style: appText(10, color: context.deen.muted),
            ),
          if ((e['note'] ?? '').toString().isNotEmpty)
            Text(
              '${e['note']}',
              style: appText(11, color: context.deen.secondary),
            ),
          if ((e['counterpartyName'] ?? '').toString().isNotEmpty)
            Text(
              '${e['kind'] == 'Payment' && e['method'] != 'Cash'
                  ? 'اسم صاحب الحوالة'
                  : e['kind'] == 'Payment'
                  ? 'الدافع / المستلم'
                  : 'مستلم البضاعة'}: ${e['counterpartyName']}',
              style: const TextStyle(fontSize: 12),
            ),
          if (supplierInvoice && items.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: context.deen.inset,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: context.deen.edge),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final p in items) ...[
                    Text(
                      '${quantityText(((p['quantity'] as num) * 1000).round())} ${p['unit']} ${p['name']}',
                      style: appText(11, weight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${money(p['unitPrice'])} × ${quantityText(((p['quantity'] as num) * 1000).round())} = ${money(p['total'])}',
                      style: appText(
                        11,
                        color: context.deen.warm,
                        weight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            )
          else
            for (final p in items)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${p['name']} · ${quantityText(((p['quantity'] as num) * 1000).round())} ${p['unit']} · ${money(p['total'])}',
                  style: TextStyle(fontSize: 12, color: context.deen.muted),
                ),
              ),
          if (supplierInvoiceHasPhoto(e))
            Builder(
              builder: (context) => Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton.icon(
                    key: const Key('supplier-invoice-photo-action'),
                    onPressed: () async {
                      try {
                        final encoded = e['invoicePhotoBase64'];
                        // Pending offline invoices include their image bytes in the
                        // local outbox. Synced invoices are fetched securely by ID.
                        final bytes = encoded is String && encoded.isNotEmpty
                            ? base64Decode(encoded)
                            : await Scope.of(
                                context,
                              ).api.getInvoicePhoto('${e['id']}');
                        if (!context.mounted) return;
                        await Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) =>
                                SupplierInvoicePhotoScreen(bytes: bytes),
                          ),
                        );
                      } catch (error) {
                        if (context.mounted) message(context, error);
                      }
                    },
                    icon: const Icon(Icons.attach_file),
                    label: const Text('عرض صورة الفاتورة الورقية'),
                  ),
                ),
              ),
            ),
          if (amountCents(e['discount']) > 0)
            Text(
              'الخصم: ${money(e['discount'])}',
              style: const TextStyle(fontSize: 12),
            ),
          if (amountCents(e['paidNow']) > 0)
            Text(
              '${supplierInvoice ? 'دفعة فورية للمورد' : 'دفع فوري'}: ${money(e['paidNow'])}',
              style: const TextStyle(fontSize: 12),
            ),
          // Local projections carry a status in createdByName, not a person.
          if (!offlinePending &&
              (e['createdByName'] ?? '').toString().isNotEmpty)
            Text(
              'سجّلها: ${e['createdByName']}',
              style: TextStyle(fontSize: 11, color: context.deen.muted),
            ),
          if (e['balanceAfter'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'الرصيد بعدها: ${money(e['balanceAfter'])}',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            ),
          if (offlinePending)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: e['offlineBlocked'] == true
                  ? Text(
                      'حركة مرفوضة وغير محتسبة. راجعها في مركز المزامنة.',
                      style: TextStyle(fontSize: 12, color: context.deen.warm),
                    )
                  : Text(
                      'محفوظة على الجهاز',
                      style: TextStyle(fontSize: 12, color: context.deen.muted),
                    ),
            ),
          if (actionPending)
            e['offlineActionError'] != null
                ? Text(
                    'طلب الحركة يحتاج مراجعة في مركز المزامنة',
                    style: TextStyle(color: context.deen.warm),
                  )
                : Text(
                    'طلب ${e['offlineLedgerAction'] == 'void' ? 'الشطب' : 'التأكيد'} محفوظ على الجهاز',
                    style: TextStyle(fontSize: 12, color: context.deen.muted),
                  ),
          if (onVoid != null &&
              !offlinePending &&
              !voided &&
              !actionPending) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: onVoid,
                icon: const Icon(Icons.cancel_outlined, size: 18),
                label: const Text('شطب الحركة'),
              ),
            ),
          ],
          if (pending && !voided) ...[
            const SizedBox(height: 8),
            Text(
              'بانتظار وصول الحوالة — لم تُحتسب دفعة',
              style: TextStyle(color: context.deen.warm, fontSize: 12),
            ),
            if (onConfirm != null && !actionPending && !offlinePending)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: onConfirm,
                  icon: const Icon(Icons.check, size: 18),
                  label: const Text('تأكيد الوصول'),
                ),
              ),
          ],
        ],
      ),
    );
  },
);

void message(BuildContext context, Object text) => ScaffoldMessenger.of(
  context,
).showSnackBar(SnackBar(content: Text('$text')));
Future<T?> open<T>(BuildContext context, Widget screen) {
  if (screen is ModalForm) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      clipBehavior: Clip.antiAlias,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 480),
      // Use the keyboard-safe height for the modal itself. Previously the
      // sheet kept a fixed 78% of the full display *and* padded for the
      // keyboard, while its nested Scaffold subtracted the same keyboard
      // inset again. That left only the first field visible when typing.
      builder: (c) {
        final keyboardHeight = MediaQuery.viewInsetsOf(c).bottom;
        final displayHeight = MediaQuery.sizeOf(c).height;
        final usableHeight = (displayHeight - keyboardHeight)
            .clamp(0.0, displayHeight)
            .toDouble();
        return Padding(
          padding: EdgeInsets.only(bottom: keyboardHeight),
          child: SizedBox(
            height: usableHeight * (keyboardHeight > 0 ? .90 : .78),
            // The sheet is already above the keyboard. Do not also resize
            // the form's Scaffold for the same keyboard inset.
            child: MediaQuery.removeViewInsets(
              context: c,
              removeBottom: true,
              child: screen,
            ),
          ),
        );
      },
    );
  }
  return Navigator.of(
    context,
  ).push<T>(MaterialPageRoute(builder: (_) => screen));
}

Future<bool> confirm(BuildContext context, String title, String text) =>
    showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    ).then((v) => v ?? false);
