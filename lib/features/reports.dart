import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/collection_accounts.dart';
import '../core/format.dart';
import '../core/session.dart';
import '../services/receipts.dart';
import '../services/export.dart';
import '../services/report_export_guard.dart';
import '../ui/theme.dart';
import '../ui/design.dart';
import 'catalog.dart';
import '../core/ledger.dart';
import '../core/report_kinds.dart';
import '../core/report_share_summary.dart';
import '../ui/widgets.dart';

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});
  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  late DateTimeRange range;
  Future<Json>? future;
  String selection = 'هذا الشهر';

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    range = DateTimeRange(start: DateTime(now.year, now.month, 1), end: now);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    future ??= load();
  }

  Future<Json> load() async {
    final api = Scope.of(context).api;
    final q = period(range.start, range.end);
    final r = await Future.wait([
      api.get('/api/reports/summary', query: q),
      api.get('/api/reports/cashflow', query: q),
      api.get('/api/reports/purchases', query: q),
    ]);
    return {'summary': r[0], 'cash': r[1], 'purchases': r[2]};
  }

  void selectPeriod(String value) {
    final now = DateTime.now();
    DateTimeRange next;
    if (value == 'آخر 7 أيام') {
      next = DateTimeRange(
        start: DateTime(
          now.year,
          now.month,
          now.day,
        ).subtract(const Duration(days: 6)),
        end: now,
      );
    } else if (value == 'الشهر الماضي') {
      final first = DateTime(now.year, now.month - 1, 1);
      next = DateTimeRange(start: first, end: DateTime(now.year, now.month, 0));
    } else {
      next = DateTimeRange(start: DateTime(now.year, now.month, 1), end: now);
    }
    setState(() {
      selection = value;
      range = next;
      future = load();
    });
  }

  Widget explanation(String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 5),
    child: Text(
      '$label: $value',
      style: TextStyle(color: context.deen.muted, fontSize: 12),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final session = Scope.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('تقارير المحل'),
        actions: [
          IconButton(
            tooltip: 'طباعة التقرير',
            onPressed: () async {
              if (!await ReportExportGuard.confirmServerOnly(
                context,
                session,
              )) {
                return;
              }
              if (!context.mounted) return;
              try {
                final local = session.isOffline;
                final data = await load();
                if (!context.mounted) return;
                if (!local && session.isOffline) {
                  message(
                    context,
                    'انقطع الاتصال بالخادم. أعد المحاولة لتصدير نسخة محلية.',
                  );
                  return;
                }
                await Exports.report(
                  session.shopName,
                  data,
                  range,
                  pendingLocal: session.pendingFinancialSync,
                  offlineCopy: local,
                  collectionAccounts: collectionAccountsFromSettings(
                    session.settings,
                  ),
                );
              } catch (e) {
                if (context.mounted) message(context, e);
              }
            },
            icon: const Icon(Icons.print_outlined),
          ),
        ],
      ),
      body: Width(
        child: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            const Heading('ملخص حركة المحل'),
            Text(
              'اختَر الفترة التي تريد مراجعتها. الذمم بالأسفل هي الأرصدة الحالية، وليست فقط حركات الفترة.',
              style: TextStyle(color: context.deen.muted),
            ),
            if (collectionAccountsFromSettings(
              session.settings,
            ).isNotEmpty) ...[
              const SizedBox(height: 12),
              Surface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'معلومات التحويل إلى المحل',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 5),
                    for (final item in collectionAccountsFromSettings(
                      session.settings,
                    ))
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Text(
                          '${item.destination} · ${item.accountHolder} · ${item.accountNumber}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              children: [
                for (final label in ['هذا الشهر', 'آخر 7 أيام', 'الشهر الماضي'])
                  ChoiceChip(
                    label: Text(label),
                    selected: selection == label,
                    onSelected: (_) => selectPeriod(label),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () async {
                final next = await showDateRangePicker(
                  context: context,
                  firstDate: DateTime(2000),
                  lastDate: DateTime.now(),
                  initialDateRange: range,
                );
                if (next != null) {
                  setState(() {
                    range = next;
                    selection = 'فترة مخصصة';
                    future = load();
                  });
                }
              },
              icon: const Icon(Icons.date_range),
              label: Text('${day(range.start)} — ${day(range.end)}'),
            ),
            if (session.pendingFinancialSync > 0 || session.isOffline)
              Surface(
                color: context.deen.peach,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'تنبيه بخصوص الأرقام',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    Text(
                      session.isOffline
                          ? 'هذه أرقام آخر نسخة تم تنزيلها من الخادم، وقد لا تطابق الوضع الحالي.'
                          : 'هناك ${session.pendingFinancialSync} حركة على الجهاز لم تُسجّل على الخادم بعد.',
                    ),
                    Text(
                      session.isOffline
                          ? 'يمكن تصدير نسخة محلية غير مكتملة؛ اتصل بالخادم للحصول على تقرير معتمد.'
                          : 'يمكنك طباعة بيانات الخادم المتزامنة فقط؛ الحركات الموجودة على الجهاز بانتظار المزامنة لن تُدرج في التقرير.',
                    ),
                  ],
                ),
              ),
            FutureBuilder<Json>(
              future: future,
              builder: (context, s) {
                if (s.hasError) {
                  return Empty(
                    'التقرير غير متاح',
                    '${s.error}',
                    action: OutlinedButton(
                      onPressed: () => setState(() {
                        future = load();
                      }),
                      child: const Text('إعادة المحاولة'),
                    ),
                  );
                }
                if (!s.hasData) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(32),
                      child: CircularProgressIndicator(),
                    ),
                  );
                }
                final summary = Map<String, dynamic>.from(
                  s.data!['summary'] as Map,
                );
                final cash = Map<String, dynamic>.from(s.data!['cash'] as Map);
                return Column(
                  children: [
                    Surface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Heading('1. المقبوضات والمدفوعات'),
                          Row(
                            children: [
                              Expanded(
                                child: metric(
                                  'قبضنا من الزبائن',
                                  summary['received'],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: metric(
                                  'دفعنا للموردين',
                                  summary['paid'],
                                  color: context.deen.warm,
                                ),
                              ),
                            ],
                          ),
                          explanation(
                            'ماذا يشمل؟',
                            'دفعات الزبائن والموردين خلال الفترة، نقداً وبالتحويلات المؤكدة.',
                          ),
                        ],
                      ),
                    ),
                    Surface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Heading('2. حركة النقد في الصندوق'),
                          Row(
                            children: [
                              Expanded(
                                child: metric(
                                  'نقد دخل',
                                  cash['customerCashIn'],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: metric(
                                  'نقد خرج',
                                  cash['supplierCashOut'],
                                  color: context.deen.warm,
                                ),
                              ),
                            ],
                          ),
                          const Divider(height: 26),
                          metric('صافي حركة النقد', cash['netCash']),
                          explanation(
                            'مهم',
                            'هذا الفرق بين النقد الداخل والخارج خلال الفترة؛ ليس ربح المحل ولا الرصيد البنكي.',
                          ),
                        ],
                      ),
                    ),
                    Surface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Heading('3. الديون الحالية'),
                          Row(
                            children: [
                              Expanded(
                                child: metric(
                                  'الزبائن مدينون لنا',
                                  summary['receivables'],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: metric(
                                  'نحن مدينون للموردين',
                                  summary['payables'],
                                  color: context.deen.warm,
                                ),
                              ),
                            ],
                          ),
                          explanation(
                            'انتبه',
                            'هذه الأرصدة حتى الآن، مهما كانت الفترة المحددة فوق.',
                          ),
                        ],
                      ),
                    ),
                    Surface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Heading('4. تفاصيل المشتريات ومن استلمها'),
                          ...((s.data!['purchases']['items'] as List).take(40).map((
                            row,
                          ) {
                            final e = row['entry'] as Map;
                            final lines = (e['items'] as List? ?? []);
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                '${row['partyName']} · ${money(e['amount'])}',
                                style: appText(12, weight: FontWeight.w800),
                              ),
                              subtitle: Text(
                                [
                                  dateTimeStamp(e['occurredAt']),
                                  if ('${e['counterpartyName'] ?? ''}'
                                      .trim()
                                      .isNotEmpty)
                                    'اللي إجا اشترى: ${e['counterpartyName']}',
                                  if (lines.isNotEmpty)
                                    'الأصناف: ${lines.map((x) => '${x['name']} × ${x['quantity']} ${x['unit']}').join('، ')}',
                                  if ('${e['note'] ?? ''}'.trim().isNotEmpty)
                                    '${e['note']}',
                                ].join(' · '),
                              ),
                            );
                          })),
                          if ((s.data!['purchases']['items'] as List).length >
                              40)
                            const Text(
                              'باقي الحركات موجودة في نسخة التقرير المطبوعة.',
                            ),
                          if (s.data!['purchases']['truncated'] == true)
                            const Text(
                              'تنبيه: التقرير تجاوز 5000 حركة؛ ضيّق الفترة لضمان عرض جميع التفاصيل.',
                            ),
                        ],
                      ),
                    ),
                    const Surface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Heading('شو التقرير ما بيحسب؟'),
                          Text(
                            'هذا تقرير ذمم وحركة قبض ودفع؛ لا يحسب أرباح المبيعات أو تكلفة البضاعة أو المصاريف التشغيلية.',
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
            OutlinedButton.icon(
              onPressed: () => open(context, const HistoryScreen()),
              icon: const Icon(Icons.receipt_long_outlined),
              label: const Text('عرض الحركات بالتفصيل'),
            ),
          ],
        ),
      ),
    );
  }
}

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, this.suppliers = false});
  final bool suppliers;
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<Json> rows = [];
  final names = <String, String>{};
  DateTimeRange? range;
  String? kind, error;
  late String? partyKind = widget.suppliers ? 'Supplier' : 'Customer';
  Json? selectedParty;
  String periodLabel = 'كل الفترات';
  bool pendingOnly = false;
  Json? overview;
  int page = 0, total = 0, generation = 0;
  bool busy = true, printing = false;
  Json get query => {
    if (range != null) ...period(range!.start, range!.end),
    if (kind != null) 'kind': kind,
    if (partyKind != null) 'partyKind': partyKind,
    // Report rows show only confirmed movements unless the merchant asks
    // specifically for transfers waiting for confirmation.
    'pending': pendingOnly,
  };
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => load());
  }

  Future<void> load({bool more = false}) async {
    final request = ++generation;
    setState(() {
      busy = true;
      error = null;
      if (!more) {
        rows = [];
        page = 0;
      }
    });
    try {
      final api = Scope.of(context).api;
      final data = selectedParty == null
          ? await api.get(
              '/api/transactions',
              query: {
                ...query,
                'includeVoided': true,
                'page': page + 1,
                'size': 30,
              },
            )
          : await accountHistory(selectedParty!, query);
      final entries = (data['items'] as List)
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      await Future.wait(
        entries
            .map((e) => e['partyId'] as String)
            .toSet()
            .where((id) => !names.containsKey(id))
            .map((id) async {
              final p = await api.get('/api/parties/$id');
              names[id] = '${p['name']}';
            }),
      );
      if (mounted && generation == request) {
        setState(() {
          rows = [...rows, ...entries];
          page++;
          total = data['total'];
          overview = data['overview'] == null
              ? historyTotals(rows, supplier: partyKind == 'Supplier')
              : Map<String, dynamic>.from(data['overview']);
        });
      }
    } catch (e) {
      if (mounted && generation == request) setState(() => error = '$e');
    } finally {
      if (mounted && generation == request) setState(() => busy = false);
    }
  }

  Future<Json> accountHistory(Json party, Json params) async {
    final data = await Scope.of(context).api.get(
      '/api/parties/${party['id']}/statement',
      query: {
        if (params['from'] != null) 'from': params['from'],
        if (params['to'] != null) 'to': params['to'],
      },
    );
    final entries = (data['entries'] as List)
        .map((e) => Map<String, dynamic>.from(e))
        .where(
          (e) =>
              (params['kind'] == null || e['kind'] == params['kind']) &&
              (params['pending'] == null ||
                  (e['pendingConfirmation'] == true) == params['pending']),
        )
        .toList()
        .reversed
        .toList();
    return {
      'items': entries,
      'total': entries.length,
      'overview': historyTotals(entries, supplier: party['kind'] == 'Supplier'),
    };
  }

  Future<void> printAll({bool csv = false}) async {
    final session = Scope.of(context);
    if (!await ReportExportGuard.confirmServerOnly(context, session)) return;
    if (!mounted || printing || busy || error != null) return;
    final pendingLocal = session.pendingFinancialSync;
    final local = session.isOffline;
    final params = query;
    final exportParty = selectedParty;
    final selectedRange = range;
    final selectedKind = kind;
    final selectedLabel = [
      if (exportParty != null) '${exportParty['name']}',
      if (partyKind == 'Customer') 'حركات الزبائن',
      if (partyKind == 'Supplier') 'حركات الموردين',
      if (pendingOnly) 'الحوالات بانتظار التأكيد فقط',
      reportKindLabel(partyKind, kind),
    ].join(' · ');
    setState(() => printing = true);
    try {
      final entries = <Json>[];
      var p = 1;
      var fetched = 0;
      while (true) {
        final response = exportParty == null
            ? await session.api.get(
                '/api/transactions',
                query: {...params, 'page': p++, 'size': 100},
              )
            : await accountHistory(exportParty, params);
        if (!local && session.isOffline) {
          throw StateError(
            'انقطع الاتصال بالخادم أثناء تجهيز التقرير. أعد المحاولة عند عودة الاتصال.',
          );
        }
        fetched += (response['items'] as List).length;
        entries.addAll(
          (response['items'] as List)
              .map((e) => Map<String, dynamic>.from(e))
              .where(isRecordedEntry),
        );
        if (fetched >= (response['total'] as int) ||
            (response['items'] as List).isEmpty) {
          break;
        }
      }
      final printNames = <String, String>{...names};
      if (exportParty != null) {
        printNames['${exportParty['id']}'] = '${exportParty['name']}';
      }
      for (final id in entries.map((e) => e['partyId'] as String).toSet()) {
        if (printNames.containsKey(id)) continue;
        try {
          final party = await session.api.get('/api/parties/$id');
          if (!local && session.isOffline) {
            throw StateError('انقطع الاتصال بالخادم قبل إكمال أسماء الحسابات.');
          }
          printNames[id] = '${party['name']}';
        } on ApiFailure catch (e) {
          if (!local && (session.isOffline || e.status != 404)) rethrow;
          printNames[id] = 'حساب سابق';
        }
      }
      if (!mounted) return;
      if (csv) {
        await Exports.historyCsv(
          context,
          entries,
          printNames,
          pendingLocal: pendingLocal,
          offlineCopy: local,
          customerReport: partyKind == 'Customer',
          collectionAccounts: collectionAccountsFromSettings(session.settings),
        );
      } else {
        await Exports.history(
          session.shopName,
          entries,
          printNames,
          selectedRange,
          selectedKind,
          selectionLabel: selectedLabel,
          pendingLocal: pendingLocal,
          offlineCopy: local,
          customerReport: partyKind == 'Customer',
          collectionAccounts: collectionAccountsFromSettings(session.settings),
        );
      }
    } catch (e) {
      if (mounted) message(context, e);
    } finally {
      if (mounted) setState(() => printing = false);
    }
  }

  Future<void> shareSummary() async {
    final session = Scope.of(context);
    if (!await ReportExportGuard.confirmServerOnly(context, session)) return;
    if (!mounted || printing || busy || error != null || overview == null) {
      return;
    }
    final local = session.isOffline;
    setState(() => printing = true);
    try {
      // The report list deliberately includes voided entries for audit, so
      // calculate the share totals from active entries rather than trusting
      // the server overview for a query that includes them.
      Json shareOverview;
      if (selectedParty != null) {
        final response = await accountHistory(selectedParty!, query);
        shareOverview = historyTotals(
          (response['items'] as List)
              .whereType<Map>()
              .where(isRecordedEntry)
              .map((e) => Map<String, dynamic>.from(e))
              .toList(),
          supplier: partyKind == 'Supplier',
        );
      } else {
        final entries = <Json>[];
        var pageNumber = 1;
        var fetched = 0;
        var totalEntries = 0;
        while (true) {
          final response = await session.api.get(
            '/api/transactions',
            query: {
              ...query,
              'includeVoided': true,
              'page': pageNumber++,
              'size': 100,
            },
          );
          final pageEntries = (response['items'] as List)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();
          fetched += pageEntries.length;
          totalEntries = (response['total'] as num? ?? fetched).toInt();
          entries.addAll(pageEntries.where(isRecordedEntry));
          if (fetched >= totalEntries || pageEntries.isEmpty) break;
        }
        shareOverview = historyTotals(
          entries,
          supplier: partyKind == 'Supplier',
        );
      }
      if (!mounted) return;
      if (!local && session.isOffline) {
        message(context, 'انقطع الاتصال. أعد المحاولة قبل مشاركة الملخص.');
        return;
      }
      // The filtered movement totals describe the selected period, but the
      // party balance is always fetched fresh and describes today's balance.
      num? currentBalance;
      num? groupOutstanding;
      if (local || session.pendingFinancialSync > 0) {
        // Cached/projected current balances are not authoritative.
      } else if (selectedParty != null) {
        final card = await session.api.get(
          '/api/parties/${selectedParty!['id']}',
        );
        currentBalance = (card['confirmedBalance'] ?? card['balance']) as num?;
        if (currentBalance == null) {
          throw StateError('تعذر قراءة الرصيد الحالي للحساب. أعد المحاولة.');
        }
      } else {
        final endpoint = partyKind == 'Supplier'
            ? '/api/suppliers/overview'
            : '/api/customers/overview';
        final accounts = await session.api.get(endpoint);
        groupOutstanding = accounts['outstanding'] as num?;
      }
      if (!mounted) return;
      if (!mounted) return;
      if (!local && session.isOffline) {
        message(context, 'انقطع الاتصال. أعد المحاولة قبل مشاركة الملخص.');
        return;
      }
      final draft = buildReportShareSummary(
        shopName: session.shopName,
        partyKind: partyKind ?? 'Customer',
        periodLabel: Exports.rangeLabel(range),
        partyName: selectedParty?['name']?.toString(),
        kind: kind,
        overview: shareOverview,
        currentBalance: currentBalance,
        groupOutstanding: groupOutstanding,
        pendingOnly: pendingOnly,
        pendingLocal: session.pendingFinancialSync,
        collectionAccounts: collectionAccountsFromSettings(session.settings),
      );
      await Receipts.draft(
        context,
        local
            ? 'نسخة محلية غير مكتملة — قد تكون البيانات قديمة\n$draft'
            : draft,
        '',
      );
    } catch (e) {
      if (mounted) message(context, e);
    } finally {
      if (mounted) setState(() => printing = false);
    }
  }

  Future<void> selectPeriod(String value) async {
    if (printing) return;
    final now = DateTime.now();
    DateTimeRange? next;
    if (value == 'مخصص') {
      next = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2000),
        lastDate: now,
        initialDateRange: range,
      );
      if (next == null || !mounted) return;
    } else if (value == 'هذا الشهر') {
      next = DateTimeRange(start: DateTime(now.year, now.month, 1), end: now);
    } else if (value == 'الشهر الماضي') {
      next = DateTimeRange(
        start: DateTime(now.year, now.month - 1, 1),
        end: DateTime(now.year, now.month, 0),
      );
    } else if (value == 'آخر 7 أيام') {
      next = DateTimeRange(
        start: DateTime(
          now.year,
          now.month,
          now.day,
        ).subtract(const Duration(days: 6)),
        end: now,
      );
    }
    setState(() {
      range = next;
      periodLabel = value;
    });
    load();
  }

  Future<void> chooseAccount() async {
    final result = await open<Json>(
      context,
      CatalogScreen(
        mode: partyKind == 'Supplier' ? 'suppliers' : 'customers',
        picker: true,
      ),
    );
    if (result != null && mounted) {
      setState(() => selectedParty = result);
      load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = Scope.of(context);
    final canExport = ReportExportGuard.available(
      loading: busy,
      exporting: printing,
      error: error,
    );
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'رجوع',
          onPressed: () => Navigator.maybePop(context),
          icon: const BackButtonIcon(),
        ),
        title: Text(
          'تقرير حركات الزبائن والموردين',
          style: appText(14, weight: FontWeight.w900),
        ),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: Tooltip(
              message: 'طباعة السجل كاملاً',
              child: DesignButton(
                printing ? 'جاري…' : 'طباعة',
                icon: Icons.print_outlined,
                height: 34,
                background: context.deen.solid,
                foreground: Colors.white,
                onTap: canExport ? () => printAll() : null,
              ),
            ),
          ),
        ],
      ),
      body: Width(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (session.ledgerV2) ...[
              Segments<String>(
                items: const {'Customer': 'الزبائن', 'Supplier': 'الموردون'},
                selected: partyKind ?? 'Customer',
                onSelected: (v) {
                  if (printing) return;
                  setState(() {
                    partyKind = v;
                    kind = null;
                    selectedParty = null;
                    pendingOnly = false;
                  });
                  load();
                },
              ),
              const SizedBox(height: 16),
            ],
            Surface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'الفترة الزمنية',
                    style: appText(12, weight: FontWeight.w800),
                  ),
                  const SizedBox(height: 10),
                  DesignChips<String>(
                    items: const {
                      'الشهر الماضي': 'الشهر الماضي',
                      'هذا الشهر': 'هذا الشهر',
                      'آخر 7 أيام': 'آخر 7 أيام',
                      'مخصص': 'مخصص',
                      'كل الفترات': 'الكل',
                    },
                    selected: periodLabel,
                    onSelected: selectPeriod,
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      for (final start in [true, false]) ...[
                        if (!start) const SizedBox(width: 10),
                        Expanded(
                          child: InkWell(
                            onTap: printing ? null : () => selectPeriod('مخصص'),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: context.deen.page,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    start ? 'من تاريخ' : 'إلى تاريخ',
                                    style: appText(
                                      10,
                                      color: context.deen.muted,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    range == null
                                        ? 'كل الفترات'
                                        : day(
                                            start ? range!.start : range!.end,
                                          ),
                                    style: appText(11, weight: FontWeight.w800),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'الحساب',
                              style: appText(10, color: context.deen.secondary),
                            ),
                            const SizedBox(height: 6),
                            DesignButton(
                              selectedParty?['name'] ??
                                  (partyKind == 'Supplier'
                                      ? 'كل الموردين ⌄'
                                      : partyKind == 'Customer'
                                      ? 'كل الزبائن ⌄'
                                      : 'اختر زبوناً ⌄'),
                              height: 46,
                              background: context.deen.page,
                              onTap: printing ? null : chooseAccount,
                            ),
                            if (selectedParty != null)
                              TextButton(
                                onPressed: () {
                                  setState(() => selectedParty = null);
                                  load();
                                },
                                child: const Text('إلغاء اختيار الحساب'),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'نوع الحركة',
                              style: appText(10, color: context.deen.secondary),
                            ),
                            const SizedBox(height: 6),
                            DropdownButtonFormField<String>(
                              key: ValueKey(kind),
                              initialValue: kind ?? 'all',
                              isExpanded: true,
                              style: appText(11, weight: FontWeight.w800),
                              decoration: InputDecoration(
                                fillColor: context.deen.page,
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                              ),
                              items: [
                                for (final e in reportKindsFor(
                                  partyKind,
                                ).entries)
                                  DropdownMenuItem(
                                    value: e.key,
                                    child: Text(
                                      e.value,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: printing
                                  ? null
                                  : (v) {
                                      setState(() {
                                        kind = v == 'all' ? null : v;
                                        pendingOnly = false;
                                      });
                                      load();
                                    },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (session.ledgerV2 &&
                      partyKind == 'Customer' &&
                      (kind == null || kind == 'Payment'))
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                      title: Text(
                        'الحوالات بانتظار التأكيد فقط',
                        style: appText(11),
                      ),
                      value: pendingOnly,
                      onChanged: printing
                          ? null
                          : (v) {
                              setState(() => pendingOnly = v!);
                              load();
                            },
                    ),
                ],
              ),
            ),
            if (overview != null && !busy && error == null) ...[
              Row(
                children: [
                  for (final stat in [
                    (
                      partyKind == 'Supplier' ? 'الفواتير' : 'المشتريات',
                      'invoices',
                      context.deen.primary,
                    ),
                    (
                      partyKind == 'Supplier'
                          ? 'مدفوع للموردين'
                          : 'المدفوعات المؤكدة',
                      partyKind == 'Supplier' ? 'paid' : 'received',
                      context.deen.success,
                    ),
                    ('المرتجعات', 'returns', context.deen.warm),
                  ]) ...[
                    if (stat.$2 != 'invoices') const SizedBox(width: 8),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: context.deen.surface,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Column(
                          children: [
                            Text(
                              stat.$1,
                              textAlign: TextAlign.center,
                              style: appText(10, color: context.deen.secondary),
                            ),
                            const SizedBox(height: 8),
                            FittedBox(
                              child: amount(
                                overview![stat.$2],
                                size: 19,
                                color: stat.$3,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              Text(
                pendingOnly
                    ? 'الحوالات المعلقة: ${overview!['pendingCount'] ?? 0} · لم تُحتسب ضمن المدفوعات المؤكدة'
                    : 'المدفوعات المعروضة مؤكدة، ولا تشمل الحوالات المعلقة',
                style: appText(10, color: context.deen.secondary),
              ),
              const SizedBox(height: 14),
            ],
            if (session.isOffline || session.pendingFinancialSync > 0)
              Surface(
                color: context.deen.peach,
                child: Text(
                  session.isOffline
                      ? 'التصدير المحلي قد يكون ناقصاً؛ اتصل بالخادم للحصول على نسخة معتمدة.'
                      : ReportExportGuard.pendingNotice(
                          session.pendingFinancialSync,
                        ),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: DesignButton(
                    'تصدير Excel / CSV',
                    icon: Icons.file_download_outlined,
                    onTap: canExport ? () => printAll(csv: true) : null,
                    background: context.deen.surface,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DesignButton(
                    'مشاركة الملخص',
                    icon: Icons.share_outlined,
                    background: context.deen.mint,
                    foreground: context.deen.success,
                    onTap: canExport && overview != null ? shareSummary : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Heading(
              'الحركات ($total)',
              action: PopupMenuButton<String>(
                tooltip: 'خيارات التقرير',
                onSelected: (v) {
                  if (v == 'report') {
                    open(context, const ReportsScreen());
                  } else {
                    setState(() {
                      // The report is always scoped to the selected account type.
                      kind = null;
                      selectedParty = null;
                      pendingOnly = false;
                    });
                    load();
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'all', child: Text('إلغاء الفلاتر')),
                  PopupMenuItem(
                    value: 'report',
                    child: Text('تقرير النقد والذمم'),
                  ),
                ],
              ),
            ),
            if (error != null)
              Empty(
                'تعذّر تحميل السجل',
                error!,
                action: OutlinedButton(
                  onPressed: load,
                  child: const Text('إعادة المحاولة'),
                ),
              ),
            if (rows.isEmpty && !busy && error == null)
              const Empty(
                'لا توجد حركات',
                'لا توجد حركات ضمن الفترة المختارة.',
              ),
            ...rows.map(
              (e) => Surface(
                child: entryTile(
                  e,
                  name: names[e['partyId']],
                  onConfirm: () async {
                    if (await Receipts.confirmTransfer(context, e) && mounted) {
                      load();
                    }
                  },
                ),
              ),
            ),
            if (busy) const Center(child: CircularProgressIndicator()),
            if (!busy && rows.length < total)
              OutlinedButton(
                onPressed: () => load(more: true),
                child: const Text('عرض المزيد'),
              ),
          ],
        ),
      ),
    );
  }
}
