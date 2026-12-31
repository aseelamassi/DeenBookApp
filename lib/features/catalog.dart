import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/api.dart';
import '../core/format.dart';
import '../core/contact_phone.dart';
import '../core/collection_accounts.dart';
import '../core/ledger.dart';
import '../services/receipts.dart';
import '../core/session.dart';
import '../services/export.dart';
import '../ui/theme.dart';
import '../ui/design.dart';
import '../ui/widgets.dart';
import '../ui/credit_limit.dart';
import '../core/credit_limit.dart';
import '../core/weight_pricing.dart';
import '../core/voice_command.dart';
import 'transaction.dart';

// Only show the second balance on request. A new local account has no
// confirmed balance, even if its draft has an opening amount.
Widget _balanceHeading(Json statement) {
  final party = Json.from(statement['party'] as Map);
  final label = Text(
    balanceLabel(party),
    style: appText(12, color: secondaryText),
  );
  final localAccount = statement['unconfirmedParty'] == true;
  final confirmed = party['confirmedBalance'];
  if (!localAccount && confirmed == null) return label;
  return Tooltip(
    triggerMode: TooltipTriggerMode.tap,
    showDuration: const Duration(seconds: 5),
    message: localAccount
        ? 'هذا الحساب محفوظ على الجهاز.'
        : 'يُحسب الرصيد المعروض من الحركات المتاحة على الجهاز. '
          'آخر رصيد مؤكّد بعد المزامنة ${money(confirmed)}.',
    child: Wrap(
      spacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        label,
        const Icon(Icons.info_outline_rounded, size: 16, color: secondaryText),
      ],
    ),
  );
}

class CatalogScreen extends StatefulWidget {
  const CatalogScreen({
    super.key,
    required this.mode,
    this.picker = false,
    this.revision = 0,
  });
  final String mode;
  final bool picker;
  final int revision;
  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  final search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  (String, String, String, String?, String?)? _loadedQuery;
  (String, String, String, String?, String?) get _query =>
      (widget.mode, search.text.trim(), sort, filter, category);

  // Android can hide the keyboard while the TextField remains focused.
  // When it is tapped again, make the next character append to the query
  // instead of being inserted before its final Arabic letter.
  void _putSearchCaretAtEnd() {
    if (!mounted || !_searchFocus.hasFocus) return;
    final end = search.text.length;
    if (end == 0) return;
    if (!search.selection.isCollapsed || search.selection.extentOffset != end) {
      search.selection = TextSelection.collapsed(offset: end);
    }
  }

  void _onSearchFocusChanged() {
    if (!_searchFocus.hasFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _putSearchCaretAtEnd());
  }

