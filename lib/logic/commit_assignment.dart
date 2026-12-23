// lib/logic/commit_assignment.dart

import 'package:intl/intl.dart';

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

typedef CommitMonth = ({String name, int loaded, int own, int withTicket});

/// Zählt die Commits je Monat der [days]: alle, die eigenen und davon die mit Ticket.
List<CommitMonth> countCommitsByMonth(
  Iterable<DateTime> days, {
  required Iterable<DateTime> loaded,
  required Iterable<DateTime> own,
  required Iterable<DateTime> withTicket,
}) {
  Map<(int, int), int> count(Iterable<DateTime> dates) {
    final result = <(int, int), int>{};
    for (final d in dates) {
      result.update((d.year, d.month), (n) => n + 1, ifAbsent: () => 1);
    }
    return result;
  }

  final (all, mine, tickets) = (count(loaded), count(own), count(withTicket));
  return [
    for (final month in {for (final d in days) (d.year, d.month)})
      (
        name: DateFormat('MMMM yyyy', 'de_DE').format(DateTime(month.$1, month.$2)),
        loaded: all[month] ?? 0,
        own: mine[month] ?? 0,
        withTicket: tickets[month] ?? 0,
      ),
  ];
}

/// Warnung für Monate ganz ohne eigene Commits mit Ticket, sonst `null`.
String? missingCommitsWarning(List<CommitMonth> months) {
  final missing = months.where((m) => m.withTicket == 0).toList();
  if (missing.isEmpty) return null;
  String reason(CommitMonth m) => m.loaded == 0
      ? 'keine Commits in den gewählten Projekten'
      : m.own == 0
          ? '${m.loaded} Commits, aber keiner mit deiner Author-E-Mail'
          : '${m.own} eigene Commits, aber keiner mit Ticketnummer';
  return 'Für diese Monate gibt es keine eigenen Commits mit Ticket:\n'
      '${missing.map((m) => '• ${m.name}: ${reason(m)}').join('\n')}\n'
      'Die Arbeitszeit bekommt dort nur ein geratenes Ticket. Prüfe unter Einstellungen → GitLab '
      'die Projekte und die Author-E-Mail.';
}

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
