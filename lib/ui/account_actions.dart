import 'package:flutter/material.dart';
import 'theme.dart';

/// Customer and supplier accounts have the same action order in RTL.
/// Each row grows to the height of the longer label on narrow devices.
class AccountActions extends StatelessWidget {
  const AccountActions({
    super.key,
    required this.supplier,
    required this.onAction,
    this.onHistory,
    this.credit = false,
  });
  final bool supplier, credit;
  final ValueChanged<String> onAction;
  final VoidCallback? onHistory;

  @override
  Widget build(BuildContext context) {
    final list = onHistory != null;
    Widget pair(Widget first, Widget second) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: first),
          const SizedBox(width: 9),
          Expanded(child: second),
        ],
      ),
    );
    final returns = OutlinedButton.icon(
      key: ValueKey(
        list
            ? 'accounts-return'
            : supplier
            ? 'supplier-detail-return'
            : 'customer-detail-return',
      ),
      onPressed: () => onAction('Return'),
      icon: const Icon(Icons.keyboard_return_rounded, size: 18),
      label: Text(
        supplier ? 'إرجاع للمورد' : 'إرجاع بضاعة',
        textAlign: TextAlign.center,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        pair(
          FilledButton.icon(
            key: const Key('account-invoice'),
            onPressed: () => onAction(supplier ? 'Purchase' : 'Debt'),
            icon: const Icon(Icons.add_rounded, size: 19),
            label: Text(
              supplier
                  ? 'فاتورة شراء'
                  : credit
                  ? 'شراء من الرصيد'
                  : 'تسجيل دين',
              textAlign: TextAlign.center,
            ),
          ),
          OutlinedButton(
            key: const Key('account-payment'),
            onPressed: () => onAction('Payment'),
            child: Text(
              supplier
                  ? 'دفع للمورد'
                  : credit
                  ? 'زيادة الرصيد'
                  : 'قبض دفعة',
              textAlign: TextAlign.center,
            ),
          ),
        ),
        const SizedBox(height: 9),
        if (list)
          pair(
            returns,
            OutlinedButton(
              key: const Key('account-history'),
              onPressed: onHistory,
              child: Text(
                supplier ? 'كشف الموردين' : 'كشف الزبائن',
                textAlign: TextAlign.center,
              ),
            ),
          )
        else
          returns,
      ],
    );
  }
}

class AccountInitial extends StatelessWidget {
  const AccountInitial(this.name, {super.key, this.size = 38});
  final String name;
  final double size;
  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: size / 2,
    backgroundColor: context.deen.soft,
    foregroundColor: context.deen.primary,
    child: Text(
      name.trim().isEmpty ? '؟' : name.trim().characters.first,
      style: appText(
        size * .44,
        weight: FontWeight.w900,
        color: context.deen.primary,
      ),
    ),
  );
}
