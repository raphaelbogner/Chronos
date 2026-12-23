// lib/logic/review_groups.dart

import 'worklog_builder.dart';

/// Gleichartige offene Einträge, die sich zusammen bearbeiten lassen.
class ReviewGroup {
  ReviewGroup(this.key, this.entries);

  /// Meeting-Titel oder Ticket
  final String key;

  /// Nach Zeit sortiert
  final List<DraftLog> entries;

  Duration get duration => entries.fold(Duration.zero, (sum, d) => sum + d.duration);
  Set<String> get tickets => {for (final d in entries) d.issueKey};
}

/// Offene Meetings, je Titel eine Gruppe.
List<ReviewGroup> groupMeetings(Iterable<DraftLog> drafts) =>
    _group(drafts.where((d) => d.isMeeting && d.isNew), (d) => d.meetingTitle!);

/// Offene Arbeitszeit, je Ticket eine Gruppe.
List<ReviewGroup> groupWork(Iterable<DraftLog> drafts) =>
    _group(drafts.where((d) => d.isWork && d.isNew), (d) => d.issueKey);

/// Das meiste zuerst, dort lohnt sich ein Klick am meisten.
List<ReviewGroup> _group(Iterable<DraftLog> entries, String Function(DraftLog) keyOf) {
  final byKey = <String, List<DraftLog>>{};
  for (final d in entries) {
    (byKey[keyOf(d)] ??= []).add(d);
  }
  final groups = [for (final e in byKey.entries) ReviewGroup(e.key, e.value)];
  final durations = {for (final g in groups) g: g.duration};
  return groups
    ..sort((a, b) {
      final byDuration = durations[b]!.compareTo(durations[a]!);
      return byDuration != 0 ? byDuration : a.key.toLowerCase().compareTo(b.key.toLowerCase());
    });
}
