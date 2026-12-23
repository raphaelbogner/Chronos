// lib/logic/draft_editing.dart

import 'worklog_builder.dart';

bool isSameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// Bearbeiten der geplanten, nach Zeit sortierten Einträge.
extension DraftEditing on List<DraftLog> {
  /// Der Nachbar von [log] am selben Tag, sonst null.
  DraftLog? neighbour(DraftLog log, {required bool above}) {
    final i = indexOf(log);
    final j = above ? i - 1 : i + 1;
    return i >= 0 && j >= 0 && j < length && isSameDay(this[j].start, log.start) ? this[j] : null;
  }

  /// Arbeit und Pausen lassen sich nicht zusammenfassen, sonst würde Arbeitszeit
  /// nicht gebucht oder eine Pause gebucht.
  bool canMerge(DraftLog log, {required bool above}) =>
      neighbour(log, above: above)?.shouldSkipBooking == log.shouldSkipBooking;

  /// Teilt [log] in zwei Hälften.
  void split(DraftLog log) {
    final i = indexOf(log);
    final minutes = log.duration.inMinutes;
    if (i < 0 || minutes < 2) return;

    final middle = log.start.add(Duration(minutes: (minutes / 2).round()));
    replaceRange(i, i + 1, [
      log.copy()
        ..end = middle
        ..isManuallyModified = true,
      log.copy()
        ..start = middle
        ..isManuallyModified = true,
    ]);
  }

  /// Fasst [log] mit dem Eintrag darüber oder darunter zusammen. Das Ticket des
  /// oberen Eintrags bleibt.
  void merge(DraftLog log, {required bool above}) {
    final other = neighbour(log, above: above);
    if (other == null || !canMerge(log, above: above)) return;
    final (first, second) = above ? (other, log) : (log, other);

    if (first.note != second.note) {
      first.note = '${first.note} | ${second.note}';
      first.titleDecided = true;
    }
    if (second.end.isAfter(first.end)) first.end = second.end;
    first.isManuallyModified = true;
    remove(second);
  }

  /// Ändert die Zeiten von [log]. Direkt angrenzende Einträge ziehen mit.
  void changeTime(DraftLog log, DateTime start, DateTime end) {
    final previous = neighbour(log, above: true);
    final next = neighbour(log, above: false);

    if (previous != null && previous.end.isAtSameMomentAs(log.start) && start.isAfter(previous.start)) {
      previous.end = start;
      previous.isManuallyModified = true;
    }
    if (next != null && next.start.isAtSameMomentAs(log.end) && end.isBefore(next.end)) {
      next.start = end;
      next.isManuallyModified = true;
    }
    log.start = start;
    log.end = end;
    log.isManuallyModified = true;
    sort((a, b) => a.start.compareTo(b.start));
  }

  /// Entfernt [log]. Schließt der Eintrag davor direkt an, übernimmt er die Zeit.
  void deleteAndClose(DraftLog log) {
    final previous = neighbour(log, above: true);
    if (previous != null && previous.end.isAtSameMomentAs(log.start)) {
      final next = neighbour(log, above: false);
      previous.end = next != null && log.end.isAfter(next.start) ? next.start : log.end;
      previous.isManuallyModified = true;
    }
    remove(log);
  }

  /// Schneidet [meeting] in die Arbeitszeit. Pausen und andere Meetings bleiben,
  /// mit [onlyNew] auch schon gebuchte Zeiten.
  void cutInMeeting(DraftLog meeting, {bool onlyNew = false}) {
    const minimum = Duration(minutes: 1); // kürzere Einträge nimmt Jira nicht an
    DraftLog? inserted;
    for (final work in toList()) {
      if (!work.isWork || (onlyNew && !work.isNew)) continue;
      final start = work.start.isAfter(meeting.start) ? work.start : meeting.start;
      final end = work.end.isBefore(meeting.end) ? work.end : meeting.end;
      if (end.difference(start) < minimum) continue;

      final continues = inserted != null && inserted.end.isAtSameMomentAs(start);
      final piece = continues
          ? null
          : (meeting.copy()
            ..start = start
            ..end = end);
      if (continues) inserted.end = end;
      final i = indexOf(work);
      replaceRange(i, i + 1, [
        if (start.difference(work.start) >= minimum) work.copy()..end = start,
        ?piece,
        if (work.end.difference(end) >= minimum) work.copy()..start = end,
      ]);
      inserted = piece ?? inserted;
    }
  }

  /// Fügt [log] an [index] ein und schiebt den Beginn des nächsten Eintrags,
  /// falls sich beide überschneiden.
  void insertAndShift(int index, DraftLog log) {
    if (index < length && isSameDay(this[index].start, log.start) && log.end.isAfter(this[index].start)) {
      final next = this[index]..start = log.end;
      if (next.duration.inMinutes < 1) next.end = next.start.add(const Duration(minutes: 1));
    }
    insert(index, log);
  }
}
