import 'financial.dart';

/// Deterministic, read-only presentation of locally durable financial entries.
/// These entries are NOT server-confirmed. The operationId travels unchanged
/// on every retry; never fabricate a server entry ID.
class OfflineProjection {
  static Map<String, dynamic> entry(Map<String, dynamic> body) {
    return {
      ...body,
      'id': 'local:${body['operationId']}',
      'delta': entryDeltaCents(body) / 100,
      'offlinePending': true,
      'createdByName': 'محفوظ محليًا — بانتظار المزامنة',
      'occurredAt':
          body['occurredAt'] ?? DateTime.now().toUtc().toIso8601String(),
      'items': body['items'] ?? [],
    };
  }

  static List<Map<String, dynamic>> pendingEntries(
    List<Map<String, dynamic>> outbox,
  ) => [
    for (final record in outbox)
      if (record['body'] is Map)
        {
          ...entry(Map<String, dynamic>.from(record['body'] as Map)),
          if (record['blocked'] == true) ...{
            'offlineBlocked': true,
            // A rejected operation is retained for review, but must not be
            // presented as an accepted financial balance adjustment.
            'delta': 0.0,
          },
        },
  ];

  /// Never infer duplicate payments from their monetary value.
  /// A server row may have been downloaded before the POST response arrived.
  static List<Map<String, dynamic>> unmatched(
    List<Map<String, dynamic>> pending,
    Iterable<Map> recorded, {
    String? partyId,
  }) {
    final seen = <(String, String)>{
      for (final e in recorded)
        if (e['operationId'] != null && e['offlinePending'] != true)
          ('${e['partyId'] ?? partyId}', '${e['operationId']}'),
    };
    return pending.where((e) {
      final id = '${e['operationId'] ?? ''}';
      return id.isEmpty || seen.add(('${e['partyId']}', id));
    }).toList();
  }

  static int partyDeltaCents(
    String partyId,
    List<Map<String, dynamic>> pending,
  ) => pending
      .where((e) => '${e['partyId']}' == partyId)
      .fold<int>(0, (total, e) => total + entryDeltaCents(e));

  static num partyDelta(String partyId, List<Map<String, dynamic>> pending) =>
      partyDeltaCents(partyId, pending) / 100;

  static Map<String, dynamic> party(
    Map<String, dynamic> base,
    List<Map<String, dynamic>> pending,
  ) {
    final local = pending.where((e) => e['partyId'] == base['id']).toList();
    final confirmed = amountCents(base['confirmedBalance'] ?? base['balance']);
    return {
      ...base,
      if (local.isNotEmpty) ...{
        'confirmedBalance': confirmed / 100,
        'localPendingCount': local.length,
      },
      'balance': (confirmed + partyDeltaCents('${base['id']}', local)) / 100,
    };
  }

  static bool isInsideDate(
    Map<String, dynamic> entry,
    Map<String, dynamic>? query,
  ) {
    if (query == null) return true;
    final timestamp = DateTime.tryParse('${entry['occurredAt'] ?? ''}');
    if (timestamp == null) return true;
    final from = DateTime.tryParse('${query['from'] ?? ''}');
    final to = DateTime.tryParse('${query['to'] ?? ''}');
    if (from != null && timestamp.isBefore(from)) return false;
    if (to != null && !timestamp.isBefore(to)) return false;
    return true;
  }

  static Map<String, dynamic> transactionList(
    Map<String, dynamic> base,
    List<Map<String, dynamic>> pending,
    Map<String, dynamic>? query,
    Map<String, String> partyKinds,
  ) {
    final selected = pending.where((e) {
      if (!isInsideDate(e, query)) return false;
      if (query?['kind'] != null && '${query!['kind']}' != '${e['kind']}') {
        return false;
      }
      if (query?['partyId'] != null &&
          '${query!['partyId']}' != '${e['partyId']}') {
        return false;
      }
      if (query?['pending'] != null &&
          (e['pendingConfirmation'] == true) != query!['pending']) {
        return false;
      }
      final selectedKind = '${query?['partyKind'] ?? ''}';
      if (selectedKind.isNotEmpty) {
        final actual =
            partyKinds['${e['partyId']}'] ??
            (e['kind'] == 'Purchase'
                ? 'Supplier'
                : e['kind'] == 'Debt'
                ? 'Customer'
                : '');
        if (actual != selectedKind) return false;
      }
      return true;
    }).toList();
    final normal = (base['items'] as List? ?? [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final added = unmatched(
      selected,
      normal,
      partyId: query?['partyId']?.toString(),
    );
    final page = (query?['page'] as num?)?.toInt() ?? 1;
    final size = (query?['size'] as num?)?.toInt() ?? 30;
    final fromIndex = base['offlinePartial'] == true;
    final combined = [
      ...(page == 1 || fromIndex ? added.reversed : <Map<String, dynamic>>[]),
      ...normal,
    ];
    return {
      ...base,
      'items': fromIndex
          ? combined.skip((page - 1) * size).take(size).toList()
          : combined,
      'total': (base['total'] as num? ?? normal.length).toInt() + added.length,
      'localPendingCount': added.length,
    };
  }

  static Map<String, dynamic> statement(
    Map<String, dynamic> base,
    String partyId,
    List<Map<String, dynamic>> pending,
    Map<String, dynamic>? query,
  ) {
    final entries = (base['entries'] as List? ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final local = unmatched(
      pending,
      entries,
      partyId: partyId,
    ).where((e) => '${e['partyId']}' == partyId).toList();
    final added = local.where((e) => isInsideDate(e, query)).toList();
    final original = base['party'] is Map
        ? Map<String, dynamic>.from(base['party'] as Map)
        : null;
    final current =
        original?['balance'] ??
        base['currentBalance'] ??
        base['balance'] ??
        base['closingBalance'];
    final closing = base['closingBalance'];
    // The card reflects the entire account, the period reflects only its rows.
    final combined = [...entries, ...added];
    if (added.isNotEmpty) {
      // Preserve server order for equal timestamps (including its tie breakers).
      final ordered = combined.indexed.toList()
        ..sort((a, b) {
          final left = DateTime.tryParse('${a.$2['occurredAt']}');
          final right = DateTime.tryParse('${b.$2['occurredAt']}');
          final order = left == null
              ? (right == null ? 0 : 1)
              : (right == null ? -1 : left.compareTo(right));
          return order == 0 ? a.$1.compareTo(b.$1) : order;
        });
      combined.setAll(0, ordered.map((row) => row.$2));
    }
    return {
      ...base,
      if (original != null) 'party': party(original, local),
      'entries': combined,
      if (current != null)
        'currentBalance':
            (amountCents(current) + partyDeltaCents(partyId, local)) / 100,
      'closingBalance': closing == null
          ? null
          : (amountCents(closing) + partyDeltaCents(partyId, added)) / 100,
      'localPendingCount': added.length,
    };
  }
}
