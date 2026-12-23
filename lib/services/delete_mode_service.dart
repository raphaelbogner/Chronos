import 'package:intl/intl.dart';
import 'jira_api.dart';
import 'jira_worklog_api.dart';
import 'request_limits.dart';

class DeleteModeService {
  DeleteModeService({
    required this.jiraApi,
    required this.worklogApi,
    required this.currentUserAccountId,
  });

  final JiraApi jiraApi;
  final JiraWorklogApi worklogApi;
  final String currentUserAccountId;

  /// Holt alle Worklogs des eingeloggten Users in einem gewissen Zeitraum.
  /// Gibt eine Map zurück: Datum (yyyy-MM-dd) -> Liste von JiraWorklog
  Future<Map<String, List<JiraWorklog>>> fetchWorklogsForPeriod(DateTime start, DateTime end) async {
    final logs = await fetchMyWorklogs(from: start, to: end);

    final result = <String, List<JiraWorklog>>{};
    for (final w in logs) {
      result.putIfAbsent(DateFormat('yyyy-MM-dd').format(w.started), () => []).add(w);
    }
    return result;
  }

  /// Alle eigenen Worklogs, die an den Tagen [from] bis [to] (inklusive) beginnen,
  /// über alle Tickets hinweg.
  ///
  /// Die Jira-Suche kennt frische Buchungen teils erst verzögert. Tickets in
  /// [alsoCheckIssues] werden deshalb immer direkt abgefragt.
  ///
  /// Wirft bei Fehlern, statt unvollständige Daten zu liefern.
  Future<List<JiraWorklog>> fetchMyWorklogs({
    required DateTime from,
    required DateTime to,
    Set<String> alsoCheckIssues = const {},
    void Function(int done, int total)? onProgress,
  }) async {
    final firstDay = DateTime(from.year, from.month, from.day);
    final dayAfter = DateTime(to.year, to.month, to.day + 1);

    // Jira rechnet worklogDate in der Zeitzone des Jira-Profils, daher je einen
    // Tag Reserve; exakt gefiltert wird unten.
    final fmt = DateFormat('yyyy-MM-dd');
    final jqlFrom = fmt.format(DateTime(from.year, from.month, from.day - 1));
    final jqlTo = fmt.format(dayAfter);
    final jql =
        'worklogAuthor = "$currentUserAccountId" AND worklogDate >= "$jqlFrom" AND worklogDate <= "$jqlTo"';

    // Jira bietet keine "alle Worklogs eines Users"-Abfrage, daher über die Issues.
    final issueKeys = <String>{
      ...await jiraApi.searchJql(jql),
      ...alsoCheckIssues.map((k) => k.trim().toUpperCase()).where((k) => k.isNotEmpty),
    };

    final byId = <String, JiraWorklog>{};
    var done = 0;
    final perIssue = await mapParallel(issueKeys.toList(), 5, (key) async {
      final logs = await worklogApi.fetchWorklogsForIssue(issueKeyOrId: key, from: firstDay, to: dayAfter);
      onProgress?.call(++done, issueKeys.length);
      return logs;
    });
    for (final logs in perIssue) {
      for (final w in logs) {
        if (w.authorAccountId != currentUserAccountId) continue;
        if (w.started.isBefore(firstDay) || !w.started.isBefore(dayAfter)) continue;
        byId.putIfAbsent(w.id, () => w);
      }
    }
    return byId.values.toList();
  }
}
