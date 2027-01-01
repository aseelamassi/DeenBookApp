import 'dart:convert';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:uuid/uuid.dart';

import '../core/api.dart';
import '../core/contact_phone.dart';
import '../core/format.dart';
import '../core/ledger.dart';
import '../core/supplier_invoice_note.dart';
import '../services/receipts.dart';
import 'invoice_items.dart';
import '../core/credit_limit.dart';
import 'supplier_invoice_items.dart';
import '../core/session.dart';
import '../core/storage.dart';
import '../core/voice_command.dart';
import '../ui/theme.dart';
import '../ui/design.dart';
import '../ui/widgets.dart';
import '../ui/party_lookup_field.dart';
import 'catalog.dart';
import 'reports.dart';
import 'voice_assistant.dart';

Future<void> quickAction(BuildContext context) async {
  final result = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Heading(
              '⚡ إجراء سريع في دفتر دين',
              action: IconButton(
                tooltip: 'إغلاق',
                onPressed: () => Navigator.pop(c),
                icon: const Icon(Icons.close),
              ),
            ),
            for (final row in [
              [('Debt', 'تسجيل دين'), ('Payment', 'قبض دفعة')],
              [('Purchase', 'فاتورة شراء'), ('SupplierPayment', 'دفع للمورد')],
              [('Customer', 'زبون جديد'), ('Product', 'صنف جديد')],
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    for (var i = 0; i < row.length; i++) ...[
                      if (i > 0) const SizedBox(width: 10),
                      Expanded(
                        child: DesignButton(
                          row[i].$2,
                          icon: row[i].$1.contains('Payment')
                              ? Icons.check
                              : Icons.add,
                          background:
                              row[i].$1 == 'Debt' || row[i].$1 == 'Purchase'
                              ? context.deen.peach
                              : context.deen.soft,
                          foreground:
                              row[i].$1 == 'Debt' || row[i].$1 == 'Purchase'
                              ? context.deen.warm
                              : context.deen.primary,
                          onTap: () => Navigator.pop(c, row[i].$1),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
  );
  if (result != null && context.mounted) {
    await open(
      context,
      result == 'Customer'
          ? const PartyForm(supplier: false)
          : result == 'Product'
          ? const ProductForm()
          : TransactionScreen(
              kind: result == 'SupplierPayment' ? 'Payment' : result,
              supplier: result == 'SupplierPayment' || result == 'Purchase',
            ),
    );
  }
}

String invoiceImageError(ImageSource source, String code) {
  final denied = code.contains('denied') || code.contains('restricted');
  if (!denied) {
    return 'تعذّر فتح الصورة. يمكنك استخدام طريقة أخرى أو حفظ الفاتورة دون صورة.';
  }
  final permission = source == ImageSource.camera ? 'الكاميرا' : 'الصور';
  return 'لم يُسمح بالوصول إلى $permission. يمكنك تغيير الإذن من الإعدادات أو حفظ الفاتورة دون صورة.';
}

class TransactionScreen extends StatefulWidget {
  const TransactionScreen({
    super.key,
    this.kind = 'Debt',
    this.party,
    this.initialProduct,
    this.rejectedRecord,
    this.initialVoiceDraft,
    this.voice = false,
    this.supplier = false,
  });
  final String kind;
  final Json? party, initialProduct, rejectedRecord;
  final bool voice, supplier;
  final VoiceDraft? initialVoiceDraft;
  @override
  State<TransactionScreen> createState() => _TransactionScreenState();
}

class _TransactionScreenState extends State<TransactionScreen> {
  final form = GlobalKey<FormState>();
  final _amountFocus = FocusNode();
  bool get _hasCredit => !supplier && (party?['balance'] as num? ?? 0) < 0;
  final total = TextEditingController(),
      paid = TextEditingController(),
      note = TextEditingController(),
      reference = TextEditingController(),
      invoice = TextEditingController(),
      discount = TextEditingController(text: '0'),
      counterparty = TextEditingController(),
      handed = TextEditingController();
  final lines = <InvoiceLine>[];
  final supplierPackCounts = <String, int>{};
  String? invoicePhotoBase64;
  String? invoicePhotoContentType;
  bool photoBusy = false;

  Future<void> capturePaperInvoice(ImageSource source) async {
    if (photoBusy || busy || pending != null) return;
    setState(() => photoBusy = true);
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        maxWidth: 1600,
        maxHeight: 2000,
        imageQuality: 70,
        requestFullMetadata: false,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (bytes.isEmpty || bytes.length > 1024 * 1024) {
        if (mounted) {
          message(context, 'الصورة كبيرة. اختر صورة أصغر من 1 ميجابايت.');
        }
        return;
      }
      // Determine MIME from bytes, not a platform filename extension.
      final jpeg =
          bytes.length >= 3 &&
          bytes[0] == 0xFF &&
          bytes[1] == 0xD8 &&
          bytes[2] == 0xFF;
      final png =
          bytes.length >= 8 &&
          bytes[0] == 0x89 &&
          bytes[1] == 0x50 &&
          bytes[2] == 0x4E &&
          bytes[3] == 0x47;
      if (!jpeg && !png) {
        if (mounted) {
          message(context, 'نوع الصورة غير مدعوم؛ استخدم JPG أو PNG.');
        }
        return;
      }
      if (mounted) {
        setState(() {
          invoicePhotoBase64 = base64Encode(bytes);
          invoicePhotoContentType = jpeg ? 'image/jpeg' : 'image/png';
        });
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      message(context, invoiceImageError(source, e.code));
    } catch (_) {
      if (mounted) {
        message(context, 'تعذّر اختيار الصورة. يمكنك حفظ الفاتورة دون صورة.');
      }
    } finally {
      if (mounted) setState(() => photoBusy = false);
    }
  }

  Widget paperInvoicePhotoCard() => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'صورة الفاتورة الورقية (اختياري)',
          style: appText(13, weight: FontWeight.w900),
        ),
        const SizedBox(height: 6),
        Text(
          'صوّر فاتورة المندوب للاحتفاظ بها مع الحركة. يمكنك تسجيل المبلغ فقط أو تفصيل الأصناف دون الحاجة إلى صورة.',
          style: appText(11, color: context.deen.secondary),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: busy || restoring || photoBusy || pending != null
                    ? null
                    : () => capturePaperInvoice(ImageSource.camera),
                icon: const Icon(Icons.camera_alt_outlined),
                label: const Text('تصوير الفاتورة'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: busy || restoring || photoBusy || pending != null
                    ? null
                    : () => capturePaperInvoice(ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('اختيار صورة'),
              ),
            ),
          ],
        ),
        if (photoBusy) const LinearProgressIndicator(),
        if (invoicePhotoBase64 != null) ...[
          const SizedBox(height: 10),
          Text(
            'تم إرفاق صورة الفاتورة ✓',
            style: appText(
              11,
              color: context.deen.success,
              weight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          InkWell(
            onTap: () => showDialog<void>(
              context: context,
              builder: (c) => Dialog(
                child: InteractiveViewer(
                  child: Image.memory(
                    base64Decode(invoicePhotoBase64!),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.memory(
                base64Decode(invoicePhotoBase64!),
                height: 115,
                fit: BoxFit.contain,
              ),
            ),
          ),
          if (pending == null)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        invoicePhotoBase64 = null;
                        invoicePhotoContentType = null;
                      }),
                icon: const Icon(Icons.delete_outline),
                label: const Text('إزالة الصورة'),
              ),
            ),
        ],
      ],
    ),
  );
  bool _updatingSupplierNote = false;
  bool _supplierNoteEdited = false;

  void _noteChangedByUser() {
    if (!_updatingSupplierNote && supplier && isInvoice) {
      _supplierNoteEdited = true;
    }
  }

  void _refreshSupplierInvoiceNote() {
    if (!supplier ||
        !isInvoice ||
        !itemMode ||
        _supplierNoteEdited ||
        pending != null) {
      return;
    }
    final generated = supplierInvoiceDescription(
      invoiceNumber: invoice.text,
      lines: lines,
      packCounts: supplierPackCounts,
    );
    if (generated == note.text) return;
    _updatingSupplierNote = true;
    note.text = generated;
    _updatingSupplierNote = false;
  }

  void _resetSupplierInvoiceNote() {
    _supplierNoteEdited = false;
    _refreshSupplierInvoiceNote();
    setState(() {});
  }

  bool itemMode = false, waiting = false, keepChange = false, receipt = false;
  bool get modern => Scope.of(context).ledgerV2;
  int get gross => cents(total.text) ?? 0;
  int get net => gross - (cents(discount.text) ?? 0);
  int get requestedPayment => isInvoice ? (cents(paid.text) ?? 0) : gross;
  int get actualPayment => modern && !supplier && method == 'Cash' && hasPayment
      ? effectivePayment(requestedPayment, cents(handed.text) ?? 0, keepChange)
      : requestedPayment;
  bool get pendingTransfer =>
      modern && kind == 'Payment' && !supplier && method != 'Cash' && waiting;
  void recalculate() {
    if (mounted) setState(() {});
  }

  void itemsChanged() => setState(() {
    total.text = decimalMoney(lines.fold(0, (sum, p) => sum + p.total));
    _refreshSupplierInvoiceNote();
  });
  String? voiceReview;
  bool voiceNeedsReview = false;
  bool voiceOpen = false;
  int voiceRevision = 0;
  Json? party, pending;
  String? replacesId;
  late String kind;
  String method = 'Cash';
  bool supplier = false, busy = false, restoring = true, hadUncertain = false;
  String? error;
  DateTime when = DateTime.now();
  late PendingOperation draft;
  bool get isInvoice => kind == 'Debt' || kind == 'Purchase';
  bool get isCustomerDebt => kind == 'Debt' && !supplier;
  bool get isCustomerPayment => kind == 'Payment' && !supplier;
  bool get timestampOnSave =>
      replacesId == null &&
      (isInvoice || kind == 'Payment' || (supplier && kind == 'Return'));
  bool get hasPayment =>
      kind == 'Payment' || (isInvoice && (cents(paid.text) ?? 0) > 0);
  String get supplierInvoiceNote {
    final body = note.text.trim();
    if (!supplier || !isInvoice || !itemMode || !_supplierNoteEdited) {
      return body;
    }
    // An edited description must still keep the package sizes that the
    // backend's LedgerItem schema cannot store in a dedicated column.
    final packages = [
      for (final item in lines)
        if (const {'كرتونة', 'صندوق', 'طرد', 'شوال'}.contains(item.unit))
          '${item.name}: ${supplierPackCounts[item.id] ?? 12} عبوة في ${item.unit}',
    ];
    if (packages.isEmpty) return body;
    return [
      body,
      'تفاصيل العبوات: ${packages.join('؛ ')}',
    ].where((line) => line.isNotEmpty).join('\n');
  }

  @override
  void initState() {
    super.initState();
    party = widget.party;
    kind = widget.kind;
    supplier =
        widget.supplier || kind == 'Purchase' || party?['kind'] == 'Supplier';
    // The sender of a customer transfer might be someone other than the customer.
    counterparty.text = kind == 'Payment' || supplier
        ? ''
        : (party?['name'] ?? '');
    note.addListener(_noteChangedByUser);
    invoice.addListener(_refreshSupplierInvoiceNote);
    for (final c in [total, paid, discount, handed]) {
      c.addListener(recalculate);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => restore());
  }

  Future<void> restore() async {
    final s = Scope.of(context);
    draft = PendingOperation(
      s.api.storage,
      s.shopId,
      userId: s.api.verifiedUserId,
    );
    try {
      final existing = await draft.read();
      final rejected = widget.rejectedRecord;
      final data =
          existing ??
          (rejected == null ? null : Json.from(rejected['body'] as Map));
      if (data != null) {
        if (existing != null &&
            (rejected == null ||
                existing['operationId'] != rejected['operationId'])) {
          replacesId = data.remove('_replacesOperationId') as String?;
          pending = data;
          hadUncertain = true;
        } else {
          replacesId = rejected!['operationId'] as String;
        }
        kind = data['kind'];
        total.text = '${data['amount']}';
        paid.text = '${data['paidNow'] ?? 0}';
        _supplierNoteEdited = true;
        note.text = data['note'] ?? '';
        reference.text = data['reference'] ?? '';
        invoice.text = data['invoiceNumber'] ?? '';
        invoicePhotoBase64 = data['invoicePhotoBase64'] as String?;
        invoicePhotoContentType = data['invoicePhotoContentType'] as String?;
        discount.text = '${data['discount'] ?? 0}';
        counterparty.text = data['counterpartyName'] ?? '';
        // Restore older drafts that kept the transfer sender in reference.
        if (data['kind'] == 'Payment' &&
            data['method'] != 'Cash' &&
            counterparty.text.trim().isEmpty) {
          counterparty.text = data['reference'] ?? '';
        }
        waiting = data['pendingConfirmation'] == true;
        lines.addAll(
          (data['items'] as List? ?? []).map(
            (p) => InvoiceLine.fromJson(Map<String, dynamic>.from(p)),
          ),
        );
        itemMode = lines.isNotEmpty;
        // Recover pack counts from the human-readable note in older drafts.
        for (final item in lines) {
          if (!const {'كرتونة', 'صندوق', 'طرد', 'شوال'}.contains(item.unit)) {
            continue;
          }
          final pattern = RegExp('${RegExp.escape(item.name)}.*?(\\d+) عبوة');
          final count = int.tryParse(
            pattern.firstMatch(note.text)?.group(1) ?? '',
          );
          if (count != null && count > 0) supplierPackCounts[item.id] = count;
        }
        method = data['method'] ?? 'Cash';
        when = DateTime.tryParse('${data['occurredAt']}')?.toLocal() ?? when;
        if (party?['id'] != data['partyId']) {
          party = null;
          party = await s.api.get('/api/parties/${data['partyId']}');
        }
        supplier = party?['kind'] == 'Supplier';
      }
    } catch (e) {
      error = '$e';
    } finally {
      if (replacesId == null &&
          pending == null &&
          supplier &&
          isInvoice &&
          modern) {
        itemMode = true;
        _refreshSupplierInvoiceNote();
      }
      if (pending == null &&
          widget.initialProduct != null &&
          mounted &&
          modern &&
          !supplier) {
        itemMode = true;
        lines.add(InvoiceLine.product(widget.initialProduct!, supplier));
        itemsChanged();
      }
      if (mounted) {
        setState(() {
          restoring = false;
          final initial = widget.initialVoiceDraft;
          if (pending == null && initial != null) applyVoiceDraft(initial);
        });
        if (widget.voice && pending == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) dictate();
          });
        }
      }
    }
  }

  @override
  void dispose() {
    _amountFocus.dispose();
    for (final c in [
      total,
      paid,
      note,
      reference,
      invoice,
      discount,
      counterparty,
      handed,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void applyVoiceDraft(VoiceDraft result) {
    kind = result.kind;
    supplier = result.supplier;
    party = result.party;
    lines
      ..clear()
      ..addAll(result.lines);
    supplierPackCounts.clear();
    itemMode = modern && isInvoice && lines.isNotEmpty;
    _supplierNoteEdited = true;
    invoice.clear();
    invoicePhotoBase64 = null;
    invoicePhotoContentType = null;
    total.text = result.totalCents == null
        ? ''
        : decimalMoney(result.totalCents!);
    paid.text = result.paidCents == null ? '' : decimalMoney(result.paidCents!);
    discount.text = '0';
    handed.clear();
    reference.clear();
    method = result.method;
    waiting = result.waiting;
    receipt = false;
    keepChange = false;
    counterparty.text = kind == 'Payment' || supplier
        ? ''
        : '${party?['name'] ?? ''}';
    note.text = result.note;
    voiceRevision++;
    voiceNeedsReview = result.warnings.isNotEmpty;
    voiceReview = result.warnings.isEmpty
        ? 'تمت تعبئة الحركة من الصوت. راجع الحساب والأصناف والمبالغ قبل الحفظ.'
        : 'راجع البيانات قبل الحفظ:\n${result.warnings.join('\n')}';
  }

  Future<void> dictate() async {
    if (busy ||
        restoring ||
        pending != null ||
        replacesId != null ||
        voiceOpen) {
      return;
    }
    final session = Scope.of(context);
    final shop = session.api.savedShopId;
    final user = session.api.verifiedUserId;
    final global = widget.voice && widget.party == null;
    final hadInput =
        (party != null && widget.party == null) ||
        method != 'Cash' ||
        waiting ||
        total.text.trim().isNotEmpty ||
        paid.text.trim().isNotEmpty ||
        note.text.trim().isNotEmpty ||
        lines.isNotEmpty ||
        invoice.text.trim().isNotEmpty ||
        invoicePhotoBase64 != null ||
        (cents(discount.text) ?? 0) > 0 ||
        handed.text.trim().isNotEmpty ||
        reference.text.trim().isNotEmpty;
    setState(() => voiceOpen = true);
    try {
      final result = await showVoiceAssistant(
        context,
        fixedParty: widget.party,
        fixedKind: global ? null : kind,
        fixedSupplier: global ? null : supplier,
      );
      if (!mounted || result == null || pending != null) return;
      if (shop != session.api.savedShopId ||
          user != session.api.verifiedUserId) {
        message(context, 'تغيّر الحساب. افتح شاشة الحركة من جديد.');
        return;
      }
      if (result.intent == VoiceIntent.openAccount) {
        final id = '${result.party!['id']}';
        if (!hadInput &&
            id == '${widget.party?['id']}' &&
            result.supplier == supplier) {
          Navigator.pop(context);
        } else {
          await open<void>(
            context,
            result.supplier ? SupplierDetail(id: id) : PartyDetail(id: id),
          );
        }
        return;
      }
      if (hadInput) {
        final replace = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('استبدال بيانات الحركة؟'),
            content: const Text(
              'سيتم استبدال البيانات الحالية غير المحفوظة بنتيجة الأمر الصوتي.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('استبدال'),
              ),
            ],
          ),
        );
        if (!mounted || replace != true) return;
      }
      if (shop != session.api.savedShopId ||
          user != session.api.verifiedUserId) {
        return;
      }
      final customerId = result.party?['id'];
      if (widget.party == null && !result.supplier && customerId != null) {
        var saved = false;
        await open<void>(
          context,
          PartyDetail(
            id: '$customerId',
            initialVoiceDraft: result,
            onVoiceSaved: () => saved = true,
          ),
        );
        if (mounted && saved) Navigator.pop(context, true);
        return;
      }
      setState(() => applyVoiceDraft(result));
    } finally {
      if (mounted) setState(() => voiceOpen = false);
    }
  }

  Future<void> save() async {
    if (busy || restoring || photoBusy || voiceOpen) return;
    final activeApi = Scope.of(context).api;
    if (draft.shopId != activeApi.savedShopId ||
        draft.userId != activeApi.verifiedUserId) {
      message(context, 'تغيّر الحساب. افتح شاشة الحركة من جديد.');
      return;
    }
    if (pending != null &&
        !modern &&
        [
          'discount',
          'items',
          'counterpartyName',
          'pendingConfirmation',
        ].any(pending!.containsKey)) {
      setState(
        () => error =
            'يحتاج الخادم إلى التحديث لحفظ هذه المسودة بأمان. المسودة ما زالت محفوظة.',
      );
      return;
    }
    if (pending == null) {
      if (supplier && isInvoice && itemMode) {
        if (lines.isEmpty) {
          message(
            context,
            'أضف صنفًا واحدًا على الأقل أو اختر المبلغ الإجمالي السريع.',
          );
          return;
        }
        if (lines.any(
          (line) =>
              line.name.trim().isEmpty ||
              line.name.trim().length > 160 ||
              line.price <= 0 ||
              line.quantity <= 0 ||
              line.unit.trim().isEmpty,
        )) {
          message(context, 'تأكد من اسم كل صنف وكميته وسعر الجملة قبل الحفظ.');
          return;
        }
      }
      if (!form.currentState!.validate()) return;
      if (supplier &&
          isInvoice &&
          itemMode &&
          supplierInvoiceNote.length > 2000) {
        message(
          context,
          'بيان الفاتورة طويل جدًا. اختصر الملاحظات أو عدد الأصناف.',
        );
        return;
      }
      if (party == null) {
        message(context, 'اختر ${supplier ? 'المورد' : 'الزبون'} أولاً.');
        return;
      }
    }
    if (pending == null && voiceNeedsReview) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('تأكيد البيانات بعد المراجعة'),
          content: const Text(
            'كان في الأمر الصوتي بيانات غير واضحة. هل راجعت الحساب وجميع الأصناف والمبالغ ووسيلة الدفع؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('الرجوع للمراجعة'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('نعم، احفظ الحركة'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true || busy || pending != null) return;
      final api = Scope.of(context).api;
      if (draft.shopId != api.savedShopId ||
          draft.userId != api.verifiedUserId) {
        message(context, 'تغيّر الحساب. افتح شاشة الحركة من جديد.');
        return;
      }
    }
    final session = Scope.of(context);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      pending ??= {
        'operationId': const Uuid().v4(),
        'partyId': party!['id'],
        'kind': kind,
        'amount': (kind == 'Payment' ? actualPayment : gross) / 100,
        'paidNow': isInvoice ? actualPayment / 100 : 0,
        if (modern) ...{
          'discount': isInvoice ? (cents(discount.text) ?? 0) / 100 : 0,
          'counterpartyName': counterparty.text.trim(),
          'pendingConfirmation': pendingTransfer,
          'items': isInvoice && itemMode
              ? lines
                    .map(
                      (p) => supplier ? p.toSupplierInvoiceJson() : p.toJson(),
                    )
                    .toList()
              : [],
        },
        'method': hasPayment ? method : 'Cash',
        'occurredAt': (timestampOnSave ? DateTime.now() : when)
            .toUtc()
            .toIso8601String(),
        // Supplier payments intentionally have no reference/sender field.
        // Existing customer transfer reports still use reference for sender.
        'reference': supplier && kind == 'Payment'
            ? ''
            : isCustomerPayment && method != 'Cash'
            ? counterparty.text.trim()
            : (hasPayment ? reference.text.trim() : ''),
        if (supplier && isInvoice && invoicePhotoBase64 != null) ...{
          'invoicePhotoBase64': invoicePhotoBase64,
          'invoicePhotoContentType': invoicePhotoContentType,
        },
        'invoiceNumber': invoice.text.trim().isEmpty
            ? null
            : invoice.text.trim(),
        'note': supplier && isInvoice && itemMode
            ? supplierInvoiceNote
            : note.text.trim(),
      };
      // Persist the exact request before network I/O; retries never create another ID.
      await draft.save({
        ...pending!,
        if (replacesId != null) '_replacesOperationId': replacesId,
      });
      final saved = await session.api.request(
        'POST',
        '/api/transactions',
        body: pending,
        replacesOperationId: replacesId,
      );
      final queued = saved is Map && saved['queued'] == true;
      await draft.clear();
      await session.updatePending();
      if (!queued &&
          receipt &&
          pending?['pendingConfirmation'] != true &&
          !supplier &&
          kind == 'Payment' &&
          mounted &&
          saved is Map &&
          canIssuePaymentReceipt(saved)) {
        try {
          await Receipts.payment(
            context,
            party!,
            Map<String, dynamic>.from(saved),
            session.shopName,
          );
        } catch (_) {
          if (mounted) {
            message(context, 'حُفظت الدفعة، وتعذّر فتح الإيصال.');
          }
        }
      }
      if (mounted) {
        message(
          context,
          queued && receipt && isCustomerPayment && !pendingTransfer
              ? 'حُفظت الدفعة على الجهاز دون فتح الإيصال.'
              : queued
              ? 'حُفظت الحركة على الجهاز'
              : 'حُفظت الحركة على الحساب',
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (e is ApiFailure && e.uncertain) hadUncertain = true;
      if (e is ApiFailure && !e.uncertain && !hadUncertain) {
        await draft.clear();
        replacesId = pending?['operationId'] as String?;
        pending = null;
        await session.updatePending();
      } else if (e is ApiFailure && e.rejected) {
        // A conflict is ambiguous. Require review in the sync center before
        // creating a different financial intent.
        await session.updatePending();
      }
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> discard() async {
    if (busy || pending == null) return;
    final session = Scope.of(context);
    final id = pending!['operationId'];
    final queued = await session.api.currentOutbox();
    if (!mounted || busy || pending?['operationId'] != id) return;
    if (queued.any((e) => e['operationId'] == id && e['blocked'] != true)) {
      message(
        context,
        'لم يتأكد حفظ الحركة. راجع «حالة الحفظ» قبل تسجيلها مرة أخرى.',
      );
      return;
    }
    if (!await confirm(
      context,
      'إلغاء المسودة المحفوظة',
      supplier
          ? 'قد تكون الحركة وصلت إلى الخادم. راجع سجل الحركات أولاً. هل تأكدت وتريد حذف المسودة فقط؟'
          : 'قد تكون الحركة وصلت إلى الخادم. راجع كشف الحساب أولاً. هل تأكدت وتريد حذف المسودة فقط؟',
    )) {
      return;
    }
    await draft.clear();
    if (mounted) {
      setState(() {
        pending = null;
        hadUncertain = false;
        error = null;
      });
    }
  }

  Widget _partySelector() {
    if (widget.party != null || pending != null || replacesId != null) {
      final identity = party == null ? '' : partyIdentity(party!);
      return ListTile(
        subtitle: identity.isEmpty
            ? null
            : Text(identity, style: appText(12, color: context.deen.secondary)),
        tileColor: context.deen.inset,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        leading: const Icon(Icons.person_outline),
        title: Text(
          '${party?['name'] ?? (supplier ? 'اختر المورد' : 'اختر الزبون')}',
        ),
        trailing: const Icon(Icons.lock_outline),
      );
    }
    return PartyLookupField(
      key: ValueKey(
        voiceRevision == 0
            ? 'party-search-$supplier'
            : 'party-search-$supplier-$voiceRevision',
      ),
      label: supplier ? 'المورد' : 'الزبون',
      selected: party,
      enabled: !busy,
      search: (text) async {
        final response = await Scope.of(context).api.get(
          supplier ? '/api/suppliers' : '/api/customers',
          query: {'search': text, 'sort': 'name', 'page': 1, 'size': 30},
        );
        return (response['items'] as List)
            .map((p) => Map<String, dynamic>.from(p as Map))
            .toList();
      },
      onSelected: (chosen) {
        setState(() {
          if (party?['id'] != chosen?['id']) receipt = false;
          party = chosen;
          if (kind != 'Payment' && !supplier) {
            counterparty.text = '${chosen?['name'] ?? ''}';
          } else {
            counterparty.clear();
          }
        });
        if (chosen != null && !itemMode && !(supplier && isInvoice)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                _amountFocus.context != null &&
                party?['id'] == chosen['id'] &&
                !busy &&
                pending == null) {
              _amountFocus.requestFocus();
            }
          });
        }
      },
    );
  }

  Widget _supplierInvoiceNumber() => TextFormField(
    controller: invoice,
    maxLength: 100,
    decoration: const InputDecoration(
      labelText: 'رقم الفاتورة',
      hintText: 'اختياري',
      counterText: '',
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            kind == 'Payment'
                ? (supplier
                      ? 'دفع للمورد'
                      : _hasCredit
                      ? 'زيادة الرصيد'
                      : 'قبض دفعة')
                : kind == 'Return'
                ? (supplier ? 'إرجاع للمورد' : 'إرجاع بضاعة')
                : supplier
                ? 'فاتورة شراء'
                : _hasCredit
                ? 'شراء من الرصيد'
                : 'تسجيل دين',
            style: appText(
              supplier && isInvoice ? 14 : 16,
              weight: FontWeight.w900,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            supplier && isInvoice
                ? 'أضف الأصناف لحساب إجمالي الفاتورة'
                : '${party?['name'] ?? (supplier ? 'اختر المورد' : 'اختر الزبون')}',
            style: appText(10, color: context.deen.muted),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
      actions: (isInvoice || kind == 'Payment' || kind == 'Return')
          ? [
              IconButton(
                key: Key(
                  kind == 'Payment'
                      ? (supplier
                            ? 'supplier-payment-description-microphone'
                            : 'payment-description-microphone')
                      : supplier
                      ? 'supplier-invoice-voice-microphone'
                      : kind == 'Return'
                      ? 'return-voice-microphone'
                      : 'debt-description-microphone',
                ),
                tooltip: 'المساعد الصوتي لتعبئة الحركة',
                onPressed: busy || pending != null || restoring || voiceOpen
                    ? null
                    : dictate,
                icon: Icon(Icons.mic_none, color: context.deen.primary),
              ),
            ]
          : null,
    ),
    bottomNavigationBar: Material(
      color: context.deen.surface,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            14,
            10,
            14,
            10 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Row(
            children: [
              Expanded(
                child: BusyButton(
                  label: pending != null
                      ? 'إعادة محاولة حفظ نفس الحركة'
                      : kind == 'Payment'
                      ? (_hasCredit ? 'حفظ الزيادة' : 'حفظ الدفعة')
                      : kind == 'Return'
                      ? 'حفظ المرتجع'
                      : supplier
                      ? 'حفظ الفاتورة'
                      : _hasCredit
                      ? 'حفظ الشراء'
                      : 'حفظ الدين',
                  background: kind == 'Payment'
                      ? context.deen.paid
                      : context.deen.solid,
                  busy: busy,
                  onPressed: restoring ? null : save,
                ),
              ),
              if (supplier && isInvoice) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: context.deen.solid,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    displayMoney(gross / 100),
                    style: appText(
                      11,
                      color: Colors.white,
                      weight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
    body: restoring
        ? const Center(child: CircularProgressIndicator())
        : Width(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (replacesId != null)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text(
                      'راجع المبلغ والتاريخ. سيحلّ التصحيح محل الحركة المرفوضة بعد تأكيده.',
                    ),
                  ),
                if (pending != null)
                  Surface(
                    color: context.deen.peach,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'لديك حركة بانتظار التأكد من حفظها',
                          style: appText(14, weight: FontWeight.w800),
                        ),
                        const Text(
                          'إعادة المحاولة تستخدم نفس الحركة المحفوظة لمنع تكرارها.',
                        ),
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: () => open(
                                context,
                                supplier
                                    ? const HistoryScreen()
                                    : PartyDetail(id: pending!['partyId']),
                              ),
                              child: Text(
                                supplier ? 'عرض سجل الحركات' : 'عرض كشف الحساب',
                              ),
                            ),
                            TextButton(
                              onPressed: busy ? null : discard,
                              child: const Text('حذف المسودة بعد التحقق'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                if (voiceReview != null)
                  Surface(
                    color: context.deen.peach,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          voiceReview!,
                          style: appText(12, weight: FontWeight.w700),
                        ),
                        TextButton.icon(
                          onPressed: busy || pending != null || voiceOpen
                              ? null
                              : dictate,
                          icon: const Icon(Icons.mic_none),
                          label: const Text('إعادة التحليل الصوتي'),
                        ),
                      ],
                    ),
                  ),
                Form(
                  key: form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // The customer-payment screen never offers a supplier
                      // switch. Supplier settlement remains in its separate
                      // flow from the suppliers section.
                      Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                Text(
                                  supplier ? 'المورد:' : 'الزبون:',
                                  style: appText(12, weight: FontWeight.w800),
                                ),
                                if (party != null)
                                  SoftTag(
                                    '${balanceLabel(party!)}: ${displayMoney((party!['balance'] as num).abs())}',
                                    color: context.deen.warm,
                                    background: context.deen.peach,
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            if (supplier && isInvoice)
                              LayoutBuilder(
                                builder: (context, dimensions) =>
                                    dimensions.maxWidth >= 295
                                    ? Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            flex: 2,
                                            child: _partySelector(),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: _supplierInvoiceNumber(),
                                          ),
                                        ],
                                      )
                                    : Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          _partySelector(),
                                          const SizedBox(height: 10),
                                          _supplierInvoiceNumber(),
                                        ],
                                      ),
                              )
                            else
                              _partySelector(),
                          ],
                        ),
                      ),
                      if (supplier && isInvoice) paperInvoicePhotoCard(),
                      IgnorePointer(
                        ignoring: pending != null || busy,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (modern && isInvoice) ...[
                              Segments<bool>(
                                items: {
                                  false: supplier
                                      ? 'مبلغ إجمالي سريع'
                                      : 'المسار السريع (مبلغ مباشر)',
                                  true: supplier
                                      ? 'تفصيل الأصناف والأسعار'
                                      : 'اختيار أصناف (بالقطعة/الوزن)',
                                },
                                selected: itemMode,
                                onSelected: (v) {
                                  setState(() {
                                    itemMode = v;
                                    if (!v &&
                                        supplier &&
                                        isInvoice &&
                                        !_supplierNoteEdited) {
                                      _updatingSupplierNote = true;
                                      note.clear();
                                      _updatingSupplierNote = false;
                                    }
                                  });
                                  if (itemMode) itemsChanged();
                                },
                              ),
                              const SizedBox(height: 12),
                              if (itemMode)
                                supplier && isInvoice
                                    ? SupplierInvoiceItems(
                                        key: ValueKey(
                                          'supplier-voice-$voiceRevision',
                                        ),
                                        lines: lines,
                                        onChanged: itemsChanged,
                                        packCounts: supplierPackCounts,
                                        onPackCountChanged: (id, count) {
                                          supplierPackCounts[id] = count;
                                          _refreshSupplierInvoiceNote();
                                        },
                                      )
                                    : InvoiceItems(
                                        key: ValueKey(
                                          'customer-voice-$voiceRevision',
                                        ),
                                        lines: lines,
                                        purchase: supplier,
                                        onChanged: itemsChanged,
                                      ),
                            ],
                            if (!supplier || !isInvoice || !itemMode)
                              Surface(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      supplier && isInvoice
                                          ? 'مبلغ إجمالي سريع'
                                          : 'المبلغ (₪)',
                                      style: appText(
                                        12,
                                        weight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    TextFormField(
                                      key: const Key('transaction-amount'),
                                      focusNode: _amountFocus,
                                      controller: total,
                                      enabled: !itemMode,
                                      textAlign: TextAlign.center,
                                      style: appText(
                                        28,
                                        weight: FontWeight.w900,
                                      ),
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      decoration: InputDecoration(
                                        hintText: '0',
                                        hintStyle: appText(
                                          28,
                                          color: context.deen.muted,
                                          weight: FontWeight.w900,
                                        ),
                                        fillColor: context.deen.inset,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 16,
                                              vertical: 6,
                                            ),
                                      ),
                                      validator: (v) =>
                                          (cents(v ?? '') ?? 0) <= 0
                                          ? 'أدخل مبلغاً أكبر من صفر وبدقتين عشريتين'
                                          : null,
                                    ),
                                    if (kind == 'Payment') ...[
                                      const SizedBox(height: 8),
                                      Wrap(
                                        spacing: 6,
                                        children: [
                                          ActionChip(
                                            label: const Text('100 شيكل'),
                                            onPressed: () => total.text = '100',
                                          ),
                                          if (amountCents(party?['balance']) >
                                              0)
                                            ActionChip(
                                              label: const Text('كامل المستحق'),
                                              onPressed: () =>
                                                  total.text = decimalMoney(
                                                    amountCents(
                                                      party?['balance'],
                                                    ),
                                                  ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            if (isInvoice && !supplier)
                              Surface(
                                child: ExpansionTile(
                                  key: ValueKey(
                                    'customer-paid-voice-$voiceRevision',
                                  ),
                                  initiallyExpanded:
                                      (cents(paid.text) ?? 0) > 0,
                                  maintainState: true,
                                  tilePadding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 8,
                                  ),
                                  childrenPadding: const EdgeInsets.fromLTRB(
                                    12,
                                    12,
                                    12,
                                    20,
                                  ),
                                  shape: const Border(),
                                  collapsedShape: const Border(),
                                  title: Text(
                                    'دفعة مع المشتريات (اختياري)',
                                    style: appText(13, weight: FontWeight.w800),
                                  ),
                                  children: [
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: Text(
                                        'المبلغ المدفوع من الزبون — شيكل',
                                        style: appText(
                                          12,
                                          weight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    TextFormField(
                                      key: const Key('customer-debt-paid-now'),
                                      controller: paid,
                                      textAlign: TextAlign.right,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      decoration: const InputDecoration(
                                        hintText: 'أدخل مبلغ الدفعة إن وُجد',
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 16,
                                        ),
                                      ),
                                      validator: (value) {
                                        if (value == null ||
                                            value.trim().isEmpty) {
                                          return null;
                                        }
                                        return cents(value) == null
                                            ? 'أدخل مبلغًا صحيحًا بالشيكل'
                                            : null;
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            if (hasPayment && !(supplier && isInvoice))
                              Surface(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      'وسيلة الدفع',
                                      style: appText(
                                        12,
                                        weight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Column(
                                      children: [
                                        for (var row = 0; row < 2; row++)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              bottom: 8,
                                            ),
                                            child: Row(
                                              children: [
                                                for (
                                                  var i = row * 2;
                                                  i < row * 2 + 2;
                                                  i++
                                                ) ...[
                                                  if (i % 2 == 1)
                                                    const SizedBox(width: 8),
                                                  Expanded(
                                                    child: DesignButton(
                                                      methods.values.elementAt(
                                                        i,
                                                      ),
                                                      icon: i == 0
                                                          ? Icons
                                                                .payments_outlined
                                                          : i == 3
                                                          ? Icons
                                                                .account_balance_outlined
                                                          : Icons
                                                                .account_balance_wallet_outlined,
                                                      background:
                                                          method ==
                                                              methods.keys
                                                                  .elementAt(i)
                                                          ? context.deen.solid
                                                          : context.deen.page,
                                                      foreground:
                                                          method ==
                                                              methods.keys
                                                                  .elementAt(i)
                                                          ? Colors.white
                                                          : context
                                                                .deen
                                                                .primary,
                                                      onTap: () => setState(
                                                        () => method = methods
                                                            .keys
                                                            .elementAt(i),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                      ],
                                    ),
                                    if (method != 'Cash' &&
                                        isCustomerPayment) ...[
                                      const SizedBox(height: 12),
                                      field(
                                        counterparty,
                                        'اسم صاحب الحوالة (اختياري)',
                                        required: false,
                                        max: 100,
                                      ),
                                    ],
                                    if (modern &&
                                        kind == 'Payment' &&
                                        !supplier &&
                                        method != 'Cash')
                                      CheckboxListTile(
                                        contentPadding: EdgeInsets.zero,
                                        key: const Key('wait-for-transfer'),
                                        title: const Text(
                                          'لم أستلم الحوالة بعد',
                                        ),
                                        subtitle: const Text(
                                          'تُحسب الدفعة يوم تأكيد وصول الحوالة.',
                                        ),
                                        value: waiting,
                                        onChanged: (v) => setState(() {
                                          waiting = v == true;
                                          if (waiting) receipt = false;
                                        }),
                                      ),
                                  ],
                                ),
                              ),
                            if (supplier && isInvoice)
                              Surface(
                                color: context.deen.mint,
                                child: ExpansionTile(
                                  key: const Key(
                                    'supplier-invoice-partial-payment',
                                  ),
                                  initiallyExpanded:
                                      (cents(paid.text) ?? 0) > 0,
                                  maintainState: true,
                                  tilePadding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                  ),
                                  childrenPadding: const EdgeInsets.fromLTRB(
                                    4,
                                    28,
                                    4,
                                    14,
                                  ),
                                  title: Text(
                                    'دفعت جزءًا من الفاتورة للمورد الآن؟',
                                    style: appText(
                                      12,
                                      weight: FontWeight.w900,
                                      color: context.deen.success,
                                    ),
                                  ),
                                  subtitle: Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      'سجّل المبلغ المدفوع ليُخصم من صافي مستحقات المورد.',
                                      style: appText(
                                        10,
                                        color: context.deen.secondary,
                                      ),
                                    ),
                                  ),
                                  children: [
                                    if (modern) ...[
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: Text(
                                          'خصم على الفاتورة (₪) — اختياري',
                                          style: appText(
                                            11,
                                            weight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      TextFormField(
                                        controller: discount,
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        textAlign: TextAlign.right,
                                        decoration: const InputDecoration(
                                          hintText: '0.00',
                                          contentPadding: EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 18,
                                          ),
                                        ),
                                        validator: (value) {
                                          final raw = (value ?? '').trim();
                                          final n = raw.isEmpty
                                              ? 0
                                              : cents(raw);
                                          return n == null ||
                                                  n < 0 ||
                                                  n >= gross
                                              ? 'الخصم يجب أن يكون أقل من قيمة الفاتورة'
                                              : null;
                                        },
                                      ),
                                      const SizedBox(height: 22),
                                    ],
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: Text(
                                        'المبلغ المدفوع الآن (₪)',
                                        style: appText(
                                          11,
                                          weight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    TextFormField(
                                      key: const Key(
                                        'supplier-invoice-paid-amount',
                                      ),
                                      controller: paid,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      textAlign: TextAlign.right,
                                      decoration: const InputDecoration(
                                        hintText: '0.00',
                                        contentPadding: EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 18,
                                        ),
                                      ),
                                      validator: (value) {
                                        final raw = (value ?? '').trim();
                                        final amount = raw.isEmpty
                                            ? 0
                                            : cents(raw);
                                        return amount == null ||
                                                amount < 0 ||
                                                amount > net
                                            ? 'الدفعة لا يجوز أن تتجاوز صافي الفاتورة'
                                            : null;
                                      },
                                    ),
                                    const SizedBox(height: 22),
                                    // Keep all three shortcuts on ONE row, with
                                    // two-line labels allowed on small phones.
                                    Row(
                                      children: [
                                        Expanded(
                                          child: OutlinedButton(
                                            key: const Key('supplier-pay-half'),
                                            onPressed: () =>
                                                paid.text = decimalMoney(
                                                  (net
                                                              .clamp(
                                                                0,
                                                                99999999900,
                                                              )
                                                              .toInt() +
                                                          1) ~/
                                                      2,
                                                ),
                                            style: OutlinedButton.styleFrom(
                                              minimumSize: const Size(0, 60),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 2,
                                                    vertical: 10,
                                                  ),
                                            ),
                                            child: Text(
                                              'دفع النصف 50%',
                                              textAlign: TextAlign.center,
                                              maxLines: 2,
                                              softWrap: true,
                                              style: appText(
                                                10,
                                                weight: FontWeight.w800,
                                                height: 1.25,
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: OutlinedButton(
                                            key: const Key('supplier-pay-full'),
                                            onPressed: () =>
                                                paid.text = decimalMoney(
                                                  net
                                                      .clamp(0, 99999999900)
                                                      .toInt(),
                                                ),
                                            style: OutlinedButton.styleFrom(
                                              minimumSize: const Size(0, 60),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 2,
                                                    vertical: 10,
                                                  ),
                                            ),
                                            child: Text(
                                              'دفع كامل الفاتورة',
                                              textAlign: TextAlign.center,
                                              maxLines: 2,
                                              softWrap: true,
                                              style: appText(
                                                10,
                                                weight: FontWeight.w800,
                                                height: 1.25,
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: OutlinedButton(
                                            key: const Key(
                                              'supplier-pay-later',
                                            ),
                                            onPressed: () => paid.clear(),
                                            style: OutlinedButton.styleFrom(
                                              minimumSize: const Size(0, 60),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 2,
                                                    vertical: 10,
                                                  ),
                                            ),
                                            child: Text(
                                              'آجل بالكامل',
                                              textAlign: TextAlign.center,
                                              maxLines: 2,
                                              softWrap: true,
                                              style: appText(
                                                10,
                                                weight: FontWeight.w800,
                                                height: 1.25,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (hasPayment) ...[
                                      const SizedBox(height: 16),
                                      Text(
                                        'وسيلة السداد',
                                        style: appText(
                                          11,
                                          weight: FontWeight.w800,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: [
                                          for (final m in methods.entries)
                                            ChoiceChip(
                                              label: Text(m.value),
                                              selected: method == m.key,
                                              onSelected: (_) => setState(
                                                () => method = m.key,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            // TC-26: the change calculator belongs only to the
                            // standalone customer payment flow. A payment entered
                            // with a purchase needs amount and payment method only.
                            if (modern &&
                                kind == 'Payment' &&
                                hasPayment &&
                                method == 'Cash' &&
                                !supplier)
                              Surface(
                                color: context.deen.mint,
                                child: ExpansionTile(
                                  maintainState: true,
                                  tilePadding: EdgeInsets.zero,
                                  title: Text(
                                    'حساب الباقي للزبون',
                                    style: appText(
                                      12,
                                      weight: FontWeight.w800,
                                      color: context.deen.success,
                                    ),
                                  ),
                                  subtitle: Text(
                                    'أدخل المبلغ الذي سلّمه الزبون نقدًا',
                                    style: appText(
                                      10,
                                      color: context.deen.success,
                                    ),
                                  ),
                                  children: [
                                    field(
                                      handed,
                                      'المبلغ المسلّم نقداً (اختياري)',
                                      keyboard:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      validator: (v) {
                                        if (v == null || v.isEmpty) return null;
                                        final n = cents(v);
                                        return n == null || n < requestedPayment
                                            ? 'المسلّم يجب أن يغطي الدفعة'
                                            : null;
                                      },
                                    ),
                                    Wrap(
                                      spacing: 6,
                                      children: [
                                        for (final n in [20, 50, 100, 200])
                                          ActionChip(
                                            label: Text('$n'),
                                            onPressed: () => handed.text = '$n',
                                          ),
                                      ],
                                    ),
                                    Text(
                                      'الباقي: ${displayMoney(((cents(handed.text) ?? 0) - requestedPayment).clamp(0, 99999999900) / 100)}',
                                    ),
                                    CheckboxListTile(
                                      contentPadding: EdgeInsets.zero,
                                      title: const Text(
                                        'أضف الباقي إلى رصيد الزبون',
                                      ),
                                      value: keepChange,
                                      onChanged: (v) =>
                                          setState(() => keepChange = v!),
                                    ),
                                  ],
                                ),
                              ),
                            if (modern && isInvoice && !supplier)
                              Surface(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      supplier
                                          ? 'اسم المستلم داخل المحل (اختياري):'
                                          : 'اسم الشخص اللي إجا اشترى أو استلم البضاعة (اختياري):',
                                      style: appText(
                                        12,
                                        weight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    if (!supplier && isInvoice)
                                      Wrap(
                                        spacing: 4,
                                        runSpacing: 4,
                                        children: [
                                          for (final preset in [
                                            'الزبون نفسه',
                                            'ابنه',
                                            'أخوه',
                                            'أحد أفراد العائلة',
                                          ])
                                            DesignButton(
                                              preset,
                                              height: 30,
                                              background: context.deen.page,
                                              onTap: () => counterparty.text =
                                                  preset == 'الزبون نفسه'
                                                  ? (party?['name'] ?? '')
                                                  : preset,
                                            ),
                                        ],
                                      ),
                                    const SizedBox(height: 12),
                                    field(
                                      counterparty,
                                      supplier
                                          ? 'مين استلم البضاعة داخل المحل؟'
                                          : 'مين اللي إجا اشترى / استلم البضاعة؟',
                                      max: 120,
                                    ),
                                  ],
                                ),
                              ),
                            Surface(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (!isCustomerPayment)
                                    Text(
                                      isInvoice
                                          ? (supplier
                                                ? 'بيان الفاتورة في السجل (اختياري):'
                                                : 'ملاحظات الفاتورة (اختياري)')
                                          : 'البيان / الملاحظة (اختياري):',
                                      style: appText(
                                        12,
                                        weight: FontWeight.w800,
                                      ),
                                    ),
                                  if (supplier && isInvoice && itemMode) ...[
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            _supplierNoteEdited
                                                ? 'تم تعديل البيان يدويًا؛ لن يُستبدل تلقائيًا'
                                                : 'يُولّد تلقائيًا من الأصناف ورقم الفاتورة',
                                            style: appText(
                                              10,
                                              color: context.deen.secondary,
                                            ),
                                          ),
                                        ),
                                        TextButton(
                                          onPressed: _resetSupplierInvoiceNote,
                                          child: const Text('توليد من جديد'),
                                        ),
                                      ],
                                    ),
                                  ],
                                  if (!isCustomerPayment)
                                    const SizedBox(height: 10),
                                  field(
                                    note,
                                    isCustomerPayment
                                        ? 'ملاحظة (اختياري)'
                                        : supplier && isInvoice
                                        ? 'تفاصيل البضاعة المستلمة أو ملاحظة'
                                        : supplier && kind == 'Return'
                                        ? 'تفاصيل البضاعة المرتجعة (اختياري)'
                                        : 'وصف الحركة (اختياري)',
                                    lines:
                                        isCustomerPayment ||
                                            (supplier && isInvoice)
                                        ? 2
                                        : 3,
                                    max: 2000,
                                  ),
                                  if (timestampOnSave && !isCustomerPayment)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 10),
                                      child: Text(
                                        'يُحفظ التاريخ والوقت تلقائيًا عند تسجيل الحركة.',
                                        style: appText(
                                          11,
                                          color: context.deen.secondary,
                                        ),
                                      ),
                                    ),
                                  if (!timestampOnSave) ...[
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            'التاريخ: ${day(when)}',
                                            style: appText(
                                              11,
                                              color: context.deen.secondary,
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'تغيير التاريخ',
                                          onPressed: () async {
                                            final d = await showDatePicker(
                                              context: context,
                                              firstDate: DateTime(2000),
                                              lastDate: DateTime.now(),
                                              initialDate: when,
                                            );
                                            if (d != null && mounted) {
                                              setState(
                                                () => when = DateTime(
                                                  d.year,
                                                  d.month,
                                                  d.day,
                                                  when.hour,
                                                  when.minute,
                                                ),
                                              );
                                            }
                                          },
                                          icon: const Icon(
                                            Icons.calendar_today_outlined,
                                            size: 20,
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (pending == null)
                                      OutlinedButton.icon(
                                        onPressed: busy || voiceOpen
                                            ? null
                                            : dictate,
                                        icon: Icon(Icons.mic_none, size: 20),
                                        label: Text(
                                          'المساعد الصوتي لتعبئة الحركة',
                                        ),
                                      ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (supplier && isInvoice && modern)
                        Surface(
                          color: context.deen.solid,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                spacing: 10,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    'إجمالي قيمة البضاعة (الفاتورة)',
                                    style: appText(11, color: Colors.white),
                                  ),
                                  Text(
                                    displayMoney(gross / 100),
                                    style: appText(
                                      16,
                                      weight: FontWeight.w900,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                              if ((cents(discount.text) ?? 0) > 0)
                                _SupplierInvoiceSummaryRow(
                                  'الخصم',
                                  '- ${displayMoney((cents(discount.text) ?? 0) / 100)}',
                                ),
                              if ((cents(paid.text) ?? 0) > 0)
                                _SupplierInvoiceSummaryRow(
                                  'المبلغ المدفوع الآن',
                                  '- ${displayMoney((cents(paid.text) ?? 0) / 100)}',
                                ),
                              const Divider(color: Colors.white38, height: 22),
                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                spacing: 10,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    'المتبقي من هذه الفاتورة',
                                    style: appText(
                                      12,
                                      color: Colors.white,
                                      weight: FontWeight.w900,
                                    ),
                                  ),
                                  Text(
                                    displayMoney(
                                      ((net - actualPayment).clamp(
                                            0,
                                            99999999900,
                                          )) /
                                          100,
                                    ),
                                    style: appText(
                                      17,
                                      color: Colors.white,
                                      weight: FontWeight.w900,
                                    ),
                                  ),
                                ],
                              ),
                              if (party != null) ...[
                                const SizedBox(height: 6),
                                Text(
                                  'رصيد المورد بعد الحفظ: ${displayMoney((amountCents(party!['balance']) + net - actualPayment) / 100)}',
                                  style: appText(
                                    10,
                                    color: const Color(0xFFDBDEFF),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      if (modern && party != null && !(supplier && isInvoice))
                        Surface(
                          color: context.deen.soft,
                          child: Builder(
                            builder: (_) {
                              final delta = pendingTransfer
                                  ? 0
                                  : isInvoice
                                  ? net - actualPayment
                                  : -(kind == 'Payment'
                                        ? actualPayment
                                        : gross);
                              final next =
                                  amountCents(party!['balance']) + delta;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    pendingTransfer
                                        ? 'الرصيد لن يتغيّر الآن'
                                        : 'الرصيد بعد الحفظ',
                                  ),
                                  amount(next.abs() / 100),
                                  Text(
                                    balanceLabel({
                                      ...party!,
                                      'balance': next / 100,
                                    }),
                                  ),
                                  if (isInvoice)
                                    Text(
                                      'صافي الفاتورة: ${displayMoney(net / 100)}',
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      if (modern &&
                          isCustomerPayment &&
                          party != null &&
                          pending == null &&
                          !pendingTransfer &&
                          !Scope.of(context).isOffline)
                        CheckboxListTile(
                          key: const Key('payment-receipt'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            internationalContactPhone(
                                      '${party?['phone'] ?? ''}',
                                    ) ==
                                    null
                                ? 'مشاركة الإيصال'
                                : 'فتح الإيصال في واتساب',
                          ),
                          subtitle: const Text(
                            'بعد الحفظ، راجع الإيصال وأرسله بنفسك.',
                          ),
                          value: receipt,
                          onChanged: busy
                              ? null
                              : (v) => setState(() => receipt = v == true),
                        ),
                      if (isCustomerDebt && party != null) ...[
                        Builder(
                          builder: (context) {
                            final projected =
                                (amountCents(party!['balance']) +
                                    net -
                                    actualPayment) /
                                100;
                            final status = creditLimitStatus(
                              projected,
                              party!['creditLimit'],
                            );
                            if (!status.needsWarning) {
                              return const SizedBox.shrink();
                            }
                            return Surface(
                              color: context.deen.dangerSoft,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    '⚠️ ${status.label}',
                                    style: appText(
                                      13,
                                      weight: FontWeight.w900,
                                      color:
                                          status.level ==
                                              CreditLimitLevel.exceeded
                                          ? context.deen.dangerStrong
                                          : context.deen.danger,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'الدين بعد الحفظ ${displayMoney(projected)} · الحدّ ${displayMoney(status.limit!)}',
                                    style: appText(
                                      11,
                                      color: context.deen.dangerStrong,
                                    ),
                                  ),
                                  Text(
                                    status.excess > 0
                                        ? 'التجاوز بمقدار ${displayMoney(status.excess)}'
                                        : 'المتبقي حتى الحدّ ${displayMoney(status.remaining)}',
                                    style: appText(
                                      11,
                                      color: context.deen.dangerStrong,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'يمكنك المتابعة بعد مراجعة المبلغ.',
                                    style: appText(
                                      10,
                                      color: context.deen.danger,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                      if (error != null)
                        Text(
                          error!,
                          style: TextStyle(color: context.deen.danger),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
  );
}

class _SupplierInvoiceSummaryRow extends StatelessWidget {
  const _SupplierInvoiceSummaryRow(this.label, this.value);
  final String label, value;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 7),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 10,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(label, style: appText(10, color: const Color(0xFFDBDEFF))),
        Text(value, style: appText(11, color: Colors.white)),
      ],
    ),
  );
}
