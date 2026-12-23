// lib/logic/duplicate_check.dart
import '../services/jira_worklog_api.dart';
import 'worklog_builder.dart';

/// Vergleicht geplante Einträge mit bereits gebuchten Jira-Worklogs und setzt
/// [DraftLog.deltaState].
///
/// - Gleiches Ticket, (fast) gleiche Zeit → Duplikat
/// - Zeit ist schon belegt, egal auf welchem Ticket → Überlappung
void markExistingWorklogs(List<DraftLog> drafts, List<JiraWorklog> existing) {
  for (final d in drafts) {
    d.deltaState = d.shouldSkipBooking ? DeltaState.newEntry : _stateFor(d, existing);
  }
}

DeltaState _stateFor(DraftLog draft, List<JiraWorklog> existing) {
  var state = DeltaState.newEntry;

  for (final w in existing) {
    final overlap = _overlap(draft.start, draft.end, w.started, w.end);
    if (overlap <= Duration.zero) continue;

    if (_sameIssue(draft.issueKey, w.issueKey)) {
      final durationClose = (draft.duration.inSeconds - w.timeSpent.inSeconds).abs() <= 60;
      final startClose = draft.start.difference(w.started).inMinutes.abs() <= 5;
      if (durationClose && startClose) return DeltaState.duplicate;
      state = DeltaState.overlap;
    } else if (overlap >= const Duration(minutes: 1)) {
      // Unter einer Minute sind es Rundungsreste zwischen Nachbar-Einträgen.
      state = DeltaState.overlap;
    }
  }

  return state;
}

bool _sameIssue(String a, String b) => a.trim().toUpperCase() == b.trim().toUpperCase();

Duration _overlap(DateTime aStart, DateTime aEnd, DateTime bStart, DateTime bEnd) {
  final start = aStart.isAfter(bStart) ? aStart : bStart;
  final end = aEnd.isBefore(bEnd) ? aEnd : bEnd;
  return end.difference(start);
}
