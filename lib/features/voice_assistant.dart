import 'dart:async';

import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../core/api.dart';
import '../core/ledger.dart';
import '../core/session.dart';
import '../core/voice_command.dart';
import '../ui/theme.dart';

/// Voice is only a draft: the normal transaction screen owns validation/save.
Future<VoiceDraft?> showVoiceAssistant(
  BuildContext context, {
  Json? fixedParty,
  String? fixedKind,
  bool? fixedSupplier,
}) {
  final session = Scope.of(context);
  return showDialog<VoiceDraft>(
    context: context,
    builder: (_) => _VoiceAssistant(
      api: session.api,
      modern: session.ledgerV2,
      fixedParty: fixedParty,
      fixedKind: fixedKind,
      fixedSupplier: fixedSupplier,
    ),
  );
}

class _VoiceAssistant extends StatefulWidget {
  const _VoiceAssistant({
    required this.api,
    required this.modern,
    this.fixedParty,
    this.fixedKind,
    this.fixedSupplier,
  });
  final Api api;
  final bool modern;
  final Json? fixedParty;
  final String? fixedKind;
  final bool? fixedSupplier;
  @override
  State<_VoiceAssistant> createState() => _VoiceAssistantState();
}

class _VoiceAssistantState extends State<_VoiceAssistant> {
  final text = TextEditingController();
  final speech = SpeechToText();
  bool listening = false, loading = false, starting = true, finishing = false;
  bool recording = false, accepted = false;
  int localeAttempt = 0;
  Timer? recordingTimeout;
  String? status;
  String operation = 'auto';
  VoiceDraft? draft;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) startRecording();
    });
  }

  @override
  void dispose() {
    recordingTimeout?.cancel();
    speech.statusListener = null;
    speech.errorListener = null;
    unawaited(speech.cancel());
    text.dispose();
    super.dispose();
  }

  void invalidate() => setState(() {
    draft = null;
    accepted = false;
  });

  void endRecording({String? error}) {
    if (!mounted || !recording) return;
    recordingTimeout?.cancel();
    setState(() {
      recording = starting = listening = finishing = false;
      status = error;
    });
    if (error == null) unawaited(analyze(applyAutomatically: true));
  }

  void waitForResult() {
    if (finishing) return;
    setState(() {
      starting = listening = false;
      finishing = true;
    });
    recordingTimeout?.cancel();
    recordingTimeout = Timer(const Duration(seconds: 5), () {
      endRecording(
        error: 'لم يكتمل التعرّف على الكلام. حاول مرة أخرى أو راجع النص.',
      );
      unawaited(speech.cancel());
    });
  }

  Future<void> stopRecording() async {
    waitForResult();
    try {
      await speech.stop();
    } catch (_) {
      endRecording(error: 'تعذّر إنهاء التسجيل. حاول مرة أخرى أو اكتب الأمر.');
    }
  }

  Future<void> startRecording() async {
    if (recording || loading) return;
    setState(() {
      recording = starting = true;
      status = null;
      draft = null;
      accepted = false;
    });
    try {
      final storage = widget.api.storage;
      if (await storage.read('voice.disclosure.v1') != 'accepted') {
        if (!mounted) return;
        final consent = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Text('استخدام الميكروفون'),
            content: const Text('يستخدم دفتر دين الميكروفون لتحويل كلامك إلى نص وإعداد الحركة. قد يستخدم نظام التعرف الصوتي خدمة عبر الإنترنت حسب إعدادات جهازك. لا يرسل دفتر دين تسجيل الصوت إلى خادمه. يمكنك رفض الإذن وإدخال الحركة يدوياً.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('ليس الآن')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('أوافق على استخدام الميكروفون')),
            ],
          ),
        );
        if (!mounted) return;
        if (consent != true) {
          endRecording(error: 'يمكنك كتابة الأمر بدلاً من التسجيل.');
          return;
        }
        await storage.write('voice.disclosure.v1', 'accepted');
      }
      if (!mounted) return;
      final ready = await speech.initialize();
      if (!mounted) return;
      if (!ready) {
        endRecording(
          error:
              'تحقّق من إذن الميكروفون وتفعيل التعرّف على الكلام في إعدادات الجهاز.',
        );
        return;
      }
      // Android recognition services may return an incomplete locale list.
      var locales = <LocaleName>[];
      try {
        locales = await speech.locales().timeout(const Duration(seconds: 2));
      } catch (_) {
        // Try an explicit Arabic locale even if discovery fails.
      }
      if (!mounted) return;
      final arabic = locales
          .map((locale) => locale.localeId.replaceAll('_', '-'))
          .where(
            (id) => RegExp(r'^ar(-|$)', caseSensitive: false).hasMatch(id),
          );
      final preferred = RegExp(r'^ar-(ps|jo)$', caseSensitive: false);
      final choices = {
        ...arabic.where(preferred.hasMatch),
        ...arabic,
        'ar-SA',
        'ar-JO',
        'ar-PS',
      }.toList();
      speech.statusListener = (value) {
        if (!mounted || !recording) return;
        if (value == SpeechToText.listeningStatus && !finishing) {
          recordingTimeout?.cancel();
          setState(() {
            starting = false;
            listening = true;
            text.clear();
          });
        } else if (value == SpeechToText.notListeningStatus && listening) {
          waitForResult();
        } else if (value == SpeechToText.doneStatus) {
          endRecording(
            error: text.text.trim().isEmpty
                ? 'لم أسمع أمرًا واضحًا. حاول مرة أخرى أو اكتب الأمر.'
                : null,
          );
        }
      };
      speech.errorListener = (error) {
        if (!mounted || !recording) return;
        if (error.errorMsg.startsWith('error_language')) {
          localeAttempt++;
          endRecording(
            error:
                'تعذّر تشغيل العربية بهذه اللهجة. أعد التسجيل لتجربة إعداد عربي آخر، أو فعّل العربية في خدمة التعرّف على الكلام.',
          );
        } else {
          endRecording(
            error: 'تعذّر التعرّف على الكلام. حاول مرة أخرى أو اكتب الأمر.',
          );
        }
      };
      recordingTimeout = Timer(const Duration(seconds: 8), () {
        endRecording(error: 'تعذّر بدء التسجيل. حاول مرة أخرى أو اكتب الأمر.');
        unawaited(speech.cancel());
      });
      await speech.listen(
        onResult: (result) {
          if (!mounted || !recording) return;
          final words = result.recognizedWords.trim();
          if (words.isEmpty) return;
          setState(() => text.text = words.characters.take(600).join());
          if (result.finalResult) endRecording();
        },
        listenOptions: SpeechListenOptions(
          localeId: choices[localeAttempt % choices.length],
          listenMode: ListenMode.dictation,
          partialResults: true,
          listenFor: const Duration(seconds: 30),
        ),
      );
    } catch (_) {
      endRecording(error: 'تعذّر بدء التسجيل. حاول مرة أخرى أو اكتب الأمر.');
    }
  }

  Future<(List<Json>, bool)> catalog(String path) async {
    final rows = <String, Json>{};
    var partial = false;
    try {
      // The same API/cache used by the existing account and product screens.
      for (var page = 1; page <= 30; page++) {
        final response = await widget.api.get(
          path,
          query: {
            'page': page,
            'size': 100,
            if (path != '/api/products') 'sort': 'name',
          },
        );
        final items = response['items'] as List? ?? [];
        for (final item in items) {
          if (item is Map && item['id'] != null) {
            rows['${item['id']}'] = Map<String, dynamic>.from(item);
          }
        }
        final total = response['total'];
        if (response['offlinePartial'] == true) partial = true;
        if (items.isEmpty ||
            (total is num ? rows.length >= total : items.length < 100)) {
          break;
        }
        if (page == 30) partial = true;
      }
    } catch (_) {
      partial = true;
    }
    return (rows.values.toList(), partial);
  }

  Future<void> analyze({bool applyAutomatically = false}) async {
    if (loading || recording || text.text.trim().isEmpty) return;
    final transcript = text.text.trim();
    final shop = widget.api.savedShopId;
    final user = widget.api.verifiedUserId;
    setState(() {
      loading = true;
      draft = null;
      accepted = false;
      status = null;
    });
    try {
      final lists = await Future.wait([
        catalog('/api/customers'),
        catalog('/api/suppliers'),
        if (widget.modern)
          catalog('/api/products')
        else
          Future.value((<Json>[], false)),
      ]);
      if (!mounted) return;
      if (shop != widget.api.savedShopId || user != widget.api.verifiedUserId) {
        setState(() => status = 'تغيّر الحساب. أغلق المساعد وافتحه من جديد.');
        return;
      }
      final result = parseVoiceCommand(
        transcript,
        customers: lists[0].$1,
        suppliers: lists[1].$1,
        products: lists[2].$1,
        fixedParty: widget.fixedParty,
        fixedKind: operation == 'auto' ? null : operation.split(':').last,
        contextualKind: widget.fixedKind,
        fixedSupplier:
            widget.fixedSupplier ??
            (operation == 'auto' ? null : operation.startsWith('supplier:')),
        modern: widget.modern,
      );
      if (result.intent == VoiceIntent.transaction && lists.any((l) => l.$2)) {
        result.warnings.add(
          'قد تكون بعض الحسابات أو الأصناف غير متوفرة محليًا. تحقق من الاختيارات.',
        );
      }
      if (applyAutomatically &&
          (result.warnings.isEmpty || result.totalCents != null) &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, result);
        return;
      }
      setState(() => draft = result);
    } catch (_) {
      if (mounted) {
        setState(
          () => status = 'تعذّر تحليل الأمر؛ عدّل النص أو أدخل الحركة يدويًا.',
        );
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  String label(VoiceDraft d) => d.kind == 'Payment'
      ? (d.supplier ? 'سداد مورد' : 'قبض دفعة زبون')
      : d.kind == 'Return'
      ? (d.supplier ? 'مرتجع مورد' : 'مرتجع زبون')
      : d.supplier
      ? 'فاتورة مورد'
      : 'تسجيل مشتريات (دين)';
  @override
  Widget build(BuildContext context) {
    if (starting || listening || finishing || loading) {
      final title = starting
          ? 'جارٍ تشغيل الميكروفون'
          : listening
          ? 'جارٍ التسجيل'
          : finishing
          ? 'جارٍ تحويل التسجيل إلى نص'
          : 'جارٍ تحليل الأمر';
      return AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (listening)
              Icon(Icons.mic, size: 48, color: context.deen.danger)
            else
              const LinearProgressIndicator(),
            const SizedBox(height: 12),
            Text(
              text.text.isNotEmpty
                  ? text.text
                  : 'مثال: سجّل ١٠ شيكل على محمد أحمد',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          if (listening)
            FilledButton.icon(
              onPressed: stopRecording,
              icon: const Icon(Icons.stop),
              label: const Text('إنهاء التسجيل'),
            ),
        ],
      );
    }
    final d = draft;
    return AlertDialog(
      title: const Text('المساعد الصوتي'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'احكي بطريقتك، أو اكتب الأمر. لن تُحفظ أي حركة قبل مراجعتها وتأكيدها.',
              ),
              const SizedBox(height: 12),
              Center(
                child: FilledButton.icon(
                  onPressed: startRecording,
                  icon: const Icon(Icons.mic_none),
                  label: const Text('إعادة التسجيل'),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('voice-command-text'),
                controller: text,
                enabled: !loading && !listening && !starting,
                maxLines: 4,
                minLines: 2,
                maxLength: 600,
                onChanged: (_) => invalidate(),
                decoration: const InputDecoration(
                  labelText: 'الأمر الصوتي',
                  hintText: 'يوسف أخذ نص كيلو جبنة ودفع خمسة شيكل',
                ),
              ),
              if (widget.fixedKind == null)
                DropdownButtonFormField<String>(
                  initialValue: operation,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'نوع الحركة'),
                  items: const [
                    DropdownMenuItem(
                      value: 'auto',
                      child: Text('تحديد تلقائي'),
                    ),
                    DropdownMenuItem(
                      value: 'customer:Debt',
                      child: Text('مشتريات زبون'),
                    ),
                    DropdownMenuItem(
                      value: 'customer:Payment',
                      child: Text('دفعة زبون'),
                    ),
                    DropdownMenuItem(
                      value: 'supplier:Purchase',
                      child: Text('فاتورة مورد'),
                    ),
                    DropdownMenuItem(
                      value: 'supplier:Payment',
                      child: Text('دفعة مورد'),
                    ),
                    DropdownMenuItem(
                      value: 'customer:Return',
                      child: Text('مرتجع زبون'),
                    ),
                    DropdownMenuItem(
                      value: 'supplier:Return',
                      child: Text('مرتجع مورد'),
                    ),
                  ],
                  onChanged: loading || listening || starting
                      ? null
                      : (value) {
                          setState(() {
                            operation = value ?? 'auto';
                            draft = null;
                            accepted = false;
                          });
                        },
                ),
              const SizedBox(height: 8),
              if (status != null)
                Text(status!, style: TextStyle(color: context.deen.danger)),
              OutlinedButton.icon(
                key: const Key('voice-analyze'),
                onPressed:
                    loading || listening || starting || text.text.trim().isEmpty
                    ? null
                    : () => analyze(applyAutomatically: true),
                icon: loading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_fix_high),
                label: Text(
                  loading ? 'جارٍ مطابقة الحسابات والأصناف' : 'تحليل الأمر',
                ),
              ),
              if (d != null) ...[
                const Divider(),
                Text(
                  label(d),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: context.deen.primary,
                  ),
                ),
                Text('الحساب: ${d.party?['name'] ?? 'يحتاج اختيارًا'}'),
                Text(
                  'المبلغ: ${d.totalCents == null ? 'غير محدد' : '${decimalMoney(d.totalCents!)} ₪'}',
                ),
                if (d.paidCents != null)
                  Text('الدفعة: ${decimalMoney(d.paidCents!)} ₪'),
                if (d.waiting) const Text('الحوالة بانتظار التأكيد'),
                for (final line in d.lines)
                  Text(
                    '${line.name} · ${quantityText(line.quantity)} ${line.unit} · ${decimalMoney(line.total)} ₪',
                  ),
                if (d.warnings.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'تحتاج مراجعة',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: context.deen.warm,
                    ),
                  ),
                  for (final warning in d.warnings)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('• $warning'),
                    ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: accepted,
                    onChanged: (v) => setState(() => accepted = v ?? false),
                    title: const Text(
                      'سأراجع وأكمل البيانات الناقصة في النموذج.',
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('voice-apply'),
          onPressed:
              d == null ||
                  loading ||
                  listening ||
                  (d.warnings.isNotEmpty && !accepted)
              ? null
              : () => Navigator.pop(context, d),
          child: const Text('تعبئة نموذج الحركة'),
        ),
      ],
    );
  }
}
