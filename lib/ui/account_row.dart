import 'package:flutter/material.dart';
import '../core/api.dart';
import '../core/credit_limit.dart';
import '../core/format.dart';
import '../core/party_search.dart';
import 'account_actions.dart';
import 'theme.dart';
import 'widgets.dart';

/// Identify similar names across loaded pages. Never select by name or phone.
class AccountHints {
  AccountHints(List<Json> rows, String query) : search = PartySearch(query) {
    for (final row in rows) {
      final key = _key(row);
      names[key] = (names[key] ?? 0) + 1;
      final number = _number(row);
      if (number.isNotEmpty) {
        final suffix = (key, _suffix(number));
        endings[suffix] = (endings[suffix] ?? 0) + 1;
      }
    }
  }
  final PartySearch search;
  final names = <String, int>{};
  final endings = <(String, String), int>{};
  String _key(Json p) => PartySearch.normalizedName(
    '${p['name'] ?? ''}',
  ).replaceAll(RegExp(r'[\sـً-ْ]+'), '');
  String _number(Json p) {
    final primary = '${p['phone'] ?? ''}'.trim();
    final other = '${p['alternatePhone'] ?? ''}'.trim();
    final useOther =
        primary.isEmpty ||
        (search.number.isNotEmpty &&
            !search.matchesPhone(primary) &&
            search.matchesPhone(other));
    return digits(useOther ? other : primary).replaceAll(RegExp(r'\D'), '');
  }

  String _suffix(String n) => n.length > 4 ? n.substring(n.length - 4) : n;

  String subtitle(Json row) {
    final nickname = '${row['nickname'] ?? ''}'.trim();
    final key = _key(row);
    final number = _number(row);
    final duplicate = (names[key] ?? 0) > 1;
    final byPhone =
        RegExp(r'\d').hasMatch(search.number) &&
        (search.matchesPhone('${row['phone'] ?? ''}') ||
            search.matchesPhone('${row['alternatePhone'] ?? ''}'));
    return [
      if (nickname.isNotEmpty) nickname,
      if (duplicate || byPhone)
        if (number.isEmpty)
          'بدون رقم'
        else if ((endings[(key, _suffix(number))] ?? 0) > 1)
          number
        else
          'آخر الرقم ${_suffix(number)}',
    ].join(' · ');
  }
}

class AccountRow extends StatelessWidget {
  const AccountRow({
    super.key,
    required this.party,
    required this.subtitle,
    required this.supplier,
    required this.onTap,
    required this.first,
    required this.last,
  });
  final Json party;
  final String subtitle;
  final bool supplier, first, last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final name = '${party['name'] ?? ''}'.trim();
    final value = (party['balance'] as num?) ?? 0;
    final ceiling = creditLimitStatus(
      value,
      supplier ? null : party['creditLimit'],
    );
    final colors = context.deen;
    final status = value == 0
        ? 'الحساب صافٍ'
        : supplier
        ? (value > 0 ? 'علينا للمورد' : 'لنا عند المورد')
        : (value > 0 ? 'عليه دين' : 'له رصيد');
    final ink = value < 0 ? colors.success : colors.text;
    const round = Radius.circular(panelRadius);
    final radii = BorderRadius.vertical(
      top: first ? round : Radius.zero,
      bottom: last ? round : Radius.zero,
    );
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: radii,
        side: BorderSide(color: colors.edge),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 68),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: LayoutBuilder(
            builder: (ctx, box) {
              final large = MediaQuery.textScalerOf(ctx).scale(14) > 18;
              final stacked = large && box.maxWidth < 350;
              final info = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: appText(15, weight: FontWeight.w900)),
                  if (subtitle.isNotEmpty)
                    Text(subtitle, style: appText(12, color: colors.secondary)),
                  if (ceiling.needsWarning)
                    Text(
                      ceiling.label,
                      style: appText(
                        12,
                        color: ceiling.level == CreditLimitLevel.near
                            ? colors.warm
                            : colors.danger,
                      ),
                    ),
                ],
              );
              final price = FittedBox(
                fit: BoxFit.scaleDown,
                child: amount(value.abs(), size: 17, color: ink),
              );
              final label = Text(
                status,
                style: appText(
                  12,
                  color: value < 0 ? colors.success : colors.secondary,
                ),
              );
              return Row(
                children: [
                  if (!large && box.maxWidth >= 276) ...[
                    ExcludeSemantics(child: AccountInitial(name, size: 33)),
                    const SizedBox(width: 9),
                  ],
                  if (stacked)
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          info,
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            spacing: 6,
                            children: [label, price],
                          ),
                        ],
                      ),
                    )
                  else ...[
                    Expanded(child: info),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth * .36),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [price, label],
                      ),
                    ),
                  ],
                  const SizedBox(width: 3),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: colors.muted,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
