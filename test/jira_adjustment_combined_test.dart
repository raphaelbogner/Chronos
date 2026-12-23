import 'package:chronos/models/models.dart';
import 'package:chronos/services/jira_adjustment_service.dart';
import 'package:chronos/services/jira_worklog_api.dart';
import 'package:flutter_test/flutter_test.dart';

/// Hält die Worklogs wie Jira im Speicher, um das Endergebnis zu prüfen.
class _InMemoryJira extends JiraWorklogApi {
  _InMemoryJira() : super(baseUrl: 'https://jira.example.com', email: '', apiToken: '');

  final logs = <String, (DateTime, DateTime)>{};
  final comments = <String>[];

  @override
  Future<JiraWorklogResponse> createWorklog({
    required String issueKeyOrId,
    required DateTime started,
    required int timeSpentSeconds,
    String comment = '',
  }) async {
    logs['new${logs.length}'] = (started, started.add(Duration(seconds: timeSpentSeconds)));
    comments.add(comment);
    return JiraWorklogResponse(ok: true);
  }

  @override
  Future<JiraWorklogResponse> updateWorklog({
    required String issueKeyOrId,
    required String worklogId,
    required DateTime started,
    required int timeSpentSeconds,
    String? comment,
  }) async {
    logs[worklogId] = (started, started.add(Duration(seconds: timeSpentSeconds)));
    return JiraWorklogResponse(ok: true);
  }

  @override
  Future<bool> deleteWorklog({required String issueKeyOrId, required String worklogId}) async =>
      logs.remove(worklogId) != null;
}

DateTime t(int h, [int m = 0]) => DateTime(2026, 5, 4, h, m);

void main() {
  late _InMemoryJira jira;

  Future<List<String>> adjust(
    List<(DateTime, DateTime)> logs, {
    required DateTime start,
    required DateTime end,
    List<TimeRange> pauses = const [],
  }) async {
    final worklogs = <JiraWorklog>[];
    for (final (i, (s, e)) in logs.indexed) {
      jira.logs['$i'] = (s, e);
      worklogs.add(JiraWorklog(
        id: '$i',
        issueKey: 'A-1',
        authorAccountId: 'me',
        started: s,
        timeSpent: e.difference(s),
        comment: 'Notiz',
      ));
    }
    final service = JiraAdjustmentService(jira);
    return service.applyPlan(service.generatePlan(
      date: t(0),
      timetacRows: [
        TimetacRow(
          description: '',
          date: t(0),
          start: start,
          end: end,
          duration: end.difference(start),
          pauseTotal: pauses.fold(Duration.zero, (sum, p) => sum + p.duration),
          pauses: pauses,
        ),
      ],
      jiraWorklogs: worklogs,
    ));
  }

  List<(DateTime, DateTime)> result() => jira.logs.values.toList()..sort((a, b) => a.$1.compareTo(b.$1));

  setUp(() => jira = _InMemoryJira());

  test('two pauses and a new end in one worklog do not book time twice', () async {
    final results = await adjust(
      [(t(8), t(17))],
      start: t(8),
      end: t(16),
      pauses: [TimeRange(t(10), t(10, 15)), TimeRange(t(12), t(12, 30))],
    );

    expect(results, everyElement(startsWith('✓')));
    expect(result(), [(t(8), t(10)), (t(10, 15), t(12)), (t(12, 30), t(16))]);
    expect(jira.comments, everyElement('Notiz'));
  });

  test('a new start survives splitting at a pause', () async {
    await adjust([(t(9), t(16))], start: t(8), end: t(16), pauses: [TimeRange(t(12), t(12, 30))]);
    expect(result(), [(t(8), t(12)), (t(12, 30), t(16))]);
  });

  test('extending the end leaves out a pause in the added time', () async {
    await adjust([(t(8), t(11))], start: t(8), end: t(16), pauses: [TimeRange(t(12), t(12, 30))]);
    expect(result(), [(t(8), t(12)), (t(12, 30), t(16))]);
  });

  test('an entry completely before work is reported, not written with negative time', () async {
    final results = await adjust([(t(6), t(7)), (t(8), t(16))], start: t(8), end: t(16));
    expect(results.first, startsWith('✗'));
    expect(jira.logs['0'], (t(6), t(7)));
  });
}