  void _onSearchTap() {
    // The field's built-in gesture and the Android IME may both adjust the
    // selection. Apply it now and once more after gesture processing.
    _putSearchCaretAtEnd();
    WidgetsBinding.instance.addPostFrameCallback((_) => _putSearchCaretAtEnd());
  }
  Timer? debounce;
  List<Json> rows = [];
  Json? overview;
  int page = 0, total = 0, request = 0;
  bool busy = true, editProducts = false, showPriceNotice = true;
  bool _loading = false, _refreshQueued = false;
  String? error, filter, category;
  String sort = 'balance';
  String get sortLabel =>
      const {
        'balance': 'الأعلى رصيداً',
        'balanceAsc': 'الأقل رصيداً',
        'recent': 'آخر حركة',
        'name': 'الاسم',
      }[sort] ??
      'الأعلى رصيداً';
  bool get supplier => widget.mode == 'suppliers';
  bool get products => widget.mode == 'products';
  bool get modern => Scope.of(context).ledgerV2;
  String get title => products
      ? 'الأصناف'
      : supplier
      ? 'الموردون'
      : 'الزبائن';
  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(_onSearchFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(load());
    });
  }

  @override
  void didUpdateWidget(CatalogScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision == widget.revision) return;
    if (_loading) {
      _refreshQueued = true;
    } else {
      unawaited(load(background: true));
    }
  }

  @override
  void dispose() {
    debounce?.cancel();
    _searchFocus.removeListener(_onSearchFocusChanged);
    _searchFocus.dispose();
    _scroll.dispose();
    search.dispose();
    super.dispose();
  }

  Future<void> load({bool more = false, bool background = false}) async {
    final id = ++request;
    final query = _query;
    final sameQuery = _loadedQuery == query;
    final append = more && sameQuery;
    final firstPage = append ? page + 1 : 1;
    final lastPage = append ? firstPage : sameQuery && page > 1 ? page : 1;
    _loading = true;
    _refreshQueued = false;
    if (!sameQuery && _scroll.hasClients) _scroll.jumpTo(0);
    if (!background || !sameQuery) {
      setState(() {
        busy = true;
        error = null;
        if (!sameQuery) {
          rows = [];
          page = 0;
          total = 0;
          _loadedQuery = null;
        }
      });
    }
    try {
      final session = Scope.of(context);
      final api = session.api;
      final result = <Json>[if (append) ...rows];
      final seen = result.map((r) => r['id']).toSet();
      var count = 0;
      var loadedPage = firstPage;
      // Replace the whole visible window at once. Keep existing rows on
      // failure and ignore stale pages returned after a search or filter change.
      for (var n = firstPage; n <= lastPage; n++) {
        final data = await api.get(
          '/api/${widget.mode}',
          query: {
            'search': query.$2, 'sort': query.$3,
            if (filter != null) 'filter': filter,
            if (category != null) 'category': category,
            'page': n, 'size': 30,
          },
        );
        if (!mounted || id != request || query != _query) return;
        count = (data['total'] as num).toInt();
        loadedPage = n;
        final items = data['items'] as List;
        for (final item in items.whereType<Map>()) {
          if (item['id'] == null || seen.add(item['id'])) {
            result.add(Map<String, dynamic>.from(item));
          }
        }
        if (items.isEmpty || n * 30 >= count) break;
      }
      Json? stats = overview;
      if (session.ledgerV2 && !append) {
        stats = products
            ? {
                'categories': (await api.get(
                  '/api/products/categories',
                ))['items'],
              }
            : await api.get('/api/${widget.mode}/overview');
      }
      if (!mounted || id != request || query != _query) return;
      setState(() {
        _loadedQuery = query;
        rows = result;
        total = count;
        page = loadedPage;
        overview = stats;
        error = null;
      });
    } catch (e) {
      if (mounted && id == request && query == _query && (!background || page == 0)) {
        setState(() => error = '$e');
      }
    } finally {
      if (mounted && id == request) {
        _loading = false;
        if (busy) setState(() => busy = false);
        if (_refreshQueued) unawaited(load(background: true));
      }
    }
  }

  Future<void> add() async {
    await open(
      context,
      products ? const ProductForm() : PartyForm(supplier: supplier),
    );
    if (mounted) load();
  }

  Future<void> transact(String kind, [Json? party]) async {
    await open(
      context,
      TransactionScreen(kind: kind, party: party, supplier: supplier),
    );
    if (mounted) load();
  }

  Future<void> details(Json p) async {
    if (widget.picker) {
      Navigator.pop(context, p);
      return;
    }
    await open(
      context,
      products
          ? ProductForm(existing: p)
          : supplier
          ? SupplierDetail(id: p['id'])
          : PartyDetail(id: p['id']),
    );
    if (mounted) load();
  }

  Widget accountCard(Json p) {
    final value = (p['balance'] as num? ?? 0);
    final credit = value < 0;
    final ceiling = creditLimitStatus(value, supplier ? null : p['creditLimit']);
    final alert = !supplier && ceiling.needsWarning;
    final warningColor = ceiling.level == CreditLimitLevel.exceeded ? creditDarkRed : creditRose;
    final status = value == 0
        ? 'خالص ✓'
        : credit
        ? 'له رصيد'
        : supplier
        ? 'لهم مستحقات'
        : 'عليه دين';
    return Surface(
      // Highlight the outer card edge, without enclosing the card's content
      // or shrinking its action buttons inside another bordered container.
      borderColor: alert ? warningColor : null,
      borderWidth: alert ? 2 : 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => details(p),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${p['name']}${'${p['nickname'] ?? ''}'.isNotEmpty ? ' (${p['nickname']})' : ''}',
                        style: appText(14, weight: FontWeight.w800),
                      ),
                      const SizedBox(height: 4),
                      if (!supplier)
                        SoftTag(
                          alert ? ceiling.label : status,
                          color: alert ? warningColor : credit ? green : orange,
                          background: alert ? creditRosePale : credit
                              ? const Color(0xFFECFDF5)
                              : paleOrange,
                        ),
                      if (!supplier)
                        CreditLimitGauge(
                          balance: value,
                          creditLimit: p['creditLimit'],
                          compact: true,
                        ),
                      if ('${p['phone'] ?? ''}'.isNotEmpty)
                        Text(
                          '• ${p['phone']}',
                          style: appText(
                            11,
                            color: secondaryText,
                            weight: FontWeight.w600,
                          ),
                        ),
                      if ('${p[supplier ? 'category' : 'paymentSchedule'] ?? ''}'
                          .isNotEmpty)
                        Text(
                          '${p[supplier ? 'category' : 'paymentSchedule']}',
                          style: appText(11, color: secondaryText),
                        ),
                      if ('${p['lastNote'] ?? ''}'.isNotEmpty)
                        Text(
                          '${p['lastNote']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: appText(10, color: muted),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: alert ? creditRosePale : const Color(0xFFF7F8FB),
                    borderRadius: BorderRadius.circular(18),
                    // The warning border belongs to the entire customer card
                    // (Surface), not to this inner balance area. Keep the soft
                    // warning fill and the monetary amount visible.
                    border: alert ? null : Border.all(color: lineColor),
                  ),
                  child: Column(
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 90),
                        child: FittedBox(
                          child: amount(
                            value.abs(),
                            size: 16,
                            color: alert ? warningColor : credit ? green : orange,
                          ),
                        ),
                      ),
                      // Keep the monetary status here; the credit-limit
                      // warning is already visible once in the status chip.
                      Text(status,
                          style: appText(10, color: alert ? warningColor : muted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (!widget.picker) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: DesignButton(
                    supplier
                        ? 'فاتورة'
                        : credit
                        ? 'سحب من الرصيد'
                        : 'تسجيل دين',
                    icon: Icons.add,
                    height: 32,
                    background: paleOrange,
                    foreground: orange,
                    onTap: () => transact(supplier ? 'Purchase' : 'Debt', p),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: DesignButton(
                    supplier
                        ? 'سداد'
                        : credit
                        ? 'زيادة الرصيد'
                        : 'قبض دفعة',
                    icon: Icons.check,
                    height: 32,
                    onTap: () => transact('Payment', p),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: DesignButton(
                    supplier ? 'كشف المورد' : 'كشف الحساب',
                    height: 32,
                    background: const Color(0xFFF1F5F9),
                    foreground: secondaryText,
                    onTap: () async {
                      await open(context, PartyDetail(id: p['id']));
                      if (mounted) load();
                    },
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget header() => BrandCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                supplier
                    ? 'ذمم الموردين وفواتير البضائع'
                    : 'حسابات الزبائن والديون',
                style: appText(
                  16,
                  weight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (!widget.picker)
              DesignButton(
                supplier ? 'مورد' : 'زبون جديد',
                icon: Icons.add,
                height: 32,
                background: orange,
                foreground: Colors.white,
                onTap: add,
              ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: .10),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Colors.white.withValues(alpha: .15)),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          supplier
                              ? 'إجمالي المستحقات علينا للموردين'
                              : 'إجمالي الديون المستحقة لنا',
                          style: appText(11, color: Colors.white70),
                        ),
                        const SizedBox(height: 6),
                        FittedBox(
                          child: amount(
                            overview?['outstanding'] ?? 0,
                            size: 30,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (supplier)
                    const SoftTag(
                      'توريد بضائع الجملة',
                      color: Color(0xFFFED7AA),
                      background: Color(0xFF444574),
                    )
                  else
                    DesignButton(
                      'تسجيل بالصوت',
                      icon: Icons.mic_none,
                      height: 34,
                      background: Colors.white.withValues(alpha: .1),
                      foreground: Colors.white,
                      onTap: () =>
                          open(context, const TransactionScreen(voice: true)),
                    ),
                ],
              ),
              const Divider(color: Colors.white12, height: 22),
              Row(
                children: [
                  for (final stat
                      in supplier
                          ? [
                              ('لهم مستحقات', 'owing', const Color(0xFFFED7AA)),
                              ('حساب خالص', 'settled', const Color(0xFF6EE7B7)),
                              ('إجمالي الشركات', 'total', Colors.white),
                            ]
                          : [
                              ('عليهم دين', 'owing', const Color(0xFFFED7AA)),
                              ('لهم رصيد', 'credit', const Color(0xFF6EE7B7)),
                              ('حساب خالص', 'settled', Colors.white),
                            ])
                    Expanded(
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        padding: const EdgeInsets.symmetric(
                          vertical: 9,
                          horizontal: 4,
                        ),
                        decoration: BoxDecoration(
                          color: navy.withValues(alpha: .23),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          children: [
                            Text(
                              stat.$1,
                              style: appText(10, color: Colors.white70),
                            ),
                            Text(
                              '${overview?[stat.$2] ?? 0} ${supplier ? 'موردين' : 'زبائن'}',
                              textAlign: TextAlign.center,
                              style: appText(
                                11,
                                weight: FontWeight.w900,
                                color: stat.$3,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (!widget.picker) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: DesignButton(
                  supplier ? 'تسجيل فاتورة مورد' : 'تسجيل مشتريات دين',
                  icon: Icons.add,
                  height: 44,
                  background: orange,
                  foreground: Colors.white,
                  onTap: () => transact(supplier ? 'Purchase' : 'Debt'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DesignButton(
                  supplier ? 'سداد دفعة لمورد' : 'قبض دفعة / سداد',
                  icon: Icons.check,
                  height: 44,
                  background: Colors.white,
                  onTap: () => transact('Payment'),
                ),
              ),
            ],
          ),
        ],
      ],
    ),
  );
  Widget productCard(Json p) => Surface(
    child: InkWell(
      onTap: () => details(p),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: lavender,
              border: Border.all(color: const Color(0xFFD5DAF3)),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(
              Icons.inventory_2_outlined,
              color: orange,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${p['name']}',
                  style: appText(14, weight: FontWeight.w900),
                ),
                Text(
                  '${displayMoney(p['salePrice'])} / ${soldByWeight(p) ? 'كيلو' : p['unit']}',
                  style: appText(12, color: navy, weight: FontWeight.w800),
                ),
                Text('${p['category'] ?? 'عام'} · ${soldByWeight(p) ? '⚖️ بالوزن' : '📦 بالقطعة'}', style: appText(10, color: muted)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (!widget.picker)
            DesignButton(
              editProducts ? 'تعديل' : 'بيع بالدين',
              icon: editProducts ? Icons.edit_outlined : Icons.add,
              height: 32,
              border: true,
              onTap: () async {
                await open(
                  context,
                  editProducts
                      ? ProductForm(existing: p)
                      : TransactionScreen(initialProduct: p),
                );
                if (mounted) load();
              },
            ),
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final body = RefreshIndicator(
      onRefresh: load,
      child: Width(
        child: ListView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
          children: [
            if (!products)
              header()
            else
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: lavender,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.inventory_2_outlined,
                      color: orange,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'قائمة الأصناف والأسعار',
                          style: appText(16, weight: FontWeight.w900),
                        ),
                        Text(
                          'أصناف المحل بالقطعة والوزن',
                          style: appText(11, color: muted),
                        ),
                      ],
                    ),
                  ),
                  if (!widget.picker) ...[
                    const SizedBox(width: 8),
                    DesignButton(
                      'صنف جديد',
                      icon: Icons.add,
                      background: orange,
                      foreground: Colors.white,
                      onTap: add,
                    ),
                    PopupMenuButton<String>(
                      tooltip: 'خيارات الأصناف',
                      onSelected: (v) {
                        if (v == 'add') {
                          add();
                        } else {
                          setState(() => editProducts = !editProducts);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'add',
                          child: Text('إضافة صنف جديد'),
                        ),
                        PopupMenuItem(
                          value: 'edit',
                          child: Text(
                            editProducts
                                ? 'إنهاء التعديل'
                                : 'تعديل الأصناف والأسعار',
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('catalog-search'),
                    controller: search,
                    focusNode: _searchFocus,
                    // Android can reopen the keyboard without changing focus.
                    // Call our cursor fix on every tap, including repeat taps.
                    onTapAlwaysCalled: true,
                    onTap: _onSearchTap,
                    style: appText(12),
                    decoration: InputDecoration(
                      hintText: products
                          ? 'ابحث عن صنف بالاسم أو الوحدة…'
                          : supplier
                          ? 'ابحث باسم المورد أو صنف البضاعة…'
                          : 'ابحث بالاسم أو اللقب أو الهاتف…',
                      prefixIcon: const Icon(
                        Icons.search,
                        size: 18,
                        color: muted,
                      ),
                      prefixIconConstraints: const BoxConstraints(minWidth: 34),
                      contentPadding: const EdgeInsets.symmetric(
                        vertical: 12,
                        horizontal: 10,
                      ),
                    ),
                    onChanged: (_) {
                      debounce?.cancel();
                      debounce = Timer(
                        const Duration(milliseconds: 350),
                        () => load(),
                      );
                    },
                  ),
                ),
                if (!products) ...[
                  const SizedBox(width: 8),
                  PopupMenuButton<String>(
                    tooltip: 'ترتيب حسب',
                    initialValue: sort,
                    onSelected: (v) {
                      setState(() => sort = v);
                      load();
                    },
                    itemBuilder: (_) =>
                        {
                              'balance': 'الأعلى رصيداً',
                              if (modern) 'balanceAsc': 'الأقل رصيداً',
                              if (modern) 'recent': 'آخر حركة',
                              'name': 'الاسم',
                            }.entries
                            .map(
                              (e) => PopupMenuItem(
                                value: e.key,
                                child: Text(e.value),
                              ),
                            )
                            .toList(),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFFD5DAF3)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.swap_vert, size: 14),
                          Text(
                            sortLabel,
                            style: appText(10, weight: FontWeight.w800),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            if (!products && supplier) ...[
              const SizedBox(height: 12),
              DesignChips<String?>(
                key: const Key('supplier-account-filters'),
                items: {
                  null: 'الكل ${overview?['total'] ?? 0}',
                  'owing': 'لهم مستحقات ${overview?['owing'] ?? 0}',
                  'credit': 'لنا رصيد ${overview?['credit'] ?? 0}',
                  'settled': 'حساب خالص ${overview?['settled'] ?? 0}',
                  'scheduled': 'توريد مجدول ${overview?['scheduled'] ?? 0}',
                  'today': 'توريد اليوم',
                },
                selected: filter,
                onSelected: (v) {
                  setState(() => filter = v);
                  load();
                },
              ),
              if ((overview?['categories'] as List? ?? []).isNotEmpty) ...[
                const SizedBox(height: 8),
                DesignChips<String?>(
                  key: const Key('supplier-category-filters'),
                  items: {
                    null: 'كل فئات الموردين',
                    for (final c in (overview?['categories'] as List? ?? []))
                      '$c': '$c',
                  },
                  selected: category,
                  onSelected: (v) {
                    setState(() => category = v);
                    load();
                  },
                ),
              ],
            ],
            if (!products && !supplier) ...[
              const SizedBox(height: 12),
              DesignChips<String?>(
                items: {
                  null: 'الكل ${overview?['total'] ?? 0}',
                  'debt': 'عليهم دين ${overview?['owing'] ?? 0}',
                  'credit': 'لهم رصيد ${overview?['credit'] ?? 0}',
                  'scheduled': 'بموعد محدد ${overview?['scheduled'] ?? 0}',
                  'creditLimit': 'قرب/تجاوز السقف 🔴 ${overview?['nearCreditLimit'] ?? 0}',
                  'settled': 'خالص ✓ ${overview?['settled'] ?? 0}',
                },
                selected: filter,
                onSelected: (v) {
                  setState(() => filter = v);
                  load();
                },
              ),
            ],
            if (products) ...[
              const SizedBox(height: 12),
              DesignChips<String?>(
                items: {
                  null: 'الكل',
                  for (final c in (overview?['categories'] as List? ?? []))
                    '$c': '$c',
                },
                selected: category,
                onSelected: (v) {
                  setState(() => category = v);
                  load();
                },
              ),
              if (showPriceNotice && !widget.picker) ...[
                const SizedBox(height: 14),
                Surface(
                  color: lavender,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.shield_outlined,
                        size: 19,
                        color: secondaryText,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'قاعدة الأمان المالي وثبات القيود في دفتر دين:',
                              style: appText(11, weight: FontWeight.w800),
                            ),
                            Text(
                              'تعديل أسعار الأصناف أو حذفها لا يؤثر على المشتريات القائمة، ولا يغيّر أي فاتورة قديمة.',
                              style: appText(11, color: secondaryText),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'إخفاء التوضيح',
                        onPressed: () =>
                            setState(() => showPriceNotice = false),
                        icon: const Icon(Icons.close, size: 16, color: muted),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                ),
              ],
            ],
            const SizedBox(height: 14),
            if (error != null)
              Empty(
                'تعذّر التحميل',
                error!,
                action: OutlinedButton(
                  onPressed: load,
                  child: const Text('حاول مجدداً'),
                ),
              ),
            if (!busy && rows.isEmpty && error == null)
              Empty(
                'لا توجد نتائج',
                search.text.isNotEmpty || filter != null || category != null
                    ? 'جرّب اسماً أو فلترًا آخر.'
                    : 'ابدأ بإضافة ${products
                          ? 'صنف'
                          : supplier
                          ? 'مورد'
                          : 'زبون'} جديد.',
                action: OutlinedButton(
                  onPressed: add,
                  child: const Text('إضافة الآن'),
                ),
              ),
            ...rows.map((p) => products ? productCard(p) : accountCard(p)),
            if (busy)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (!busy && rows.length < total)
              OutlinedButton(
                onPressed: () => load(more: true),
                child: Text('عرض المزيد (${rows.length} / $total)'),
              ),
          ],
        ),
      ),
    );
    return widget.picker
        ? Scaffold(
            appBar: AppBar(
              title: Text(
                'اختيار ${products
                    ? 'صنف'
                    : supplier
                    ? 'مورد'
                    : 'زبون'}',
              ),
            ),
            body: body,
          )
        : body;
  }
}

class PartyForm extends ModalForm {
  const PartyForm({super.key, required this.supplier, this.existing});
  final bool supplier;
  final Json? existing;
  @override
  State<PartyForm> createState() => _PartyFormState();
}

class _PartyFormState extends State<PartyForm> {
  final form = GlobalKey<FormState>();
  final fields = <String, TextEditingController>{};
  bool busy = false, credit = false, agreement = false;
  String? error;
  bool get modern => Scope.of(context).ledgerV2;
  @override
  void initState() {
    super.initState();
    for (final key in [
      'name',
      'phone',
      'nickname',
      'category',
      'representative',
      'deliveryDays',
      'paymentSchedule',
      'openingBalance',
      'alternatePhone',
      'alternateContact',
    ]) {
      fields[key] = TextEditingController(
        text:
            '${widget.existing?[key] ?? (key == 'openingBalance' ? '0' : '')}',
      );
    }
    credit = amountCents(widget.existing?['openingBalance']) < 0;
    fields['openingBalance']!.text = decimalMoney(
      amountCents(widget.existing?['openingBalance']).abs(),
    );
    fields['creditLimit'] = TextEditingController(
      text: widget.existing?['creditLimit'] is num && (widget.existing!['creditLimit'] as num) > 0
          ? '${widget.existing!['creditLimit']}'
          : '',
    );
    agreement = fields['paymentSchedule']!.text.isNotEmpty;
  }

  @override
  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    final session = Scope.of(context);
    try {
      final body = <String, dynamic>{
        for (final e in fields.entries)
          if (e.key != 'creditLimit' &&
              (modern || !['alternatePhone', 'alternateContact'].contains(e.key)))
            e.key: ['phone', 'alternatePhone'].contains(e.key)
                ? (internationalContactPhone(e.value.text) ??
                    e.value.text.trim())
                : e.value.text.trim(),
        if (!widget.supplier && session.isOwner)
          'creditLimit': (cents(fields['creditLimit']!.text.trim()) ?? 0) / 100,
        'openingBalance':
            widget.existing?['openingBalance'] ??
            (cents(fields['openingBalance']!.text)! *
                (credit && !widget.supplier ? -1 : 1) /
                100),
        'paymentSchedule': agreement || widget.supplier
            ? fields['paymentSchedule']!.text.trim()
            : '',
        'acceptedMethods': widget.existing?['acceptedMethods'] ?? '',
      };
      await session.api.request(
        widget.existing == null ? 'POST' : 'PUT',
        widget.existing == null
            ? '/api/${widget.supplier ? 'suppliers' : 'customers'}'
            : '/api/parties/${widget.existing!['id']}',
        body: body,
      );
      session.changed();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FormSheetScaffold(
    title:
        '${widget.existing == null ? 'إضافة' : 'تعديل'} ${widget.supplier ? 'مورد' : 'زبون'}',
    body: Width(
      child: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.all(16),
        children: [
          Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'ابدأ بالاسم. يمكنك إكمال التفاصيل لاحقاً.',
                  style: TextStyle(color: muted),
                ),
                const SizedBox(height: 20),
                field(
                  fields['name']!,
                  'الاسم',
                  validator: (v) => (v?.trim().length ?? 0) < 2
                      ? 'أدخل اسماً من حرفين على الأقل'
                      : null,
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: field(
                        fields[widget.supplier ? 'category' : 'nickname']!,
                        widget.supplier
                            ? 'نوع التوريد (اختياري)'
                            : 'اللقب (اختياري)',
                        max: widget.supplier ? 50 : 80,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: field(
                        fields['phone']!,
                        'رقم الجوال (اختياري)',
                        max: 30,
                        keyboard: TextInputType.phone,
                        validator: partyContactPhoneError,
                      ),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    'الرقم المحلي يُحفظ بمقدمة +970 تلقائيًا. ولرقم +972 اكتب المقدمة الدولية.',
                    style: appText(11, color: secondaryText),
                  ),
                ),
                if (modern && !widget.supplier) ...[
                  field(
                    fields['alternatePhone']!,
                    'رقم إضافي (اختياري)',
                    max: 30,
                    keyboard: TextInputType.phone,
                    validator: partyContactPhoneError,
                  ),
                  field(
                    fields['alternateContact']!,
                    'صاحب الرقم / صلة القرابة (اختياري)',
                    max: 80,
                  ),
                ],
                if (widget.existing == null) ...[
                  if (!widget.supplier)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                            value: false,
                            label: Text('دين على الزبون'),
                          ),
                          ButtonSegment(
                            value: true,
                            label: Text('رصيد للزبون'),
                          ),
                        ],
                        selected: {credit},
                        onSelectionChanged: (v) =>
                            setState(() => credit = v.first),
                      ),
                    ),
                  field(
                    fields['openingBalance']!,
                    'الرصيد الافتتاحي — شيكل',
                    keyboard: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    validator: (v) => cents(v ?? '') == null
                        ? 'أدخل مبلغاً صحيحاً بدقتين عشريتين'
                        : null,
                  ),
                ],
                if (!widget.supplier) ...[
                  if (Scope.of(context).isOwner) ...[
                    const SizedBox(height: 16),
                    CreditLimitPicker(controller: fields['creditLimit']!),
                    const SizedBox(height: 12),
                  ],
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('يوجد اتفاق على موعد الدفع'),
                    value: agreement,
                    onChanged: (v) => setState(() => agreement = v!),
                  ),
                  if (agreement) ...[
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final p in [
                          'أول كل شهر',
                          'كل خميس',
                          'منتصف الشهر',
                        ])
                          ActionChip(
                            label: Text(p),
                            onPressed: () =>
                                fields['paymentSchedule']!.text = p,
                          ),
                      ],
                    ),
                    field(
                      fields['paymentSchedule']!,
                      'موعد الدفع المتفق عليه',
                      required: true,
                      max: 120,
                    ),
                  ],
                ] else
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('تفاصيل إضافية (اختياري)'),
                    children: [
                      field(fields['representative']!, 'اسم المندوب', max: 120),
                      field(fields['deliveryDays']!, 'أيام التوريد', max: 100),
                      field(fields['paymentSchedule']!, 'موعد الدفع', max: 120),
                    ],
                  ),
                const SizedBox(height: 20),
                if (error != null)
                  Text(error!, style: const TextStyle(color: Colors.red)),
                BusyButton(
                  label: 'حفظ ${widget.supplier ? 'المورد' : 'الزبون'}',
                  onPressed: save,
                  busy: busy,
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// The supplier account includes the full wholesale invoice and payment ledger.
/// It never depends on the shop's retail product catalog.
class SupplierDetail extends StatefulWidget {
  const SupplierDetail({super.key, required this.id});
  final String id;

  @override
  State<SupplierDetail> createState() => _SupplierDetailState();
}

class _SupplierDetailState extends State<SupplierDetail> {
  Future<Json>? future;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    future ??= load();
  }

  Future<Json> load() => Scope.of(context).api.get(
    '/api/parties/${widget.id}/statement',
  );

  void refresh() => setState(() {
    future = load();
  });

  Future<void> action(Json supplier, String kind) async {
    await open(
      context,
      TransactionScreen(kind: kind, party: supplier, supplier: true),
    );
    if (mounted) refresh();
  }

  Future<void> voidEntry(Json entry) async {
    final reason = await askVoidReason(context);
    if (reason == null || !mounted) return;
    try {
      final session = Scope.of(context);
      final result = await session.api.request('POST', '/api/transactions/${entry['id']}/void', body: {'reason': reason});
      await session.updatePending();
      if (mounted && result is Map && result['queued']==true) message(context,'حُفظ طلب الشطب بانتظار اعتماد الخادم.');
      session.changed();
      if (mounted) refresh();
    } catch (error) {
      if (mounted) message(context, error);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('بطاقة حساب مورد')),
    body: FutureBuilder<Json>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Width(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Empty(
                'تعذّر تحميل كشف المورد',
                '${snapshot.error}',
                action: OutlinedButton(
                  onPressed: refresh,
                  child: const Text('إعادة المحاولة'),
                ),
              ),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final statement = snapshot.data!;
        final supplier = Map<String, dynamic>.from(statement['party'] as Map);
        final entries = (statement['entries'] as List)
            .map((entry) => Map<String, dynamic>.from(entry as Map))
            .toList();
        final totals = historyTotals(entries, supplier: true);
        final balance = (supplier['balance'] as num?) ?? 0;
        final partial = statement['offlinePartial'] == true;
        final local = partial || supplier['confirmedBalance'] != null;
        return Width(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Surface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Heading(
                      '${supplier['name']}',
                      action: IconButton(
                        tooltip: 'تعديل المورد',
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: () async {
                          await open(
                            context,
                            PartyForm(supplier: true, existing: supplier),
                          );
                          if (mounted) refresh();
                        },
                      ),
                    ),
                    if ('${supplier['phone'] ?? ''}'.isNotEmpty)
                      Text('الجوال: ${supplier['phone']}',
                          style: appText(12, color: secondaryText)),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        color: paleOrange,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _balanceHeading(statement),
                          const SizedBox(height: 4),
                          amount(balance.abs(), size: 28, color: orange),
                          if ('${supplier['category'] ?? ''}'.isNotEmpty)
                            Text('فئة التوريد: ${supplier['category']}',
                                style: appText(11, color: secondaryText)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: metric(local ? 'الفواتير المؤكدة' : 'إجمالي الفواتير', totals['invoices'])),
                        const SizedBox(width: 8),
                        Expanded(child: metric(local ? 'الدفعات المؤكدة' : 'إجمالي المدفوع', totals['paid'])),
                      ],
                    ),
                  ],
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: BusyButton(
                      label: 'تسجيل فاتورة مورد',
                      background: orange,
                      onPressed: () => action(supplier, 'Purchase'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: BusyButton(
                      label: 'سداد دفعة لمورد',
                      onPressed: () => action(supplier, 'Payment'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('supplier-detail-return'),
                onPressed: () => action(supplier, 'Return'),
                icon: const Icon(Icons.keyboard_return_outlined),
                label: const Text('مرتجع بضاعة للمورد'),
              ),
              const SizedBox(height: 14),
              Surface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(partial ? 'الحركات على الجهاز' : 'سجل الحركات المالي',
                              style: appText(14, weight: FontWeight.w900)),
                        ),
                        SoftTag('${entries.length}'),
                      ],
                    ),
                    const SizedBox(height: 7),
                    Text('فواتير البضاعة ودفعات المورد والمرتجعات، مع تفاصيل الأصناف وسعر الجملة.',
                        style: appText(11, color: secondaryText)),
                    const SizedBox(height: 12),
                    if (entries.isEmpty)
                      Text(partial ? 'لا توجد حركات محفوظة على هذا الجهاز.' : 'لا توجد حركات مسجلة للمورد بعد.')
                    else
                      for (final entry in runningStatement(statement).reversed) ...[
                        entryTile(
                          entry,
                          supplier: true,
                          onVoid: Scope.of(context).isOwner
                              ? () => voidEntry(entry)
                              : null,
                        ),
                        const Divider(height: 16),
                      ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class PartyDetail extends StatefulWidget {
  const PartyDetail({
    super.key,
    required this.id,
    this.initialVoiceDraft,
    this.onVoiceSaved,
  });
  final String id;
  final VoiceDraft? initialVoiceDraft;
  final VoidCallback? onVoiceSaved;
  @override
  State<PartyDetail> createState() => _PartyDetailState();
}

class _PartyDetailState extends State<PartyDetail> {
  Future<Json>? future;
  DateTimeRange? range;
  @override
  void initState() {
    super.initState();
    final draft = widget.initialVoiceDraft;
    if (draft == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final saved = await open<bool>(context, TransactionScreen(
        kind: draft.kind,
        party: draft.party,
        initialVoiceDraft: draft,
      ));
      if (!mounted || saved != true) return;
      widget.onVoiceSaved?.call();
      refresh();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    future ??= load();
  }

  Future<Json> load() async {
    final api = Scope.of(context).api;
    final selected = range;
    final path = '/api/parties/${widget.id}';
    final statement = await api.get(
      '$path/statement',
      query: selected == null ? null : period(selected.start, selected.end),
    );
    if (selected == null) return statement;
    // A date-limited statement carries the closing balance at the cut-off.
    // Use today's card for new payments and credit-limit decisions.
    final current = await api.get(path);
    return {...statement, 'party': current, 'currentBalance': current['balance']};
  }
  void refresh() => setState(() {
    future = load();
  });

  Future<void> _editCreditLimit(Json party) async {
    final initial = party['creditLimit'];
    final controller = TextEditingController(
      text: initial is num && initial > 0 ? '$initial' : '',
    );
    final formKey = GlobalKey<FormState>();
    try {
      final chosen = await showDialog<double>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('تعديل سقف الدين'),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: CreditLimitPicker(controller: controller),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (!formKey.currentState!.validate()) return;
                Navigator.pop(dialogContext, (cents(controller.text) ?? 0) / 100);
              },
              child: const Text('حفظ السقف'),
            ),
          ],
        ),
      );
      if (chosen == null || !mounted) return;
      await Scope.of(context).api.request(
        'PATCH',
        '/api/customers/${widget.id}/credit-limit',
        body: {'creditLimit': chosen},
      );
      if (!mounted) return;
      Scope.of(context).changed();
      refresh();
      message(context, 'تم تحديث سقف الدين');
    } catch (error) {
      if (mounted) message(context, 'تعذر تحديث السقف: $error');
    } finally {
      controller.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Json>(
    future: future,
    builder: (c, s) {
      final ready = s.connectionState == ConnectionState.done && s.hasData;
      final data = s.data;
      final partial = data?['offlinePartial'] == true;
      final local = partial || data?['party']?['confirmedBalance'] != null;
      return Scaffold(
        appBar: AppBar(
          title: Text(data?['party']?['kind'] == 'Supplier'
              ? 'بطاقة حساب مورد'
              : 'بطاقة حساب زبون'),
          actions: [
            IconButton(
              tooltip: 'مشاركة كشف الحساب',
              onPressed: ready
                  ? () async {
                      try {
                        await Receipts.statement(
                          context,
                          data!,
                          Scope.of(context).shopName,
                          collectionAccounts: collectionAccountsFromSettings(Scope.of(context).settings),
                        );
                      } catch (e) {
                        if (context.mounted) message(context, e);
                      }
                    }
                  : null,
              icon: const Icon(Icons.share_outlined),
            ),
            IconButton(
              tooltip: 'طباعة كشف الحساب',
              onPressed: ready
                  ? () async {
                      try {
                        await Exports.statement(
                          Scope.of(context).shopName,
                          data!,
                          range: range,
                          collectionAccounts: collectionAccountsFromSettings(Scope.of(context).settings),
                        );
                      } catch (e) {
                        if (context.mounted) message(context, e);
                      }
                    }
                  : null,
              icon: const Icon(Icons.print_outlined),
            ),
          ],
        ),
        body: !ready
            ? s.hasError
                  ? Padding(
                      padding: const EdgeInsets.all(20),
                      child: Empty(
                        'تعذّر التحميل',
                        '${s.error}',
                        action: OutlinedButton(
                          onPressed: refresh,
                          child: const Text('إعادة المحاولة'),
                        ),
                      ),
                    )
                  : const Center(child: CircularProgressIndicator())
            : Width(
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Surface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Heading(
                            '${data!['party']['name']}',
                            action: IconButton(
                              tooltip: 'تعديل البطاقة',
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () async {
                                try {
                                  final p = await Scope.of(
                                    context,
                                  ).api.get('/api/parties/${widget.id}');
                                  if (!context.mounted) return;
                                  await open(
                                    context,
                                    PartyForm(
                                      supplier: p['kind'] == 'Supplier',
                                      existing: p,
                                    ),
                                  );
                                  if (mounted) refresh();
                                } catch (e) {
                                  if (context.mounted) message(context, e);
                                }
                              },
                            ),
                          ),
                          const SizedBox(height: 8),
                          // Same primary balance card layout as the supplier
                          // statement, keeping customer credit-limit controls.
                          Container(
                            key: const Key('customer-detail-balance-card'),
                            padding: const EdgeInsets.all(15),
                            decoration: BoxDecoration(
                              color: paleOrange,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _balanceHeading(data),
                                const SizedBox(height: 4),
                                amount((data['party']['balance'] as num).abs(),
                                    size: 28,
                                    color: (data['party']['balance'] as num) < 0
                                        ? green : orange),
                              ],
                            ),
                          ),
                          if (data['party']['kind'] == 'Customer') ...[
                            CreditLimitGauge(
                              balance: (data['party']['balance'] as num? ?? 0),
                              creditLimit: data['party']['creditLimit'],
                              showUnlimited: true,
                            ),
                            if (Scope.of(context).isOwner)
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  onPressed: () => _editCreditLimit(Map<String, dynamic>.from(data['party'])),
                                  icon: const Icon(Icons.edit_outlined, size: 18),
                                  label: const Text('تعديل السقف'),
                                ),
                              ),
                          ],
                          for (final key in ['phone', 'alternatePhone'])
                            if ('${data['party'][key] ?? ''}'.isNotEmpty)
                              TextButton.icon(
                                onPressed: () async {
                                  await Clipboard.setData(
                                    ClipboardData(
                                      text: internationalContactPhone(
                                            '${data['party'][key]}',
                                          ) ??
                                          '${data['party'][key]}',
                                    ),
                                  );
                                  if (context.mounted) {
                                    message(context, 'تم نسخ الرقم');
                                  }
                                },
                                icon: const Icon(Icons.copy, size: 16),
                                label: Text(
                                  '${key == 'alternatePhone' ? '${data['party']['alternateContact'] ?? 'هاتف إضافي'}: ' : ''}${internationalContactPhone('${data['party'][key]}') ?? data['party'][key]}',
                                ),
                              ),
                          if ('${data['party']['paymentSchedule'] ?? ''}'
                              .isNotEmpty)
                            Text(
                              'اتفاق الدفع: ${data['party']['paymentSchedule']}',
                            ),
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final kind in [
                                data['party']['kind'] == 'Supplier'
                                    ? 'Purchase'
                                    : 'Debt',
                                'Payment',
                                'Return',
                              ])
                                OutlinedButton(
                                  onPressed: () async {
                                    try {
                                      final current = await Scope.of(
                                        context,
                                      ).api.get('/api/parties/${widget.id}');
                                      if (!context.mounted) return;
                                      await open(
                                        context,
                                        TransactionScreen(
                                          kind: kind,
                                          party: current,
                                          supplier: current['kind'] == 'Supplier',
                                        ),
                                      );
                                      if (mounted) refresh();
                                    } catch (e) {
                                      if (context.mounted) message(context, e);
                                    }
                                  },
                                  child: Text(data['party']['kind'] == 'Supplier'
                                      ? (kind == 'Purchase'
                                          ? 'تسجيل فاتورة مورد'
                                          : kind == 'Payment'
                                              ? 'سداد دفعة لمورد'
                                              : 'مرتجع بضاعة للمورد')
                                      : kinds[kind]!),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            range == null
                                ? (partial ? 'الحركات على الجهاز' : 'كل الحركات')
                                : '${day(range!.start)} — ${day(range!.end)}',
                          ),
                        ),
                        IconButton(
                          tooltip: 'الفترة',
                          onPressed: () async {
                            final r = await showDateRangePicker(
                              context: context,
                              firstDate: DateTime(2000),
                              lastDate: DateTime.now(),
                              initialDateRange: range,
                            );
                            if (r != null) {
                              range = r;
                              refresh();
                            }
                          },
                          icon: const Icon(Icons.date_range),
                        ),
                        if (range != null)
                          IconButton(
                            tooltip: 'كل الفترات',
                            onPressed: () {
                              range = null;
                              refresh();
                            },
                            icon: const Icon(Icons.clear),
                          ),
                      ],
                    ),
                    Surface(
                      child: Row(
                        children: [
                          Expanded(
                            child: metric(
                              'رصيد أول الفترة',
                              data['openingBalance'],
                            ),
                          ),
                          Expanded(
                            child: metric(
                              'رصيد آخر الفترة',
                              data['closingBalance'],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Surface(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(partial && range != null ? 'الحركات على الجهاز' : 'سجل الحركات المالي',
                                style: appText(14, weight: FontWeight.w800)),
                            const SizedBox(height: 6),
                            Text(
                              data['party']['kind'] == 'Supplier'
                                  ? 'فواتير المورد ودفعات السداد والمرتجعات، مع تفاصيل الأصناف.'
                                  : 'مشتريات الزبون والدفعات المؤكدة والمرتجعات، مع الحفاظ على الحركات المشطوبة في السجل.',
                              style: appText(11, color: secondaryText),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(child: metric(
                                  data['party']['kind'] == 'Supplier'
                                      ? (local ? 'الفواتير المؤكدة' : 'إجمالي الفواتير')
                                      : (local ? 'المشتريات المؤكدة' : 'إجمالي المشتريات'),
                                  historyTotals(
                                    (data['entries'] as List)
                                        .map((e) => Map<String, dynamic>.from(e as Map))
                                        .toList(),
                                    supplier: data['party']['kind'] == 'Supplier',
                                  )['invoices'],
                                )),
                                const SizedBox(width: 8),
                                Expanded(child: metric(
                                  data['party']['kind'] == 'Supplier' && !local
                                      ? 'مدفوع للمورد'
                                      : 'الدفعات المؤكدة',
                                  historyTotals(
                                    (data['entries'] as List)
                                        .map((e) => Map<String, dynamic>.from(e as Map))
                                        .toList(),
                                    supplier: data['party']['kind'] == 'Supplier',
                                  )[data['party']['kind'] == 'Supplier'
                                      ? 'paid' : 'received'],
                                )),
                              ],
                            ),
                          ],
                        ),
                      ),
                    if ((data['entries'] as List).isEmpty)
                      partial
                          ? const Center(child: Text('لا توجد حركات محفوظة على هذا الجهاز.'))
                          : const Empty(
                              'لا توجد حركات',
                              'سجّل أول عملية ليبدأ كشف الحساب.',
                            )
                    else
                      Surface(
                        child: Column(
                          children: runningStatement(data).reversed
                              .map(
                                (e) => entryTile(
                                  e,
                                  supplier: data['party']['kind'] == 'Supplier',
                                  onVoid: Scope.of(context).isOwner ? () async {
                                    final reason = await askVoidReason(context);
                                    if (reason == null || !context.mounted) return;
                                    try {
                                      final session = Scope.of(context);
                                      await session.api.request('POST',
                                          '/api/transactions/${e['id']}/void',
                                          body: {'reason': reason});
                                      await session.updatePending();
                                      session.changed();
                                      if (mounted) refresh();
                                    } catch (error) {
                                      if (context.mounted) message(context, error);
                                    }
                                  } : null,
                                  onConfirm: () async {
                                    if (await Receipts.confirmTransfer(
                                          context,
                                          e,
                                        ) &&
                                        mounted) {
                                      refresh();
                                    }
                                  },
                                ),
                              )
                              .toList(),
                        ),
                      ),
                  ],
                ),
              ),
      );
    },
  );
}

