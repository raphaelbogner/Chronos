import 'package:chronos/logic/draft_editing.dart';
import 'package:chronos/logic/worklog_builder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DateTime at(int h, [int m = 0]) => DateTime(2026, 5, 4, h, m);
  DraftLog log(int from, int to, String key, {bool isPause = false}) =>
      DraftLog(start: at(from), end: at(to), issueKey: key, note: key, isPause: isPause);
  List<String> show(List<DraftLog> logs) =>
      [for (final d in logs) '${d.start.hour}:${d.start.minute}-${d.end.hour}:${d.end.minute} ${d.note}'];

  test('split keeps the calendar title and its suggestions', () {
    final logs = [
      DraftLog(start: at(8), end: at(9), issueKey: 'A-1', note: 'X', originalNote: 'X', titleSuggestions: ['Y'])
    ];
    logs.split(logs.single);
    expect(show(logs), ['8:0-8:30 X', '8:30-9:0 X']);
    expect(logs.every((d) => d.originalNote == 'X' && d.hasOpenTitleSuggestion), isTrue);
  });

  test('merge joins neighbours but never work with a pause', () {
    final logs = [log(8, 9, 'A'), log(9, 10, 'B'), log(10, 11, 'P', isPause: true)];
    logs.merge(logs[1], above: true);
    expect(show(logs), ['8:0-10:0 A | B', '10:0-11:0 P']);
    expect(logs.canMerge(logs[0], above: false), isFalse);
    logs.merge(logs[1], above: true);
    expect(logs, hasLength(2));
  });

  test('changing a time moves adjacent entries along', () {
    final logs = [log(8, 9, 'A'), log(9, 10, 'B'), log(10, 11, 'C')];
    logs.changeTime(logs[1], at(8, 30), at(10, 30));
    expect(show(logs), ['8:0-8:30 A', '8:30-10:30 B', '10:30-11:0 C']);
  });

  test('deleting hands the time to the entry before', () {
    final logs = [log(8, 9, 'A'), log(9, 10, 'B'), log(11, 12, 'C')];
    logs.deleteAndClose(logs[1]);
    expect(show(logs), ['8:0-10:0 A', '11:0-12:0 C']);
    logs.deleteAndClose(logs[1]); // Lücke davor bleibt
    expect(show(logs), ['8:0-10:0 A']);
  });

  test('inserting shifts the next entry', () {
    final logs = [log(8, 9, 'A'), log(9, 10, 'B')];
    logs.insertAndShift(1, DraftLog(start: at(9), end: at(9, 5), issueKey: 'N', note: 'N'));
    expect(show(logs), ['8:0-9:0 A', '9:0-9:5 N', '9:5-10:0 B']);
  });
}
