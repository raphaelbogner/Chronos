import 'package:chronos/logic/date_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ISO week numbers around the turn of the year', () {
    expect(isoWeekNumber(DateTime(2026, 5, 4)), 19);
    expect(isoWeekNumber(DateTime(2026, 12, 31)), 53);
    expect(isoWeekNumber(DateTime(2027, 1, 3)), 53);
    expect(isoWeekNumber(DateTime(2027, 1, 4)), 1);
    expect(isoWeekNumber(DateTime(2024, 12, 30)), 1);
  });

  test('weeks start on Monday, also across daylight saving', () {
    expect(mondayOf(DateTime(2026, 3, 29)), DateTime(2026, 3, 23));
    expect(mondayOf(DateTime(2026, 5, 4)), DateTime(2026, 5, 4));
  });
}
