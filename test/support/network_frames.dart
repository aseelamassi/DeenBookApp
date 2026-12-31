import 'package:flutter_test/flutter_test.dart';

/// Some tests initialize Dio in runAsync. Let the real event queue advance
/// between simulated frames before waiting for animations to stop.
Future<void> pumpNetwork(WidgetTester tester) async {
  for (var frame = 0; frame < 18; frame++) {
    await tester.pump(const Duration(milliseconds: 12));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.pumpAndSettle();
}
