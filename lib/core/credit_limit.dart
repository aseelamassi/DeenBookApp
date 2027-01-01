import 'financial.dart';

/// Advisory customer debt threshold. Null or zero means an unlimited account.
/// These values are display-only; the backend never blocks a transaction.
enum CreditLimitLevel { unlimited, normal, near, exceeded }

class CreditLimitStatus {
  const CreditLimitStatus({
    required this.limit,
    required this.debt,
    required this.level,
  });

  final double? limit;
  final double debt;
  final CreditLimitLevel level;

  double get used => debt > 0 ? debt : 0;
  double get remaining => limit == null
      ? 0
      : (amountCents(limit) - amountCents(used)).clamp(0, amountCents(limit)) /
            100;
  double get excess => limit == null
      ? 0
      : (amountCents(used) - amountCents(limit)).clamp(0, double.infinity) /
            100;
  int get percent => limit == null ? 0 : (used / limit! * 100).round();
  double get progress =>
      limit == null ? 0 : (used / limit!).clamp(0, 1).toDouble();
  bool get needsWarning =>
      level == CreditLimitLevel.near || level == CreditLimitLevel.exceeded;
  String get label => switch (level) {
    CreditLimitLevel.unlimited => 'بدون حدّ للدين',
    CreditLimitLevel.normal => 'ضمن حدّ الدين',
    CreditLimitLevel.near => 'اقترب من الحدّ',
    CreditLimitLevel.exceeded =>
      excess > 0 ? 'تجاوز حدّ الدين' : 'بلغ حدّ الدين',
  };
}

CreditLimitStatus creditLimitStatus(num balance, dynamic rawLimit) {
  final limit = rawLimit is num
      ? rawLimit.toDouble()
      : double.tryParse('$rawLimit');
  final debt = amountCents(balance);
  if (limit == null || !limit.isFinite || amountCents(limit) <= 0) {
    return CreditLimitStatus(
      limit: null,
      debt: debt / 100,
      level: CreditLimitLevel.unlimited,
    );
  }
  final ceiling = amountCents(limit);
  return CreditLimitStatus(
    limit: ceiling / 100,
    debt: debt / 100,
    level: debt >= ceiling
        ? CreditLimitLevel.exceeded
        : debt * 5 >= ceiling * 4
        ? CreditLimitLevel.near
        : CreditLimitLevel.normal,
  );
}
