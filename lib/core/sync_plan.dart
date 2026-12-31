typedef SyncRow = Map<String, dynamic>;

/// Entity IDs identify relationships. Operation IDs identify immutable requests.
/// Legacy queues already carry both, so no data migration is required.
class SyncPlan {
  static const parties = {'/api/customers', '/api/suppliers'};

  static bool references(Map body, Map mutation) {
    final id = mutation['entityId'];
    if (id == null) return false;
    if (parties.contains(mutation['collection'])) {
      return body['partyId'] == id && mutation['method'] == 'POST';
    }
    if (mutation['collection'] != '/api/products') return false;
    return (body['items'] as List? ?? []).whereType<Map>().any(
      (item) => item['productId'] == id,
    );
  }

  static List<SyncRow> order(List<SyncRow> ledger, List<SyncRow> catalog) {
    final rows = [...catalog, ...ledger].indexed.toList()
      ..sort((a, b) {
        final order = '${a.$2['savedAt']}'.compareTo('${b.$2['savedAt']}');
        return order == 0 ? a.$1.compareTo(b.$1) : order;
      });
    // Legacy devices may have moved the clock backwards. An offline create
    // precedes any edit or movement referring to the same client entity.
    final creates = <String, SyncRow>{
      for (final r in catalog)
        if (r['method'] == 'POST' &&
            (parties.contains(r['collection']) ||
                r['collection'] == '/api/products'))
          r['entityId'] as String: r,
    };
    final result = <SyncRow>[];
    final seen = <SyncRow>{};
    void add(SyncRow? r) {
      if (r != null && seen.add(r)) result.add(r);
    }

    for (final (_, r) in rows) {
      if (r['kind'] == 'CatalogMutation') {
        add(creates[r['entityId']]);
      } else {
        final body = r['body'] as Map;
        add(creates[body['partyId']]);
        for (final item in (body['items'] as List? ?? []).whereType<Map>()) {
          add(creates[item['productId']]);
        }
      }
      add(r);
    }
    return result;
  }

  static String? dependency(Map row, Iterable<SyncRow> waiting) {
    for (final other in waiting) {
      if (other['kind'] != 'CatalogMutation') continue;
      if (row['kind'] == 'CatalogMutation'
          ? other['entityId'] == row['entityId'] &&
                other['collection'] == row['collection']
          : references(row['body'] as Map, other)) {
        final body = other['body'] as Map;
        return '${body['name'] ?? other['entityId']}';
      }
    }
    return null;
  }

  static bool hasReplacement(Map row, Iterable<SyncRow> queue) =>
      queue.any((other) => other['replacesOperationId'] == row['operationId']);
}
