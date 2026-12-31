import '../ui/theme.dart';
import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/offline_catalog.dart';
import '../core/storage.dart';
import '../core/sync_plan.dart';
import 'auth.dart';
import 'catalog.dart';
import 'transaction.dart';
import '../core/format.dart';
import '../core/session.dart';
import '../ui/widgets.dart';

/// Local queue is not an accounting ledger. These items only affect server
/// balances when synchronization is confirmed by the backend.
class SyncCenterScreen extends StatefulWidget {
  const SyncCenterScreen({super.key});

  @override
  State<SyncCenterScreen> createState() => _SyncCenterScreenState();
}

class _SyncCenterScreenState extends State<SyncCenterScreen> {
  Future<List<Json>>? future;
  Session? _session;
  int _revision = -1;

  Future<List<Json>> load() async {
    final session = Scope.of(context);
    final api = session.api;
    final ledger = await api.currentOutbox();
    final catalog = await api.pendingCatalog();
    final ordered = SyncPlan.order(ledger, catalog);
    final held = <Json>[];
    final rows = <Json>[];
    for (final r in ordered) {
      final dependency = SyncPlan.dependency(r, held);
      if (r['kind'] == 'CatalogMutation' &&
          (r['lastError'] != null || dependency != null)) {
        held.add(r);
      }
      rows.add({
        ...r,
        'waitingFor': ?dependency,
        if (SyncPlan.hasReplacement(r, ledger)) 'replacing': true,
      });
    }
    return [
      ...rows,
      ...await api.pendingWorkerDeletes(),
      ...await api.pendingWorkerRenames(),
    ];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final session = Scope.of(context);
    if (session != _session) {
      _session?.removeListener(_onSessionChanged);
      _session = session;
      _revision = session.revision;
      session.addListener(_onSessionChanged);
    }
    future ??= load();
  }

  void _onSessionChanged() {
    final session = _session;
    if (!mounted || session == null) return;
    setState(() {
      if (_revision != session.revision) {
        _revision = session.revision;
        future = load();
      }
    });
  }

  @override
  void dispose() {
    _session?.removeListener(_onSessionChanged);
    super.dispose();
  }

  Future<void> retry(Json record) async {
    final session = Scope.of(context);
    try {
      await session.api.retryRejected(
        record['operationId'] as String,
        catalog: record['kind'] == 'CatalogMutation',
      );
      await session.updatePending();
      if (session.isOffline && !session.api.needsLogin && !session.syncing) {
        await session.synchronize();
      }
    } catch (e) {
      if (mounted) message(context, e);
    }
  }

  Future<void> correct(Json record) async {
    final session = Scope.of(context);
    final api = session.api;
    try {
      if (record['kind'] == 'CatalogMutation') {
        final row = OfflineCatalog.project(record, record['expected'] as Json?);
        await open(
          context,
          record['collection'] == '/api/products'
              ? ProductForm(existing: row)
              : PartyForm(
                  existing: row,
                  supplier: record['collection'] == '/api/suppliers',
                ),
        );
      } else {
        final shop = api.savedShopId, actor = api.verifiedUserId;
        final body = Json.from(record['body'] as Map);
        final ok = await confirm(
          context,
          'تصحيح حركة مرفوضة',
          'راجع كشف الحساب أولًا. هل تأكدت أن الحركة لم تُسجّل على الخادم وتريد تصحيحها؟',
        );
        if (!ok ||
            !mounted ||
            shop != api.savedShopId ||
            actor != api.verifiedUserId) {
          return;
        }
        final draft = PendingOperation(api.storage, shop, userId: actor);
        final existing = await draft.read();
        if (existing != null &&
            existing['operationId'] != record['operationId']) {
          throw ApiFailure('أكمل المسودة السابقة أو راجعها قبل التصحيح.');
        }
        final party = await api.get('/api/parties/${body['partyId']}');
        if (!mounted ||
            shop != api.savedShopId ||
            actor != api.verifiedUserId) {
          return;
        }
        await open(
          context,
          TransactionScreen(
            kind: body['kind'],
            party: party,
            rejectedRecord: record,
          ),
        );
      }
      if (mounted) {
        setState(() {
        future = load();
      });
      }
    } catch (e) {
      if (mounted) message(context, e);
    }
  }