class ProductForm extends ModalForm {
  const ProductForm({super.key, this.existing});
  final Json? existing;
  @override
  State<ProductForm> createState() => _ProductFormState();
}

class _ProductFormState extends State<ProductForm> {
  final form = GlobalKey<FormState>();
  final fields = <String, TextEditingController>{};
  bool busy = false;
  String? error;
  late String pricingMode;
  static const shopCategories = ['مواد تموينية وبقوليات', 'ألبان وأجبان', 'مكسرات وبزورات', 'خضار وفواكه', 'لحوم ودواجن', 'مخبوزات', 'منظفات', 'عام'];
  @override
  void initState() {
    super.initState();
    pricingMode = soldByWeight(widget.existing ?? {}) ? 'Weight' : 'Piece';
    for (final k in [
      'name',
      'unit',
      'category',
      'salePrice',
      'purchasePrice',
    ]) {
      final savedValue = widget.existing?[k];
      final initialText = k.endsWith('Price')
          // No leading zero that the merchant must delete before typing.
          ? (savedValue == null || (cents('$savedValue') ?? 0) == 0
              ? ''
              : '$savedValue')
          : '${savedValue ?? (k == 'category' ? 'عام' : k == 'unit' ? 'قطعة' : '')}';
      fields[k] = TextEditingController(text: initialText);
    }
  }

