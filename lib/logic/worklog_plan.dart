// lib/logic/worklog_plan.dart

import 'package:flutter/foundation.dart';

import 'draft_editing.dart';
import 'worklog_builder.dart';

/// Die geplanten Einträge samt allem, was dazu schon entschieden wurde.
///
/// Gewählte Tickets, Titel und Bestätigungen gelten auch nach dem nächsten
/// Berechnen, solange der Eintrag zur selben Zeit wieder entsteht.
class WorklogPlan extends ChangeNotifier {
  List<DraftLog> _drafts = [];
  List<DraftLog> _original = []; // wie berechnet, zum Zurücksetzen
  List<DraftLog> _skipped = [];
  final Map<String, String> _ticketChoices = {}; // berechneter Eintrag → Ticket
  final Map<String, String> _titleChoices = {}; // Originaltitel → Auswahl
  final Set<String> _confirmed = {}; // berechnete Einträge, deren Ticket stimmt
  final Map<String, String> _summaries = {};

  /// Nach Zeit sortiert. Nur innerhalb von [edit] ändern.
  List<DraftLog> get drafts => _drafts;

  Map<String, String> get titleChoices => _titleChoices;

  /// Titel der Jira-Tickets
  Map<String, String> get summaries => _summaries;

  /// Termine, die wegen eines Keywords nicht als Meeting zählen und deren Zeit
  /// als Arbeit geplant ist.
  List<DraftLog> get openSkipped => _skipped
      .where((s) => _drafts.any((d) => d.isWork && d.isNew && d.start.isBefore(s.end) && d.end.isAfter(s.start)))
      .toList();

  void clear() => replace([]);

  /// Übernimmt neu berechnete Einträge.
  void replace(List<DraftLog> drafts, {List<DraftLog> skipped = const []}) {
    _drafts = drafts;
    _original = drafts.map((d) => d.copy()).toList();
    _skipped = skipped.toList();
    notifyListeners();
  }

  void edit(void Function(List<DraftLog> drafts) change) {
    change(_drafts);
    notifyListeners();
  }

  static String _key(DraftLog d) =>
      '${d.start.millisecondsSinceEpoch}-${d.end.millisecondsSinceEpoch}-${d.issueKey}';

  /// Wendet frühere Entscheidungen auf einen berechneten Eintrag an.
  void applyChoices(DraftLog d) {
    final key = _key(d);
    final ticket = _ticketChoices[key];
    if (ticket != null || _confirmed.contains(key)) d.question = null;
    if (ticket != null) d.issueKey = ticket;
    _refreshNote(d);
  }

  /// Setzt das Ticket. Gemerkt wird es zum ursprünglich berechneten, auch wenn
  /// mehrfach gewechselt wird.
  void setTicket(Iterable<DraftLog> entries, String ticket) {
    for (final d in entries.toList()) {
      final current = _key(d);
      final timePrefix = current.substring(0, current.length - d.issueKey.length);
      final origin = _ticketChoices.entries
              .where((e) => e.key.startsWith(timePrefix) && e.value == d.issueKey)
              .firstOrNull
              ?.key ??
          current;

      if (origin == '$timePrefix$ticket') {
        _ticketChoices.remove(origin); // zurück zum berechneten Ticket
        _confirmed.add(origin);
      } else {
        _ticketChoices[origin] = ticket;
      }
      d
        ..issueKey = ticket
        ..isManuallyModified = true
        ..question = null;
      _refreshNote(d);
    }
    notifyListeners();
  }

  void confirm(Iterable<DraftLog> entries) {
    for (final d in entries) {
      _confirmed.add(_key(d));
      d.question = null;
    }
    notifyListeners();
  }

  /// Übernimmt einen Titel für alle Einträge desselben Meetings.
  void chooseTitle(DraftLog draft, String title) {
    final original = draft.originalNote;
    final before = draft.note;
    if (original == null) return;
    _titleChoices[original] = title;
    for (final d in {..._drafts, ..._original}) {
      if (d.originalNote != original) continue;
      if (d != draft && d.titleDecided && d.note != before) continue; // eigener Text bleibt
      d
        ..note = title
        ..titleDecided = true;
    }
    notifyListeners();
  }

  /// Macht aus übersprungenen Terminen mit diesen Titeln doch Meetings.
  void countAsMeeting(Set<String> titles) {
    for (final s in _skipped.where((s) => titles.contains(s.meetingTitle))) {
      final meeting = s.copy()..question = null;
      _drafts.cutInMeeting(meeting, onlyNew: true);
      _original.cutInMeeting(meeting);
    }
    _skipped.removeWhere((s) => titles.contains(s.meetingTitle));
    notifyListeners();
  }

  void resetDay(DateTime day) {
    _drafts
      ..removeWhere((d) => isSameDay(d.start, day))
      ..addAll(_freshCopies(_original.where((d) => isSameDay(d.start, day))))
      ..sort((a, b) => a.start.compareTo(b.start));
    notifyListeners();
  }

  void resetAll() {
    _drafts = _freshCopies(_original);
    notifyListeners();
  }

  List<DraftLog> _freshCopies(Iterable<DraftLog> entries) => [
        for (final d in entries) d.copy(),
      ]..forEach(applyChoices);

  void addSummaries(Map<String, String> summaries) {
    _summaries.addAll(summaries);
    [..._drafts, ..._original].forEach(_refreshNote);
    notifyListeners();
  }

  /// Der automatische Text nennt den Titel des Tickets, eigene Texte bleiben.
  void _refreshNote(DraftLog d) {
    if (!d.isWork || d.titleDecided || !(d.note == 'Arbeit' || d.note.startsWith('Arbeit – '))) return;
    final summary = _summaries[d.issueKey];
    d.note = summary == null ? 'Arbeit' : 'Arbeit – $summary';
  }

  Map<String, dynamic> toJson() => {
        'drafts': _drafts,
        'original': _original,
        'skipped': _skipped,
        'ticketChoices': _ticketChoices,
        'titleChoices': _titleChoices,
        'confirmed': _confirmed.toList(),
        'summaries': _summaries,
      };

  void restore(Map<String, dynamic> json) {
    List<DraftLog> logs(String key) =>
        [for (final d in json[key] as List) DraftLog.fromJson(d as Map<String, dynamic>)];
    Map<String, String> texts(String key) => (json[key] as Map).cast<String, String>();

    // Erst alles lesen: Bei beschädigten Daten soll nichts halb übernommen werden
    final (drafts, original, skipped) = (logs('drafts'), logs('original'), logs('skipped'));
    final (tickets, titles, summaries) = (texts('ticketChoices'), texts('titleChoices'), texts('summaries'));
    final confirmed = (json['confirmed'] as List).cast<String>().toList();

    _drafts = drafts;
    _original = original;
    _skipped = skipped;
    _ticketChoices.addAll(tickets);
    _titleChoices.addAll(titles);
    _summaries.addAll(summaries);
    _confirmed.addAll(confirmed);
    notifyListeners();
  }
}
