// lib/logic/commit_assignment.dart

import 'worklog_builder.dart';

/// Ein Commit, dem ein Jira-Ticket zugeordnet werden konnte.
class TicketCommit {
  const TicketCommit({required this.at, required this.ticket, this.projectId = '', this.title = ''});

  final DateTime at;
  final String ticket;
  final String projectId;
  final String title;
}

/// Arbeitszeit samt Ticket. `ticket` ist null, wenn es gar keine Commits gibt.
/// `fromOtherDay`: am selben Tag gab es keinen Commit, das Ticket ist geraten.
typedef AssignedWork = ({DateTime start, DateTime end, String? ticket, bool fromOtherDay});

/// Verteilt Arbeitszeit auf die Tickets der Commits.
///
/// Committet wird meist nach der Arbeit, deshalb zählt die Zeit vor einem
/// Commit zu dessen Ticket. Nach dem letzten Commit des Tages geht es mit dem
/// letzten Ticket weiter. An Tagen ohne Commits gilt das letzte Ticket davor,
/// ersatzweise das nächste danach.
///
/// [commits] muss nach Zeit sortiert sein.
List<AssignedWork> assignWorkToCommits(List<WorkWindow> pieces, List<TicketCommit> commits) {
  const minimum = Duration(minutes: 1); // kürzere Einträge nimmt Jira nicht an
  final result = <AssignedWork>[];

  for (final piece in pieces) {
    final dayStart = DateTime(piece.start.year, piece.start.month, piece.start.day);
    final dayEnd = DateTime(piece.start.year, piece.start.month, piece.start.day + 1);
    final laterToday = commits.where((c) => c.at.isAfter(piece.start) && c.at.isBefore(dayEnd)).toList();
    final fromOtherDay = !commits.any((c) => !c.at.isBefore(dayStart) && c.at.isBefore(dayEnd));
    var start = piece.start;
    var ticket = laterToday.firstOrNull?.ticket ??
        commits.where((c) => !c.at.isAfter(piece.start)).lastOrNull?.ticket ??
        commits.firstOrNull?.ticket;

    for (var i = 0; i + 1 < laterToday.length; i++) {
      final commit = laterToday[i];
      final next = laterToday[i + 1].ticket;
      if (piece.end.difference(commit.at) < minimum) break;
      if (next == ticket) continue;
      if (commit.at.difference(start) >= minimum) {
        result.add((start: start, end: commit.at, ticket: ticket, fromOtherDay: fromOtherDay));
        start = commit.at;
      }
      ticket = next;
    }
    result.add((start: start, end: piece.end, ticket: ticket, fromOtherDay: fromOtherDay));
  }
  return result;
}
