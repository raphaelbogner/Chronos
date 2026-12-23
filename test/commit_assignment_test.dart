import 'package:chronos/logic/commit_assignment.dart';
import 'package:chronos/logic/worklog_builder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DateTime at(int h, [int m = 0, int day = 5, int s = 0]) => DateTime(2026, 5, day, h, m, s);
  TicketCommit commit(String ticket, DateTime when) => TicketCommit(at: when, ticket: ticket);

  List<String> assign(List<WorkWindow> pieces, List<TicketCommit> commits) => [
        for (final w in assignWorkToCommits(pieces, commits))
          '${w.start.hour}:${w.start.minute}-${w.end.hour}:${w.end.minute} ${w.ticket}'
      ];

  final workday = [WorkWindow(at(8), at(16))];

  test('time before a commit belongs to that commit', () {
    expect(assign(workday, [commit('A-1', at(10)), commit('B-1', at(12))]), ['8:0-10:0 A-1', '10:0-16:0 B-1']);
  });

  test('the first commit of the day beats the ticket from yesterday', () {
    expect(assign(workday, [commit('OLD-1', at(15, 0, 4)), commit('A-1', at(10))]), ['8:0-16:0 A-1']);
  });

  test('several commits on one ticket stay one entry', () {
    expect(assign(workday, [commit('A-1', at(9)), commit('A-1', at(10)), commit('B-1', at(11))]),
        ['8:0-10:0 A-1', '10:0-16:0 B-1']);
  });

  test('a commit during a meeting or after work still counts for the time before', () {
    final pieces = [WorkWindow(at(8), at(10)), WorkWindow(at(11), at(16))];
    expect(assign(pieces, [commit('A-1', at(10, 30)), commit('B-1', at(17))]), ['8:0-10:0 A-1', '11:0-16:0 B-1']);
  });

  test('days without commits keep the last ticket, or take the next one', () {
    expect(assign(workday, [commit('OLD-1', at(15, 0, 4)), commit('NEW-1', at(9, 0, 6))]), ['8:0-16:0 OLD-1']);
    expect(assign(workday, [commit('NEW-1', at(9, 0, 6))]), ['8:0-16:0 NEW-1']);
    expect(assign(workday, []), ['8:0-16:0 null']);
  });

  test('only days without own commits are marked as guessed', () {
    bool guessed(List<TicketCommit> commits) => assignWorkToCommits(workday, commits).single.fromOtherDay;
    expect(guessed([commit('OLD-1', at(15, 0, 4))]), isTrue);
    expect(guessed([commit('A-1', at(7))]), isFalse); // vor Arbeitsbeginn, aber am selben Tag
    expect(guessed([commit('A-1', at(18))]), isFalse);
  });

  test('commits seconds apart do not create entries below one minute', () {
    final commits = [commit('A-1', at(10)), commit('B-1', at(10, 0, 5, 20)), commit('C-1', at(12))];
    final result = assignWorkToCommits(workday, commits);
    expect(result.map((w) => w.ticket), ['A-1', 'C-1']);
    expect(result.first.end, result.last.start);
  });
}
