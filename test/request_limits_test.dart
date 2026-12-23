import 'package:chronos/services/request_limits.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only rejected requests are repeated, and not forever', () {
    expect(retryDelay(429, '7', 0), const Duration(seconds: 7));
    expect(retryDelay(429, null, 2), const Duration(seconds: 8));
    expect(retryDelay(429, '99999', 0), const Duration(seconds: 120));
    expect(retryDelay(429, '7', 6), isNull);
    for (final status in [200, 201, 400, 500, 503]) {
      expect(retryDelay(status, '7', 0), isNull);
    }
  });

  test('mapParallel keeps the order and the limit', () async {
    var running = 0, most = 0;
    final result = await mapParallel([for (var i = 0; i < 20; i++) i], 5, (i) async {
      if (++running > most) most = running;
      await Future<void>.delayed(Duration(milliseconds: 20 - i));
      running--;
      return i * 2;
    });
    expect(result, [for (var i = 0; i < 20; i++) i * 2]);
    expect(most, 5);
  });

  test('mapParallel stops after an error', () async {
    var started = 0;
    final all = mapParallel([for (var i = 0; i < 100; i++) i], 5, (i) async {
      started++;
      await Future<void>.delayed(const Duration(milliseconds: 1));
      throw StateError('kaputt');
    });
    await expectLater(all, throwsStateError);
    expect(started, 5);
  });
}
