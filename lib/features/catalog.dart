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
import '../ui/account_row.dart';
import '../core/weight_pricing.dart';
import '../core/voice_command.dart';
import 'transaction.dart';
import 'reports.dart';
import '../ui/account_actions.dart';

class _AccountPhone extends StatelessWidget {
  const _AccountPhone(this.number, {this.international = false, this.label});
  final String number;
  final bool international;
  final String? label;
  @override
  Widget build(BuildContext context) {
    final display = international
        ? (internationalContactPhone(number) ?? number)
        : number;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: () async {
          try {
            await Clipboard.setData(ClipboardData(text: display));
            if (context.mounted) message(context, 'تم نسخ الرقم');
          } catch (_) {
            if (context.mounted) message(context, 'تعذّر نسخ الرقم');
          }
        },
        icon: const Icon(Icons.copy_outlined, size: 15),
        label: Wrap(
          spacing: 5,
          children: [
            if (label != null) Text(label!),
            Text(display, textDirection: TextDirection.ltr),
          ],
        ),
      ),
    );
  }
}

// Only show the second balance on request. A new local account has no
// confirmed balance, even if its draft has an opening amount.
Widget _balanceBanner(BuildContext context, Json statement, {Key? key}) {
  final value = (statement['party']['balance'] as num?) ?? 0;
  final p = context.deen;
  return Container(
    key: key,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    decoration: BoxDecoration(
      color: value < 0
          ? p.mint
          : value == 0
          ? p.inset
          : p.peach,
      borderRadius: BorderRadius.circular(actionRadius),
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _balanceHeading(context, statement),
              const SizedBox(height: 5),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: amount(
                  value.abs(),
                  size: 27,
                  color: value < 0
                      ? p.success
                      : value == 0
                      ? p.text
                      : p.warm,
                ),
              ),
            ],
          ),
        ),
        Icon(
          Icons.account_balance_wallet_outlined,
          size: 26,
          color: value < 0
              ? p.success
              : value == 0
              ? p.muted
              : p.warm,
        ),
      ],
    ),
  );
}

Widget _balanceHeading(BuildContext context, Json statement) {
  final party = Json.from(statement['party'] as Map);
  final label = Text(
    balanceLabel(party),
    style: appText(12, color: context.deen.secondary),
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
        Icon(
          Icons.info_outline_rounded,
          size: 16,
          color: context.deen.secondary,
        ),
      ],
    ),
  );
}

