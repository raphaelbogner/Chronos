// lib/logic/duplicate_check.dart
import '../services/jira_worklog_api.dart';
import 'worklog_builder.dart';

/// Vergleicht geplante Einträge mit bereits gebuchten Jira-Worklogs und setzt
/// [DraftLog.deltaState].
///
/// - Gleiches Ticket, (fast) gleiche Zeit → Duplikat
/// - Zeit ist schon belegt, egal auf welchem Ticket → Überlappung
/// - Zeit ist lückenlos belegt → zusätzlich [DraftLog.fullyBooked]
void markExistingWorklogs(List<DraftLog> drafts, List<JiraWorklog> existing) {
  int dayOf(DateTime t) => t.year * 10000 + t.month * 100 + t.day;
  final byDay = <int, Set<JiraWorklog>>{};
  for (final w in existing) {
    (byDay[dayOf(w.started)] ??= {}).add(w);
    (byDay[dayOf(w.end)] ??= {}).add(w);
  }

  for (final d in drafts) {
    final nearby = {...?byDay[dayOf(d.start)], ...?byDay[dayOf(d.end)]};
    d.deltaState = d.shouldSkipBooking ? DeltaState.newEntry : _stateFor(d, nearby);
    d.fullyBooked = d.isDuplicate || (d.isOverlap && _isCovered(d, nearby));
  }
}

/// Ob die ganze Zeit schon gebucht ist, z.B. auf ein anderes Ticket oder anders
/// aufgeteilt. Bis zu eine Minute darf durch Rundung fehlen.
bool _isCovered(DraftLog draft, Iterable<JiraWorklog> existing) {
  final sorted = existing.toList()..sort((a, b) => a.started.compareTo(b.started));
  var missing = Duration.zero;
  var reached = draft.start;
  for (final w in sorted) {
    if (!w.end.isAfter(reached)) continue;
    if (!w.started.isBefore(draft.end)) break;
    if (w.started.isAfter(reached)) missing += w.started.difference(reached);
    reached = w.end;
  }
  if (reached.isBefore(draft.end)) missing += draft.end.difference(reached);
  return missing < const Duration(minutes: 1);
}

DeltaState _stateFor(DraftLog draft, Iterable<JiraWorklog> existing) {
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
