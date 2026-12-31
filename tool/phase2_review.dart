import 'dart:convert';
import 'dart:io';

import 'package:deenbook/core/financial.dart';
import 'package:deenbook/core/offline_projection.dart';

typedef Row = Map<String, dynamic>;

/// Read-only audit of a single account at a single cut-off. No connection,
/// storage writes, matching by names, or automatic resolution of payments.
Row reviewAccount(Row sample) {
  final id = sample['partyId'];
  if (id is! String ||
      id.isEmpty ||
      sample['deviceBalance'] is! num ||
      sample['serverBalance'] is! num ||
      sample['entries'] is! List ||
      sample['outbox'] is! List) {
    throw const FormatException('بيانات العينة غير مكتملة');
  }
  final server = (sample['entries'] as List).cast<Row>();
  final outbox = (sample['outbox'] as List).cast<Row>();
  if (outbox.any((r) => r['body'] is! Map)) {
    throw const FormatException('بيانات العملية المحلية غير مكتملة');
  }
  final pending = OfflineProjection.pendingEntries(outbox);
  final confirmed = amountCents(sample['serverBalance']);
  final device = amountCents(sample['deviceBalance']);
  final unmatched = OfflineProjection.unmatched(pending, server);
  final expected = confirmed + OfflineProjection.partyDeltaCents(id, unmatched);
  final submittedIds = server.map((e) => e['operationId']).toSet();
  final flags = <String>{};
  final candidates = <Row>[];
  final payments = <(int, String), List<(DateTime, String)>>{};
  final seen = <String>{};
  for (final e in [...server, ...unmatched]) {
    if (e['partyId'] != id ||
        e['operationId'] is! String ||
        (e['operationId'] as String).isEmpty ||
        e['amount'] is! num) {
      throw const FormatException('تأكد من الحساب ومعرّفات العمليات والمبالغ');
    }
    final operation = e['operationId'] as String;
    if (!seen.add(operation)) flags.add('repeated_id');
    if (e['kind'] != 'Payment' ||
        e['voidedAt'] != null ||
        e['pendingConfirmation'] == true ||
        e['offlineBlocked'] == true) {
      continue;
    }
    final time = DateTime.tryParse('${e['occurredAt']}');
    if (time == null) {
      flags.add('missing_timestamp');
      continue;
    }
    final key = (amountCents(e['amount']), '${e['method'] ?? ''}');
    final group = payments.putIfAbsent(key, () => []);
    // A short interval is a review signal only. Two genuine payments may match.
    for (final other in group) {
      if (other.$2 != operation &&
          time.difference(other.$1).abs() <= const Duration(minutes: 2)) {
        candidates.add({
          'operationIds': [other.$2, operation],
        });
        flags.add('review_distinct_payments');
      }
    }
    group.add((time, operation));
  }
  if (pending.any((e) => e['partyId'] != id)) {
    throw const FormatException('الملف يحتوي على حركات لحساب مختلف');
  }
  if (pending.any((e) => submittedIds.contains(e['operationId']))) {
    flags.add('recorded_still_queued');
  }
  if (unmatched.any((e) => e['offlineBlocked'] == true)) flags.add('rejected');
  if (expected != confirmed) flags.add('pending_balance');
  if (device != expected) flags.add('balance_mismatch');
  if (sample['complete'] != true) flags.add('incomplete');
  return {
    'partyId': id,
    'expectedBalance': expected / 100,
    'difference': (device - expected) / 100,
    'flags': flags.isEmpty ? ['matched'] : flags.toList(),
    'manualReview': candidates,
  };
}

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('dart tool/phase2_review.dart <sample.json>');
    exitCode = 64;
    return;
  }
  try {
    final examples = jsonDecode(File(args.single).readAsStringSync()) as List;
    final report = examples.cast<Row>().map(reviewAccount).toList();
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(report));
  } on Object {
    stderr.writeln('تعذر فحص الملف. تحقق من بنية العينة والمعرّفات والمبالغ.');
    exitCode = 65;
  }
}