class CatalogScreen extends StatefulWidget {
  const CatalogScreen({
    super.key,
    required this.mode,
    this.picker = false,
    this.showVoice = true,
    this.revision = 0,
  });
  final String mode;
  final bool picker;
  final bool showVoice;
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
        'balance': 'الأعلى رصيدًا',
        'balanceAsc': 'الأقل رصيدًا',
        'recent': 'آخر حركة',
        'name': 'الاسم',
      }[sort] ??
      'الأعلى رصيدًا';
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
    final lastPage = append
        ? firstPage
        : sameQuery && page > 1
        ? page
        : 1;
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
            'search': query.$2,
            'sort': query.$3,
            if (filter != null) 'filter': filter,
            if (category != null) 'category': category,
            'page': n,
            'size': 30,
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
      if (mounted &&
          id == request &&
          query == _query &&
          (!background || page == 0)) {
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
    if (mounted) load(background: !products);
  }

  Future<void> transact(String kind, [Json? party]) async {
    await open(
      context,
      TransactionScreen(kind: kind, party: party, supplier: supplier),
    );
    if (mounted) load(background: !products);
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
    if (mounted) load(background: !products);
  }

  Future<String?> _sheet(String title, Widget Function(BuildContext) body) {
    _searchFocus.unfocus();
    return showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: context.deen.surface,
      constraints: const BoxConstraints(maxWidth: 480),
      builder: (c) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: appText(18, weight: FontWeight.w900),
                    ),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.pop(c),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              body(c),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _chooseAccount(Json p) async {
    if (widget.picker) return details(p);
    final supplierAccount = supplier;
    final value = (p['balance'] as num?) ?? 0;
    final nick = '${p['nickname'] ?? ''}'.trim();
    final detail = [
      for (final key in [
        if (supplier) 'category',
        'paymentSchedule',
        'lastNote',
      ])
        if ('${p[key] ?? ''}'.trim().isNotEmpty) '${p[key]}',
    ].join(' · ');
    final result = await _sheet(
      '${p['name']}${nick.isEmpty ? '' : ' ($nick)'}',
      (c) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (detail.isNotEmpty)
            Text(detail, style: appText(12, color: c.deen.secondary)),
          for (final key in ['phone', 'alternatePhone'])
            if ('${p[key] ?? ''}'.trim().isNotEmpty)
              _AccountPhone(
                '${p[key]}',
                label: key == 'alternatePhone'
                    ? '${p['alternateContact'] ?? 'رقم إضافي'}'
                    : null,
              ),
          const SizedBox(height: 6),
          _balanceBanner(c, {
            'party': p,
            'unconfirmedParty': p['unconfirmedParty'] == true,
          }),
          if (!supplier)
            CreditLimitGauge(balance: value, creditLimit: p['creditLimit']),
          const SizedBox(height: 14),
          AccountActions(
            supplier: supplier,
            credit: value < 0,
            onAction: (kind) => Navigator.pop(c, kind),
          ),
          const SizedBox(height: 9),
          OutlinedButton.icon(
            key: const Key('open-account-statement'),
            icon: const Icon(Icons.receipt_long_outlined, size: 18),
            onPressed: () => Navigator.pop(c, 'statement'),
            label: const Text('كشف الحساب'),
          ),
          if (supplier)
            TextButton(
              onPressed: () => Navigator.pop(c, 'supplierDetails'),
              child: const Text('تفاصيل المورد'),
            ),
        ],
      ),
    );
    if (!mounted || result == null || supplierAccount != supplier) return;
    if (result == 'supplierDetails') return details(p);
    if (result == 'statement') {
      await open(context, PartyDetail(id: p['id']));
      if (mounted) await load(background: true);
      return;
    }
    await transact(result, p);
  }

  Future<void> _summary() async {
    final stats = overview;
    final result = await _sheet(
      supplier ? 'ملخص الموردين' : 'ملخص الزبائن',
      (c) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            supplier ? 'علينا للموردين' : 'لنا عند الزبائن',
            style: appText(13, color: c.deen.secondary),
          ),
          if (stats?['outstanding'] != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: amount(stats!['outstanding']),
              ),
            )
          else
            const Text('الإجمالي غير متاح الآن'),
          if (stats != null)
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                for (final item in [
                  ('total', 'الكل'),
                  ('owing', supplier ? 'علينا لهم' : 'عليهم دين'),
                  ('credit', supplier ? 'لنا عندهم' : 'لهم رصيد'),
                  ('settled', 'حسابات صافية'),
                ])
                  if (stats[item.$1] != null)
                    Text(
                      '${item.$2}  ${stats[item.$1]}',
                      style: appText(12, color: c.deen.secondary),
                    ),
              ],
            ),
          const SizedBox(height: 16),
          AccountActions(
            supplier: supplier,
            onAction: (v) => Navigator.pop(c, v),
            onHistory: () => Navigator.pop(c, 'history'),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    if (result == 'history') {
      await open(context, HistoryScreen(suppliers: supplier));
      if (mounted) await load(background: true);
    } else {
      await transact(result);
    }
  }

  Map<String, String> get _otherFilters => {
    'settled': 'حسابات صافية',
    'scheduled': supplier ? 'توريد بموعد' : 'لهم موعد دفع',
    if (supplier)
      'today': 'توريد اليوم'
    else
      'creditLimit': 'قرب حدّ الدين أو بلغوه أو تجاوزوه',
  };

  void _apply({
    String? nextFilter,
    String? nextCategory,
    String? nextSort,
    bool clearAll = false,
  }) {
    debounce?.cancel();
    _searchFocus.unfocus();
    setState(() {
      filter = clearAll ? null : nextFilter;
      category = clearAll ? null : nextCategory;
      sort = clearAll ? 'balance' : nextSort ?? sort;
    });
    load();
  }

  Future<void> _moreOptions() async {
    var nextFilter = filter;
    var nextCategory = category;
    var nextSort = sort;
    final categories = <String>{
      ?category,
      for (final value in (overview?['categories'] as List? ?? [])) '$value',
    };
    final sorts = {
      'balance': 'الأعلى رصيدًا',
      if (modern) 'balanceAsc': 'الأقل رصيدًا',
      if (modern) 'recent': 'آخر حركة',
      'name': 'الاسم',
    };
    final choice = await _sheet(
      'خيارات العرض',
      (c) => StatefulBuilder(
        builder: (c, refresh) {
          Widget group(
            String label,
            Map<String?, String> values,
            String? selected,
            ValueChanged<String?> change,
          ) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 8),
              Text(label, style: appText(14, weight: FontWeight.w900)),
              const SizedBox(height: 5),
              Wrap(
                spacing: 7,
                runSpacing: 2,
                children: [
                  for (final v in values.entries)
                    ChoiceChip(
                      label: Text(v.value, softWrap: true),
                      selected: selected == v.key,
                      onSelected: (_) => refresh(() => change(v.key)),
                    ),
                ],
              ),
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              group(
                'الحسابات',
                {null: 'الكل', ..._mainFilters, ..._otherFilters},
                nextFilter,
                (v) => nextFilter = v,
              ),
              if (supplier && categories.isNotEmpty)
                KeyedSubtree(
                  key: const Key('supplier-category-filters'),
                  child: group(
                    'فئة المورد',
                    {null: 'كل الفئات', for (final v in categories) v: v},
                    nextCategory,
                    (v) => nextCategory = v,
                  ),
                ),
              group('ترتيب حسب', sorts, nextSort, (v) => nextSort = v!),
              const SizedBox(height: 15),
              FilledButton(
                onPressed: () => Navigator.pop(c, 'apply'),
                child: const Text('عرض النتائج'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(c, 'reset'),
                child: const Text('إعادة ضبط الخيارات'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || choice == null) return;
    _apply(
      nextFilter: nextFilter,
      nextCategory: nextCategory,
      nextSort: nextSort,
      clearAll: choice == 'reset',
    );
  }

  Map<String, String> get _mainFilters => {
    (supplier ? 'owing' : 'debt'): supplier ? 'علينا لهم' : 'عليهم دين',
    'credit': supplier ? 'لنا عندهم' : 'لهم رصيد',
  };

  Widget _filterBar() {
    final extra =
        category != null ||
        sort != 'balance' ||
        _otherFilters.containsKey(filter);
    final colors = context.deen;
    Widget chip(String label, bool selected, VoidCallback tap, int flex) =>
        Expanded(
          flex: flex,
          child: Semantics(
            selected: selected,
            button: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Material(
                color: selected ? colors.soft : colors.surface,
                shape: RoundedRectangleBorder(
                  side: BorderSide(color: selected ? colors.soft : colors.edge),
                  borderRadius: BorderRadius.circular(11),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: tap,
                  child: Container(
                    alignment: Alignment.center,
                    constraints: const BoxConstraints(minHeight: 40),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3,
                      vertical: 5,
                    ),
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: appText(
                        12,
                        color: selected ? colors.primary : colors.secondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
    return Column(
      children: [
        Row(
          key: Key(
            supplier ? 'supplier-account-filters' : 'customer-account-filters',
          ),
          children: [
            chip('الكل', filter == null && category == null, () => _apply(), 6),
            for (final v in _mainFilters.entries)
              chip(
                v.value,
                filter == v.key,
                () => _apply(nextFilter: v.key, nextCategory: category),
                10,
              ),
            chip('المزيد', extra, _moreOptions, 8),
          ],
        ),
        if (extra)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const Key('clear-view-options'),
              icon: const Icon(Icons.close, size: 17),
              onPressed: () => _apply(clearAll: true),
              label: Text(
                [
                  if (_otherFilters[filter] != null) _otherFilters[filter]!,
                  ?category,
                  if (sort != 'balance') sortLabel,
                ].join(' · '),
              ),
            ),
          ),
      ],
    );
  }

  Widget _searchBox() => TextField(
    key: const Key('catalog-search'),
    controller: search,
    focusNode: _searchFocus,
    onTapAlwaysCalled: true,
    onTap: _onSearchTap,
    style: appText(14),
    textInputAction: TextInputAction.search,
    decoration: InputDecoration(
      hintText: products
          ? 'ابحث عن صنف بالاسم أو الوحدة…'
          : 'ابحث بالاسم أو رقم الجوال',
      prefixIcon: Icon(Icons.search, size: 19, color: context.deen.muted),
      prefixIconConstraints: const BoxConstraints(minWidth: 36),
      contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      suffixIcon: ValueListenableBuilder<TextEditingValue>(
        valueListenable: search,
        builder: (_, v, _) => v.text.isEmpty
            ? const SizedBox.shrink()
            : IconButton(
                tooltip: 'مسح البحث',
                icon: const Icon(Icons.close_rounded, size: 19),
                onPressed: () {
                  debounce?.cancel();
                  search.clear();
                  load();
                },
              ),
      ),
    ),
    onChanged: (_) {
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 350), () => load());
    },
  );

  Widget _accounts() {
    final hints = AccountHints(rows, _loadedQuery?.$2 ?? '');
    return Width(
      child: LayoutBuilder(
        builder: (c, box) {
          final compact =
              box.maxHeight < 410 || MediaQuery.viewInsetsOf(c).bottom > 0;
          final heading = Row(
            children: [
              Expanded(
                child: Text(
                  supplier ? 'حسابات الموردين' : 'حسابات الزبائن',
                  style: appText(17, weight: FontWeight.w900),
                ),
              ),
              if (!supplier && widget.showVoice)
                IconButton(
                  tooltip: 'تسجيل بالصوت',
                  onPressed: () =>
                      open(context, const TransactionScreen(voice: true)),
                  icon: const Icon(Icons.mic_none_rounded, size: 21),
                ),
              TextButton.icon(
                onPressed: add,
                icon: const Icon(Icons.add, size: 17),
                label: Text(supplier ? 'مورد جديد' : 'زبون جديد'),
              ),
            ],
          );
          final controls = Column(
            children: [
              _filterBar(),
              if (!widget.picker)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        busy && rows.isEmpty
                            ? ''
                            : '${search.text.trim().isEmpty && filter == null && category == null ? 'العدد' : 'النتائج'}  $total',
                        style: appText(12, color: context.deen.secondary),
                      ),
                    ),
                    TextButton.icon(
                      key: const Key('account-summary'),
                      onPressed: _summary,
                      icon: const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 18,
                      ),
                      label: const Text('ملخص الحسابات'),
                    ),
                  ],
                )
              else
                const SizedBox(height: 8),
            ],
          );
          final withSearch =
              search.text.isNotEmpty || filter != null || category != null;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                child: Column(
                  children: [
                    if (!compact && !widget.picker) heading,
                    _searchBox(),
                  ],
                ),
              ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: load,
                  child: ListView.builder(
                    controller: _scroll,
                    physics: const AlwaysScrollableScrollPhysics(),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 26),
                    itemCount: rows.length + 2,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return Column(
                          children: [
                            if (compact &&
                                !widget.picker &&
                                MediaQuery.viewInsetsOf(context).bottom == 0)
                              heading,
                            if (!compact ||
                                MediaQuery.viewInsetsOf(context).bottom == 0)
                              controls,
                            if (error != null)
                              Empty(
                                'تعذّر عرض الحسابات',
                                error!,
                                action: OutlinedButton(
                                  onPressed: load,
                                  child: const Text('إعادة المحاولة'),
                                ),
                              ),
                          ],
                        );
                      }
                      if (i <= rows.length) {
                        final p = rows[i - 1];
                        return AccountRow(
                          key: ValueKey('account-row-${p['id']}'),
                          party: p,
                          supplier: supplier,
                          subtitle: hints.subtitle(p),
                          first: i == 1,
                          last: i == rows.length,
                          onTap: () => _chooseAccount(p),
                        );
                      }
                      if (busy) {
                        return const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      if (rows.isEmpty && error == null) {
                        return Empty(
                          'لا توجد نتائج',
                          withSearch
                              ? 'جرّب اسمًا آخر أو اعرض كل الحسابات.'
                              : 'أضف أول ${supplier ? 'مورد' : 'زبون'} لتبدأ.',
                          action: Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 6,
                            children: [
                              if (withSearch)
                                OutlinedButton(
                                  onPressed: () {
                                    search.clear();
                                    _apply(clearAll: true);
                                  },
                                  child: const Text('عرض الكل'),
                                ),
                              OutlinedButton(
                                onPressed: add,
                                child: Text(
                                  supplier ? 'مورد جديد' : 'زبون جديد',
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      if (rows.length < total) {
                        return Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: OutlinedButton(
                            onPressed: () => load(more: true),
                            child: Text('عرض المزيد (${rows.length} / $total)'),
                          ),
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget productCard(Json p) => Surface(
    child: InkWell(
      onTap: () => details(p),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: context.deen.soft,
              border: Border.all(color: context.deen.edge),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              Icons.inventory_2_outlined,
              color: context.deen.warm,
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
                  style: appText(
                    12,
                    color: context.deen.primary,
                    weight: FontWeight.w800,
                  ),
                ),
                Text(
                  '${p['category'] ?? 'عام'} · ${soldByWeight(p) ? '⚖️ بالوزن' : '📦 بالقطعة'}',
                  style: appText(10, color: context.deen.muted),
                ),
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
    final body = !products
        ? _accounts()
        : RefreshIndicator(
            onRefresh: load,
            child: Width(
              child: ListView(
                controller: _scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
                children: [
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: context.deen.soft,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          Icons.inventory_2_outlined,
                          color: context.deen.warm,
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
                              style: appText(11, color: context.deen.muted),
                            ),
                          ],
                        ),
                      ),
                      if (!widget.picker) ...[
                        const SizedBox(width: 8),
                        DesignButton(
                          'صنف جديد',
                          icon: Icons.add,
                          background: context.deen.solid,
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
                  _searchBox(),
                  if (products) ...[
                    const SizedBox(height: 12),
                    DesignChips<String?>(
                      items: {
                        null: 'الكل',
                        for (final c
                            in (overview?['categories'] as List? ?? []))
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
                        color: context.deen.soft,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              size: 19,
                              color: context.deen.secondary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'الفواتير السابقة محفوظة',
                                    style: appText(11, weight: FontWeight.w800),
                                  ),
                                  Text(
                                    'تغيير السعر أو حذف الصنف لا يغيّر الفواتير السابقة.',
                                    style: appText(
                                      11,
                                      color: context.deen.secondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'إخفاء التوضيح',
                              onPressed: () =>
                                  setState(() => showPriceNotice = false),
                              icon: Icon(
                                Icons.close,
                                size: 16,
                                color: context.deen.muted,
                              ),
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
                      search.text.isNotEmpty ||
                              filter != null ||
                              category != null
                          ? 'جرّب اسمًا آخر أو غيّر خيارات البحث.'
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
                  ...rows.map(productCard),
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
      text:
          widget.existing?['creditLimit'] is num &&
              (widget.existing!['creditLimit'] as num) > 0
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
              (modern ||
                  !['alternatePhone', 'alternateContact'].contains(e.key)))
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
                Text(
                  'ابدأ بالاسم. يمكنك إكمال التفاصيل لاحقاً.',
                  style: TextStyle(color: context.deen.muted),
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
                    style: appText(11, color: context.deen.secondary),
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
                  Text(error!, style: TextStyle(color: context.deen.danger)),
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

  Future<Json> load() =>
      Scope.of(context).api.get('/api/parties/${widget.id}/statement');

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
      final result = await session.api.request(
        'POST',
        '/api/transactions/${entry['id']}/void',
        body: {'reason': reason},
      );
      await session.updatePending();
      if (mounted && result is Map && result['queued'] == true) {
        message(context, 'حُفظ طلب الشطب بانتظار اعتماد الخادم.');
      }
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
                      _AccountPhone(
                        '${supplier['phone']}',
                        international: true,
                      ),
                    if ('${supplier['category'] ?? ''}'.isNotEmpty)
                      Text(
                        'فئة التوريد: ${supplier['category']}',
                        style: appText(11, color: context.deen.secondary),
                      ),
                    const SizedBox(height: 10),
                    _balanceBanner(context, statement),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: metric(
                            local ? 'الفواتير المؤكدة' : 'إجمالي الفواتير',
                            totals['invoices'],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: metric(
                            local ? 'الدفعات المؤكدة' : 'إجمالي المدفوع',
                            totals['paid'],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              AccountActions(
                supplier: true,
                onAction: (kind) => action(supplier, kind),
              ),
              const SizedBox(height: 14),
              Surface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            partial ? 'الحركات على الجهاز' : 'سجل الحركات',
                            style: appText(14, weight: FontWeight.w900),
                          ),
                        ),
                        SoftTag('${entries.length}'),
                      ],
                    ),
                    const SizedBox(height: 7),
                    Text(
                      'فواتير الشراء والدفعات والمرتجعات.',
                      style: appText(11, color: context.deen.secondary),
                    ),
                    const SizedBox(height: 12),
                    if (entries.isEmpty)
                      Text(
                        partial
                            ? 'لا توجد حركات محفوظة على هذا الجهاز.'
                            : 'لا توجد حركات مسجلة للمورد بعد.',
                      )
                    else
                      for (final entry in runningStatement(
                        statement,
                      ).reversed) ...[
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
      final saved = await open<bool>(
        context,
        TransactionScreen(
          kind: draft.kind,
          party: draft.party,
          initialVoiceDraft: draft,
        ),
      );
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
    return {
      ...statement,
      'party': current,
      'currentBalance': current['balance'],
    };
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
          title: const Text('تعديل حدّ الدين'),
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
                Navigator.pop(
                  dialogContext,
                  (cents(controller.text) ?? 0) / 100,
                );
              },
              child: const Text('حفظ الحدّ'),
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
      message(context, 'حُفظ حدّ الدين');
    } catch (error) {
      if (mounted) message(context, 'تعذّر حفظ الحدّ: $error');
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
          title: Text(
            data?['party']?['kind'] == 'Supplier'
                ? 'بطاقة حساب مورد'
                : 'بطاقة حساب زبون',
          ),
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
                          collectionAccounts: collectionAccountsFromSettings(
                            Scope.of(context).settings,
                          ),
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
                          collectionAccounts: collectionAccountsFromSettings(
                            Scope.of(context).settings,
                          ),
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
                  padding: const EdgeInsets.all(16),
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
                          for (final key in ['phone', 'alternatePhone'])
                            if ('${data['party'][key] ?? ''}'.isNotEmpty)
                              _AccountPhone(
                                '${data['party'][key]}',
                                international: true,
                                label: key == 'alternatePhone'
                                    ? '${data['party']['alternateContact'] ?? 'هاتف إضافي'}'
                                    : null,
                              ),
                          const SizedBox(height: 8),
                          _balanceBanner(
                            context,
                            data,
                            key: const Key('customer-detail-balance-card'),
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
                                  onPressed: () => _editCreditLimit(
                                    Map<String, dynamic>.from(data['party']),
                                  ),
                                  icon: const Icon(
                                    Icons.edit_outlined,
                                    size: 18,
                                  ),
                                  label: const Text('تعديل حدّ الدين'),
                                ),
                              ),
                          ],
                          if ('${data['party']['paymentSchedule'] ?? ''}'
                              .isNotEmpty)
                            Text(
                              'اتفاق الدفع: ${data['party']['paymentSchedule']}',
                            ),
                        ],
                      ),
                    ),
                    AccountActions(
                      supplier: data['party']['kind'] == 'Supplier',
                      credit: (data['party']['balance'] as num? ?? 0) < 0,
                      onAction: (kind) async {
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
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            range == null
                                ? (partial
                                      ? 'الحركات على الجهاز'
                                      : 'كل الحركات')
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
                          Text(
                            partial && range != null
                                ? 'الحركات على الجهاز'
                                : 'سجل الحركات',
                            style: appText(14, weight: FontWeight.w800),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            data['party']['kind'] == 'Supplier'
                                ? 'فواتير الشراء والدفعات والمرتجعات.'
                                : 'مشتريات الزبون والدفعات المؤكدة والمرتجعات، مع الحفاظ على الحركات المشطوبة في السجل.',
                            style: appText(11, color: context.deen.secondary),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: metric(
                                  data['party']['kind'] == 'Supplier'
                                      ? (local
                                            ? 'الفواتير المؤكدة'
                                            : 'إجمالي الفواتير')
                                      : (local
                                            ? 'المشتريات المؤكدة'
                                            : 'إجمالي المشتريات'),
                                  historyTotals(
                                    (data['entries'] as List)
                                        .map(
                                          (e) => Map<String, dynamic>.from(
                                            e as Map,
                                          ),
                                        )
                                        .toList(),
                                    supplier:
                                        data['party']['kind'] == 'Supplier',
                                  )['invoices'],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: metric(
                                  data['party']['kind'] == 'Supplier' && !local
                                      ? 'مدفوع للمورد'
                                      : 'الدفعات المؤكدة',
                                  historyTotals(
                                    (data['entries'] as List)
                                        .map(
                                          (e) => Map<String, dynamic>.from(
                                            e as Map,
                                          ),
                                        )
                                        .toList(),
                                    supplier:
                                        data['party']['kind'] == 'Supplier',
                                  )[data['party']['kind'] == 'Supplier'
                                      ? 'paid'
                                      : 'received'],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if ((data['entries'] as List).isEmpty)
                      partial
                          ? const Center(
                              child: Text(
                                'لا توجد حركات محفوظة على هذا الجهاز.',
                              ),
                            )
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
                                  onVoid: Scope.of(context).isOwner
                                      ? () async {
                                          final reason = await askVoidReason(
                                            context,
                                          );
                                          if (reason == null ||
                                              !context.mounted) {
                                            return;
                                          }
                                          try {
                                            final session = Scope.of(context);
                                            await session.api.request(
                                              'POST',
                                              '/api/transactions/${e['id']}/void',
                                              body: {'reason': reason},
                                            );
                                            await session.updatePending();
                                            session.changed();
                                            if (mounted) refresh();
                                          } catch (error) {
                                            if (context.mounted) {
                                              message(context, error);
                                            }
                                          }
                                        }
                                      : null,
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
  static const shopCategories = [
    'مواد تموينية وبقوليات',
    'ألبان وأجبان',
    'مكسرات وبزورات',
    'خضار وفواكه',
    'لحوم ودواجن',
    'مخبوزات',
    'منظفات',
    'عام',
  ];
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
          : '${savedValue ?? (k == 'category'
                    ? 'عام'
                    : k == 'unit'
                    ? 'قطعة'
                    : '')}';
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
                Text(
                  'القسم التجاري',
                  style: appText(12, weight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final category in shopCategories)
                      ChoiceChip(
                        label: Text(category),
                        selected: fields['category']!.text == category,
                        onSelected: (_) =>
                            setState(() => fields['category']!.text = category),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'طريقة البيع والتسعير',
                  style: appText(12, weight: FontWeight.w800),
                ),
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
                    if (mode == 'Piece' && fields['unit']!.text == 'كغم') {
                      fields['unit']!.text = 'قطعة';
                    }
                  }),
                ),
                const SizedBox(height: 14),
                field(
                  fields['salePrice']!,
                  pricingMode == 'Weight'
                      ? 'سعر الكيلو الواحد (₪)'
                      : 'سعر القطعة / العبوة (₪)',
                  keyboard: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (v) => (cents(v ?? '') ?? 0) <= 0
                      ? 'أدخل سعر بيع أكبر من صفر'
                      : null,
                ),
                if (pricingMode == 'Weight')
                  Text(
                    'يحسب التطبيق سعر ربع كيلو ونصف كيلو، أو الوزن بالغرام عند البيع بمبلغ محدد.',
                    style: appText(11, color: context.deen.muted),
                  ),
                if (pricingMode == 'Piece') ...[
                  Text(
                    'وحدة البيع',
                    style: appText(12, weight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final unit in [
                        'قطعة',
                        'علبة',
                        'ربطة',
                        'كرتونة',
                        'لتر',
                      ])
                        DesignButton(
                          unit,
                          height: 34,
                          background: fields['unit']!.text == unit
                              ? context.deen.solid
                              : context.deen.page,
                          foreground: fields['unit']!.text == unit
                              ? Colors.white
                              : context.deen.primary,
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
                    if (pricingMode == 'Piece')
                      field(fields['unit']!, 'الوحدة', required: true, max: 30),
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
                  style: appText(11, color: context.deen.muted),
                ),
                const SizedBox(height: 20),
                if (error != null)
                  Text(error!, style: TextStyle(color: context.deen.danger)),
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
                    child: Text(
                      'حذف الصنف',
                      style: TextStyle(color: context.deen.danger),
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
