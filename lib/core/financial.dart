/// Amounts cross the JSON boundary in shekels. All arithmetic uses agorot.
int amountCents(dynamic value) => ((value as num? ?? 0) * 100).round();

bool isRecordedEntry(Map entry) =>
    entry['voidedAt'] == null &&
    entry['queued'] != true &&
    entry['offlinePending'] != true &&
    entry['offlineBlocked'] != true &&
    !'${entry['id'] ?? ''}'.startsWith('local:');

bool isConfirmedEntry(Map entry) =>
    isRecordedEntry(entry) && entry['pendingConfirmation'] != true;

int netCents(Map entry) =>
    amountCents(entry['amount']) - amountCents(entry['discount']);

/// Local, unblocked rows can affect a preview but never confirmed totals.
int entryDeltaCents(Map entry) {
  if (entry['voidedAt'] != null ||
      entry['offlineBlocked'] == true ||
      entry['pendingConfirmation'] == true) {
    return 0;
  }
  if (entry['delta'] is num) return amountCents(entry['delta']);
  return switch (entry['kind']) {
    'Debt' || 'Purchase' => netCents(entry) - amountCents(entry['paidNow']),
    'Payment' || 'Return' => -amountCents(entry['amount']),
    _ => 0,
  };
}

bool canIssuePaymentReceipt(Map entry) =>
    isConfirmedEntry(entry) &&
    entry['kind'] == 'Payment' &&
    entry['offlineLedgerAction'] == null &&
    entry['id'] is String &&
    (entry['id'] as String).trim().isNotEmpty &&
    entry['amount'] is num &&
    amountCents(entry['amount']) > 0;

bool nearCreditLimit(Map party) =>
    amountCents(party['creditLimit']) > 0 &&
    amountCents(party['balance']) * 5 >= amountCents(party['creditLimit']) * 4;
