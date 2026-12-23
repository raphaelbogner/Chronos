import 'dart:convert';

import 'package:chronos/logic/review_groups.dart';
import 'package:chronos/logic/worklog_builder.dart';
import 'package:chronos/logic/worklog_plan.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime _at(int h, [int m = 0]) => DateTime(2026, 5, 4, h, m);

DraftLog _work(int from, int to, {String ticket = 'DEV-1', String? question}) =>
    DraftLog(start: _at(from), end: _at(to), issueKey: ticket, note: 'Arbeit', question: question);

DraftLog _meeting(DateTime start, DateTime end, {String title = 'Daily'}) =>
    DraftLog(start: start, end: end, issueKey: 'MEET-1', note: 'Meeting – $title', meetingTitle: title);

List<String> _times(WorklogPlan plan) =>
    [for (final d in plan.drafts) '${d.start.hour}:${d.start.minute}-${d.end.hour}:${d.end.minute} ${d.issueKey}'];

void main() {
  test('chosen and confirmed tickets survive recalculating', () {
    List<DraftLog> calculated() => [_work(8, 10, question: '?'), _work(10, 12, question: '?')];
    final plan = WorklogPlan()..replace(calculated());
    plan
      ..setTicket([plan.drafts[0]], 'DEV-2')
      ..setTicket([plan.drafts[0]], 'DEV-3')
      ..confirm([plan.drafts[1]]);

    final again = calculated()..forEach(plan.applyChoices);
    expect(again.map((d) => (d.issueKey, d.question)), [('DEV-3', null), ('DEV-1', null)]);

    plan.setTicket([plan.drafts[0]], 'DEV-1'); // bewusst das berechnete Ticket
    final back = calculated()..forEach(plan.applyChoices);
    expect(back.map((d) => (d.issueKey, d.question)), [('DEV-1', null), ('DEV-1', null)]);
  });

  test('a skipped appointment is cut into the work around it', () {
    final skipped = _meeting(_at(9, 30), _at(13), title: 'Skill-Workshop');
    final pause = DraftLog(start: _at(11), end: _at(12), issueKey: '', note: 'Pause', isPause: true);
    final plan = WorklogPlan()
      ..replace([_work(8, 10), _work(10, 11, ticket: 'DEV-2'), pause, _work(12, 16)], skipped: [skipped]);
    expect(plan.openSkipped, hasLength(1));

    plan.countAsMeeting({'Skill-Workshop'});
    const expected = ['8:0-9:30 DEV-1', '9:30-11:0 MEET-1', '11:0-12:0 ', '12:0-13:0 MEET-1', '13:0-16:0 DEV-1'];
    expect(_times(plan), expected);
    expect(plan.openSkipped, isEmpty);
    plan.resetAll();
    expect(_times(plan), expected);
  });

  test('booked work is not cut', () {
    final plan = WorklogPlan()
      ..replace([_work(8, 10)..deltaState = DeltaState.duplicate], skipped: [_meeting(_at(9), _at(10))]);
    expect(plan.openSkipped, isEmpty);
    plan.countAsMeeting({'Daily'});
    expect(_times(plan), ['8:0-10:0 DEV-1']);
  });

  test('the automatic text follows the ticket, own text stays', () {
    final plan = WorklogPlan()..replace([_work(8, 10), _work(10, 12)..note = 'Login gebaut']);
    plan
      ..addSummaries({'DEV-1': 'Alt', 'DEV-2': 'Neu | Teil 2'})
      ..setTicket(plan.drafts, 'DEV-2');
    expect(plan.drafts.map((d) => d.note), ['Arbeit – Neu | Teil 2', 'Login gebaut']);
    expect(plan.drafts.map((d) => d.jiraComment), ['', 'Login gebaut']);
  });

  test('Jira gets every own text', () {
    String commentFor(String note) => (_work(8, 9)
          ..note = note
          ..titleDecided = true)
        .jiraComment;
    expect(commentFor('Arbeit an der Suche'), 'Arbeit an der Suche');
    expect(commentFor('Arbeit – Titel | Meeting – Daily'), 'Meeting – Daily');
    expect(commentFor('Arbeit – A | Arbeit – B'), '');
  });

  test('everything is the same after saving and loading', () {
    final plan = WorklogPlan()
      ..replace(
        [_work(8, 10, question: '?')..ticketSuggestions = ['DEV-9'], _meeting(_at(10), _at(11))],
        skipped: [_meeting(_at(8), _at(9), title: 'Skill')],
      )
      ..addSummaries({'DEV-5': 'Fünf'});
    plan.setTicket([plan.drafts[0]], 'DEV-5');

    final json = jsonEncode(plan.toJson());
    final loaded = WorklogPlan()..restore(jsonDecode(json) as Map<String, dynamic>);
    expect(jsonEncode(loaded.toJson()), json);
    expect(loaded.openSkipped, hasLength(1));
    loaded.resetAll();
    expect(loaded.drafts.first.issueKey, 'DEV-5');
  });

  test('groups put the most time first and leave out booked entries', () {
    final drafts = [
      _meeting(_at(8), _at(9), title: 'Review'),
      _meeting(_at(9), _at(10)),
      _meeting(_at(10), _at(11)),
      _meeting(_at(11), _at(12), title: 'Fertig')..deltaState = DeltaState.duplicate,
      _work(12, 13),
    ];
    expect(groupMeetings(drafts).map((g) => (g.key, g.entries.length)), [('Daily', 2), ('Review', 1)]);
    expect(groupWork(drafts).map((g) => g.key), ['DEV-1']);
  });
}
