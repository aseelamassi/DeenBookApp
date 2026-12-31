import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import '../tool/phase2_review.dart';

void main() {
  test('classifies six synthetic accounts without mutating the source', () {
    final data =
        jsonDecode(File('tool/phase2_sample.json').readAsStringSync()) as List;
    final original = jsonEncode(data);
    final results = data.cast<Row>().map(reviewAccount).toList();
    expect(results.map((r) => r['flags']), [
      ['matched'],
      ['balance_mismatch'],
      ['pending_balance'],
      ['recorded_still_queued'],
      ['rejected'],
      ['review_distinct_payments'],
    ]);
    expect(results[1]['difference'], 20);
    expect(results[2]['expectedBalance'], 70);
    expect(results[3]['expectedBalance'], 70);
    expect(results[4]['expectedBalance'], 100);
    expect(results[5]['expectedBalance'], 40);
    expect(results[5]['manualReview'].single['operationIds'], ['one', 'two']);
    expect(jsonEncode(data), original);
  });
  test('refuses to blend different parties and marks incomplete extracts', () {
    final s = <String, dynamic>{
      'partyId': 'p',
      'serverBalance': 10,
      'deviceBalance': 10,
      'entries': [],
      'outbox': [],
    };
    expect(reviewAccount(s)['flags'], ['incomplete']);
    s['entries'] = [
      {'partyId': 'other', 'operationId': 'x', 'amount': 10},
    ];
    expect(() => reviewAccount(s), throwsFormatException);
  });
}