  @override
  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    setState(() => busy = true);
    try {
      final session = Scope.of(context);
      await session.api.request(
        widget.existing == null ? 'POST' : 'PUT',
        '/api/products${widget.existing == null ? '' : '/${widget.existing!['id']}'}',
        body: {
          'pricingMode': pricingMode,
          for (final e in fields.entries)
            e.key: e.key.endsWith('Price')
                // Purchase price is optional; blank means no recorded cost.
                // Sale price is mandatory and has already passed validation.
                ? (cents(e.value.text) ?? 0) / 100
                : e.value.text.trim(),
        },
      );
      session.changed();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FormSheetScaffold(
    title: widget.existing == null ? 'إضافة صنف جديد' : 'تعديل الصنف',
    body: Width(
      child: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.all(20),
        children: [
          Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                field(fields['name']!, 'اسم الصنف', required: true),
                const SizedBox(height: 14),
                Text('القسم التجاري', style: appText(12, weight: FontWeight.w800)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final category in shopCategories)
                      ChoiceChip(
                        label: Text(category),
                        selected: fields['category']!.text == category,
                        onSelected: (_) => setState(() => fields['category']!.text = category),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text('طريقة البيع والتسعير', style: appText(12, weight: FontWeight.w800)),
                const SizedBox(height: 8),
                Segments<String>(
                  items: const {
                    'Weight': '⚖️ بالوزن (سعر الكيلو)',
                    'Piece': '📦 بالقطعة / العبوة',
                  },
                  selected: pricingMode,
                  onSelected: (mode) => setState(() {
                    pricingMode = mode;
                    if (mode == 'Weight') fields['unit']!.text = 'كغم';
                    if (mode == 'Piece' && fields['unit']!.text == 'كغم') fields['unit']!.text = 'قطعة';
                  }),
                ),
                const SizedBox(height: 14),
                field(
                  fields['salePrice']!,
                  pricingMode == 'Weight' ? 'سعر الكيلو الواحد (₪)' : 'سعر القطعة / العبوة (₪)',
                  keyboard: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (v) =>
                      (cents(v ?? '') ?? 0) <= 0 ? 'أدخل سعر بيع أكبر من صفر' : null,
                ),
                if (pricingMode == 'Weight')
                  Text(
                    'يحسب التطبيق سعر ربع كيلو ونصف كيلو، أو الوزن بالغرام عند البيع بمبلغ محدد.',
                    style: appText(11, color: muted),
                  ),
                if (pricingMode == 'Piece') ...[
                Text('وحدة البيع', style: appText(12, weight: FontWeight.w800)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final unit in ['قطعة', 'علبة', 'ربطة', 'كرتونة', 'لتر'])
                      DesignButton(
                        unit,
                        height: 34,
                        background: fields['unit']!.text == unit
                            ? navy
                            : canvas,
                        foreground: fields['unit']!.text == unit
                            ? Colors.white
                            : navy,
                        onTap: () =>
                            setState(() => fields['unit']!.text = unit),
                      ),
                  ],
                ),
                ],
                const SizedBox(height: 16),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  maintainState: true,
                  title: Text(
                    'تفاصيل إضافية (اختياري)',
                    style: appText(12, weight: FontWeight.w800),
                  ),
                  children: [
                    if (pricingMode == 'Piece') field(fields['unit']!, 'الوحدة', required: true, max: 30),
                    field(
                      fields['category']!,
                      'التصنيف',
                      required: true,
                      max: 60,
                    ),
                    field(
                      fields['purchasePrice']!,
                      'سعر الشراء — شيكل',
                      keyboard: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? null
                          : cents(v) == null
                              ? 'أدخل سعر شراء صحيحًا أو اتركه فارغًا'
                              : null,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'تعديل الأسعار يخص الفواتير الجديدة. الفواتير المحفوظة تحتفظ بأسعارها.',
                  style: appText(11, color: muted),
                ),
                const SizedBox(height: 20),
                if (error != null)
                  Text(error!, style: const TextStyle(color: Colors.red)),
                BusyButton(label: 'حفظ الصنف', onPressed: save, busy: busy),
                if (widget.existing != null)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () async {
                            if (!await confirm(
                              context,
                              'حذف الصنف',
                              'هل تريد حذف هذا الصنف؟',
                            )) {
                              return;
                            }
                            if (!context.mounted) return;
                            setState(() => busy = true);
                            try {
                              await Scope.of(context).api.request(
                                'DELETE',
                                '/api/products/${widget.existing!['id']}',
                              );
                              if (context.mounted) {
                                Scope.of(context).changed();
                                Navigator.pop(context, true);
                              }
                            } catch (e) {
                              if (mounted) setState(() => error = '$e');
                            } finally {
                              if (mounted) setState(() => busy = false);
                            }
                          },
                    child: const Text(
                      'حذف الصنف',
                      style: TextStyle(color: Colors.red),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