  Future<void> synchronize() async {
    final session = Scope.of(context);
    final sent = await session.synchronize();
    if (!mounted) return;
    setState(() {
      future = load();
    });
    message(
      context,
      session.syncError ??
          (sent > 0
              ? 'تمت مزامنة $sent عملية'
              : session.pendingSync > 0
              ? 'توجد عمليات ما زالت بانتظار المزامنة'
              : 'لا توجد عمليات جديدة للمزامنة'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = Scope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('مركز المزامنة')),
      body: Width(
        child: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            const Heading('العمليات المحفوظة على الجهاز'),
            const Text(
              'تظهر الحركات المالية المعلقة في السجل المحلي فقط حتى تأكيد الخادم. طلبات حذف العاملين لا تصبح نافذة على الأجهزة الأخرى إلا بعد المزامنة.',
            ),
            FutureBuilder<int>(
              future: session.api.legacyPendingCount(),
              builder: (context, snapshot) => (snapshot.data ?? 0) > 0
                  ? Text(
                      'توجد ${snapshot.data} حركة من إصدار قديم بلا هوية مؤكدة. محفوظة دون إرسال؛ تواصل مع الدعم لمراجعتها.',
                      style: TextStyle(color: context.deen.danger),
                    )
                  : const SizedBox.shrink(),
            ),
            const SizedBox(height: 16),
            if (session.api.needsLogin) ...[
              const Text(Api.loginRequired),
              BusyButton(
                label: 'إعادة تسجيل الدخول',
                busy: session.syncing,
                onPressed: () => open(context, const LoginScreen(resume: true)),
              ),
            ] else
              BusyButton(
                label: session.syncing ? 'تجري المزامنة' : 'مزامنة الآن',
                icon: Icons.sync,
                busy: session.syncing,
                onPressed: synchronize,
              ),
            const SizedBox(height: 16),
            if (session.syncError != null)
              Surface(child: Text('آخر محاولة: ${session.syncError}')),
            FutureBuilder<List<Json>>(
              future: future,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Empty(
                    'تعذّر قراءة الحركات المحلية',
                    '${snapshot.error}',
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final records = snapshot.data!;
                if (records.isEmpty) {
                  return const Empty(
                    'كل العمليات متزامنة',
                    'لا توجد عمليات محفوظة على الجهاز بانتظار الإرسال.',
                    icon: Icons.cloud_done_outlined,
                  );
                }
                final times =
                    records
                        .map((r) => DateTime.tryParse('${r['savedAt']}'))
                        .whereType<DateTime>()
                        .toList()
                      ..sort();
                final rejected = records
                    .where(
                      (r) =>
                          r['replacing'] != true &&
                          (r['blocked'] == true ||
                              (r['kind'] == 'CatalogMutation' &&
                                  r['lastError'] != null)),
                    )
                    .length;
                final waiting = records
                    .where((r) => r['waitingFor'] != null)
                    .length;
                return Column(
                  children: [
                    Surface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'طلبات مرفوضة $rejected · بانتظار تصحيح سجل مرتبط $waiting',
                          ),
                          if (times.isNotEmpty)
                            Text(
                              'أقدم طلب محفوظ ${dateTimeStamp(times.first)}',
                            ),
                        ],
                      ),
                    ),
                    for (final record in records)
                      if (record['kind'] == 'CatalogMutation')
                        Surface(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'بيانات المحل: ${record['method']} — ${record['collection']}',
                              ),
                              Text(
                                '${(record['body'] as Map)['name'] ?? record['entityId']}',
                              ),
                              Text('تاريخ التسجيل: ${day(record['savedAt'])}'),
                              Text(
                                record['waitingFor'] != null
                                    ? 'بانتظار تصحيح ${record['waitingFor']}'
                                    : record['lastError'] == null
                                    ? 'بانتظار المزامنة'
                                    : 'تحتاج مراجعة: ${record['lastError']}',
                              ),
                              if (record['lastError'] != null) ...[
                                const Text(
                                  'العملية محفوظة على الجهاز. لا تحذف التطبيق.',
                                ),
                                if ([
                                      'POST',
                                      'PUT',
                                    ].contains(record['method']) &&
                                    [
                                      '/api/products',
                                      '/api/customers',
                                      '/api/suppliers',
                                    ].contains(record['collection']))
                                  TextButton(
                                    onPressed: session.syncing
                                        ? null
                                        : () => correct(record),
                                    child: const Text(
                                      'تصحيح السجل مع الاحتفاظ بروابطه',
                                    ),
                                  ),
                                TextButton(
                                  onPressed: session.syncing
                                      ? null
                                      : () => retry(record),
                                  child: const Text('إعادة إرسال الطلب نفسه'),
                                ),
                                TextButton(
                                  onPressed: session.syncing
                                      ? null
                                      : () async {
                                          final sure = await confirm(
                                            context,
                                            'إلغاء الطلب المرفوض',
                                            'لن يتم إرسال هذا التعديل المحلي. هل تريد الإلغاء؟',
                                          );
                                          if (!sure || !context.mounted) return;
                                          try {
                                            await session.api
                                                .discardRejectedCatalog(
                                                  '${record['operationId']}',
                                                );
                                            await session.updatePending();
                                          } catch (e) {
                                            if (context.mounted) {
                                              message(context, e);
                                            }
                                          }
                                        },
                                  child: const Text('إلغاء الطلب المرفوض'),
                                ),
                              ],
                            ],
                          ),
                        )
                      else if (record['kind'] == 'WorkerRename')
                        Surface(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'تعديل اسم عامل: ${record['workerName'] ?? ''}',
                              ),
                              Text(
                                record['lastError'] == null
                                    ? 'بانتظار المزامنة'
                                    : '${record['lastError']}',
                              ),
                              if (record['lastError'] != null)
                                TextButton(
                                  onPressed: session.syncing
                                      ? null
                                      : () async {
                                          final sure = await confirm(
                                            context,
                                            'إلغاء التعديل المحلي',
                                            'سيبقى اسم العامل الموجود على الخادم. هل تريد الإلغاء؟',
                                          );
                                          if (!sure || !context.mounted) return;
                                          try {
                                            await session.api
                                                .discardWorkerRename(
                                                  '${record['workerId']}',
                                                );
                                            await session.updatePending();
                                          } catch (e) {
                                            if (context.mounted) {
                                              message(context, '$e');
                                            }
                                          }
                                        },
                                  child: const Text('إلغاء التعديل المحلي'),
                                ),
                            ],
                          ),
                        )
                      else if (record['kind'] == 'WorkerDelete')
                        Surface(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'حذف عامل: ${record['workerName'] ?? ''}',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text('تاريخ التسجيل: ${day(record['savedAt'])}'),
                              const Text('الحالة: بانتظار تأكيد الخادم'),
                              if (record['lastError'] != null)
                                Text(
                                  '${record['lastError']}',
                                  style: TextStyle(color: context.deen.danger),
                                ),
                            ],
                          ),
                        )
                      else
                        Surface(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                kinds[(record['body'] as Map)['kind']] ??
                                    'حركة مالية',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              amount((record['body'] as Map)['amount']),
                              Text('تاريخ التسجيل: ${day(record['savedAt'])}'),
                              if (record['replacing'] == true)
                                const Text(
                                  'بانتظار اعتماد التصحيح. لن تُرسل هذه النسخة مجددًا.',
                                )
                              else if (record['blocked'] == true) ...[
                                Text(
                                  'الحالة: تحتاج مراجعة — الخادم رفض الحركة',
                                  style: TextStyle(color: context.deen.danger),
                                ),
                                if (record['lastError'] != null)
                                  Text('${record['lastError']}'),
                                TextButton(
                                  onPressed: session.syncing
                                      ? null
                                      : () => correct(record),
                                  child: const Text('تصحيح الحركة'),
                                ),
                                TextButton(
                                  onPressed: session.syncing
                                      ? null
                                      : () => retry(record),
                                  child: const Text('إعادة إرسال الحركة نفسها'),
                                ),
                                TextButton.icon(
                                  icon: const Icon(Icons.delete_outline),
                                  label: const Text('حذف الحركة بعد التحقق'),
                                  onPressed: session.syncing
                                      ? null
                                      : () async {
                                          final sure = await confirm(
                                            context,
                                            'حذف حركة مرفوضة',
                                            'تحقق من كشف الحساب أولاً. هل تريد حذف السجل المحلي للحركة المرفوضة؟',
                                          );
                                          if (!sure || !context.mounted) return;
                                          final session = Scope.of(context);
                                          final api = session.api;
                                          await api.offlineVault
                                              .removeTransaction(
                                                api.savedShopId,
                                                '${record['operationId']}',
                                              );
                                          await session.updatePending();
                                          if (mounted) {
                                            setState(() {
                                              future = load();
                                            });
                                          }
                                        },
                                ),
                              ] else if (record['waitingFor'] != null)
                                Text(
                                  'بانتظار تصحيح ${record['waitingFor']} قبل إرسال الحركة.',
                                )
                              else
                                const Text('الحالة: بانتظار تأكيد الخادم'),
                            ],
                          ),
                        ),
                  ],
                );
              },
            ),
            const Text(
              'تُحفظ الحركات على الجهاز عند انقطاع الإنترنت. تعود المزامنة تلقائياً عند رجوع الاتصال، وعند فتح التطبيق أو رجوعه للواجهة، مع إعادة محاولة دورية أثناء الاستخدام. ويمكنك الضغط على «مزامنة الآن».',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
