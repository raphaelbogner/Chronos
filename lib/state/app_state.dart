import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../logic/date_utils.dart';
import '../logic/duplicate_check.dart';
import '../logic/ticket_parser.dart';
import '../logic/worklog_builder.dart';
import '../models/models.dart';
import '../services/delete_mode_service.dart';
import '../services/draft_store.dart';
import '../services/gitlab_api.dart';
import '../services/ics_parser.dart';
import '../services/jira_api.dart';
import '../services/jira_worklog_api.dart';
import '../services/token_protection.dart';

/// Einstellungen, geladene Daten und Verbindungsstatus.
class AppState extends ChangeNotifier {
  AppState({this.draftStore});

  /// Ablage für den Zwischenstand, `null` = nicht speichern
  final DraftStore? draftStore;

  SettingsModel settings = SettingsModel();
  List<TimetacRow> timetac = [];
  List<IcsEvent> icsEvents = [];
  List<JiraWorklog> _existingWorklogs = [];

  bool _jiraAuthOk = false;
  bool _gitlabAuthOk = false;
  bool deltaModeEnabled = true;

  bool get hasCsv => timetac.isNotEmpty;
  bool get hasIcs => icsEvents.isNotEmpty;
  bool get jiraAuthOk => _jiraAuthOk;
  bool get gitlabAuthOk => _gitlabAuthOk;
  List<JiraWorklog> get existingWorklogs => _existingWorklogs;

  // GitLab Cache
  List<GitlabCommit> gitlabCommits = [];

  DateTimeRange? range;
  Set<DateTime> selectedDates = {};  // For individual day selection
  bool dateSelectionRangeMode = true; // true = range, false = individual days
  
  void selectDays(Set<DateTime> days) {
    dateSelectionRangeMode = false;
    selectedDates = days;
    notifyListeners();
  }

  /// Wählt einen Zeitraum aus, `null` = alle geladenen Tage.
  void selectRange(DateTimeRange? value) {
    dateSelectionRangeMode = true;
    range = value;
    if (value == null) selectedDates = {};
    notifyListeners();
  }

  /// Returns the effective selected dates based on the current mode
  Set<DateTime> get effectiveSelectedDates {
    if (dateSelectionRangeMode && range != null) {
      return calendarDaysInRange(range!.start, range!.end);
    } else {
      return selectedDates;
    }
  }
  
  String? jiraAccountId;

  /// Kürzel der Jira-Projekte, um echte Tickets zu erkennen. `null`, solange sie
  /// nicht geladen werden konnten.
  Set<String>? jiraProjectKeys;

  Future<void> loadJiraProjectKeys() async {
    try {
      jiraProjectKeys = await JiraApi(
        baseUrl: settings.jiraBaseUrl,
        email: settings.jiraEmail,
        apiToken: settings.jiraApiToken,
      ).fetchProjectKeys();
    } catch (_) {
      jiraProjectKeys = null; // dann gilt wie bisher alles, was wie ein Ticket aussieht
    }
  }

  // ---- Theme ----
  ThemeMode themeMode = ThemeMode.light;
  bool get isDark => themeMode == ThemeMode.dark;
  void toggleTheme() {
    themeMode = isDark ? ThemeMode.light : ThemeMode.dark;
    _saveThemePref();
    notifyListeners();
  }

  Future<void> loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    final jsonStr = p.getString('settings');
    if (jsonStr != null) {
      try {
        final stored = jsonDecode(jsonStr) as Map<String, dynamic>;
        settings = SettingsModel.fromJson(unprotectTokens(stored));
        if (hasUnprotectedTokens(stored)) await _writeSettings(p); // ältere Version: nachträglich verschlüsseln
      } catch (_) {}
    }
    _normalizeUrlsInSettings();
    setNonMeetingHints(settings.nonMeetingHintsList);
    _loadSavedPlan();

    final tm = p.getString('themeMode');
    if (tm == 'dark') themeMode = ThemeMode.dark;
    if (tm == 'light') themeMode = ThemeMode.light;

    notifyListeners();

    // Auto-Check beim Start
    if (_jiraFieldsFilled) {
      await validateJiraCredentials();
    } else {
      _jiraAuthOk = false;
      notifyListeners();
    }

    if (gitlabFieldsFilled || settings.noGitlabAccount) {
      await validateGitlabCredentials();
    } else {
      _gitlabAuthOk = false;
      notifyListeners();
    }
  }

  Future<bool> validateJiraCredentials({bool requireTickets = true}) async {
    final credsOk = jiraCredentialFieldsFilled;
    final ticketsOk = jiraTicketFieldsFilled;

    // Wenn Zugangsdaten fehlen → gar nicht erst gegen Jira schießen
    // Wenn requireTickets=true, müssen zusätzlich die Tickets gefüllt sein.
    if (!credsOk || (requireTickets && !ticketsOk)) {
      _jiraAuthOk = false;
      jiraAccountId = null;
      notifyListeners();
      return false;
    }

    try {
      final api = JiraApi(
        baseUrl: settings.jiraBaseUrl,
        email: settings.jiraEmail,
        apiToken: settings.jiraApiToken,
      );

      final ok = await api.checkAuth();
      _jiraAuthOk = ok;

      if (ok) {
        jiraAccountId = await api.fetchMyAccountId();
      } else {
        jiraAccountId = null;
      }

      notifyListeners();
      return ok;
    } catch (_) {
      _jiraAuthOk = false;
      jiraAccountId = null;
      notifyListeners();
      return false;
    }
  }

  void markJiraUnknown() {
    _jiraAuthOk = false;
    notifyListeners();
  }

  Future<bool> validateGitlabCredentials() async {
    if (settings.noGitlabAccount) {
      _gitlabAuthOk = true;
      notifyListeners();
      return true;
    }

    if (!gitlabFieldsFilled) {
      _gitlabAuthOk = false;
      notifyListeners();
      return false;
    }
    try {
      final api = GitlabApi(
        baseUrl: settings.gitlabBaseUrl,
        token: settings.gitlabToken,
      );
      final ok = await api.checkAuth();
      _gitlabAuthOk = ok;
      notifyListeners();
      return ok;
    } catch (_) {
      _gitlabAuthOk = false;
      notifyListeners();
      return false;
    }
  }

  void markGitlabUnknown() {
    _gitlabAuthOk = false;
    notifyListeners();
  }

  Future<void> savePrefs() async {
    _normalizeUrlsInSettings();
    setNonMeetingHints(settings.nonMeetingHintsList);
    final p = await SharedPreferences.getInstance();
    await _writeSettings(p);
    await _saveThemePref();
    notifyListeners();
  }

  Future<void> _writeSettings(SharedPreferences p) =>
      p.setString('settings', jsonEncode(protectTokens(settings.toJson())));

  Future<void> _saveThemePref() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('themeMode', themeMode == ThemeMode.dark ? 'dark' : 'light');
  }

  static String normalizeBaseUrl(String input) {
    var s = input.trim();
    if (s.isEmpty) return '';
    if (!s.toLowerCase().startsWith('http://') && !s.toLowerCase().startsWith('https://')) {
      s = 'https://$s';
    }
    Uri? u;
    try {
      u = Uri.parse(s);
    } catch (_) {
      return s.replaceAll(RegExp(r'/+$'), ''); // Fallback: nur Slashes kappen
    }
    if ((u.host).isEmpty) return s.replaceAll(RegExp(r'/+$'), '');

    // Pfad ohne abschließenden Slash lassen, Query/Fragment verwerfen
    var path = u.path.replaceAll(RegExp(r'/+$'), '');
    final portPart = (u.hasPort && u.port != 443) ? ':${u.port}' : '';
    final pathPart = path.isEmpty ? '' : (path.startsWith('/') ? path : '/$path');

    return 'https://${u.host.toLowerCase()}$portPart$pathPart';
  }

  void _normalizeUrlsInSettings() {
    settings.jiraBaseUrl = normalizeBaseUrl(settings.jiraBaseUrl);
    settings.gitlabBaseUrl = normalizeBaseUrl(settings.gitlabBaseUrl);
  }

  // ---------- Konfig-Validierung ----------
  bool get jiraCredentialFieldsFilled =>
      settings.jiraBaseUrl.trim().isNotEmpty &&
      settings.jiraEmail.trim().isNotEmpty &&
      settings.jiraApiToken.trim().isNotEmpty;

  bool get jiraTicketFieldsFilled =>
      settings.meetingIssueKey.trim().isNotEmpty &&
      settings.fallbackIssueKey.trim().isNotEmpty;

  bool get _jiraFieldsFilled => jiraCredentialFieldsFilled && jiraTicketFieldsFilled;

  bool get isJiraConfigured => _jiraFieldsFilled && _jiraAuthOk;

  bool get isTimetacConfigured =>
      settings.csvDelimiter.trim().isNotEmpty &&
      settings.csvColDate.trim().isNotEmpty &&
      settings.csvColStart.trim().isNotEmpty &&
      settings.csvColEnd.trim().isNotEmpty &&
      settings.csvColDescription.trim().isNotEmpty &&
      settings.csvColPauseTotal.trim().isNotEmpty &&
      settings.csvColPauseRanges.trim().isNotEmpty &&
      settings.csvColAbsenceTotal.trim().isNotEmpty &&
      settings.csvColSick.trim().isNotEmpty &&
      settings.csvColHoliday.trim().isNotEmpty &&
      settings.csvColVacation.trim().isNotEmpty &&
      settings.csvColTimeCompensation.trim().isNotEmpty;

  bool get gitlabFieldsFilled =>
      settings.gitlabBaseUrl.trim().isNotEmpty &&
      settings.gitlabToken.trim().isNotEmpty &&
      settings.gitlabProjectIds.trim().isNotEmpty;

  bool get isGitlabConfigured => settings.noGitlabAccount || (gitlabFieldsFilled && _gitlabAuthOk);

  bool get isAllConfigured => isJiraConfigured && isTimetacConfigured && isGitlabConfigured;

  // ---------- CSV → Arbeitsfenster ----------
  static bool _isCsvAbsence(String desc) {
    final d = desc.toLowerCase();
    return d.contains('urlaub') || d.contains('feiertag') || d.contains('krank') || d.contains('abwesen');
  }

  static bool _isCsvNonProductive(String desc) {
    final d = desc.toLowerCase();
    return d.contains('pause') || d.contains('arzt') || d.contains('nichtleistung') || d.contains('nicht-leistung');
  }

  static bool _isDefaultHomeofficeBlock(TimetacRow r) {
    if (!r.description.toLowerCase().contains('homeoffice')) return false;
    if (r.start == null || r.end == null) return false;
    final mins = r.end!.difference(r.start!).inMinutes;
    return mins >= 420 && mins <= 540;
  }

  // Arbeitsfenster inkl. Pausen-Abzug
  List<WorkWindow> workWindowsForDay(DateTime d) {
    final rows = timetac.where((r) => r.date.year == d.year && r.date.month == d.month && r.date.day == d.day);
    final raw = <WorkWindow>[];
    for (final r in rows) {
      if (_isCsvAbsence(r.description)) continue;
      if (_isCsvNonProductive(r.description)) continue;
      if (_isDefaultHomeofficeBlock(r)) continue;
      if (r.start != null && r.end != null) raw.add(WorkWindow(r.start!, r.end!));
    }
    if (raw.isEmpty) return raw;

    final pauses = <WorkWindow>[];
    for (final r in rows) {
      for (final pr in r.pauses) {
        pauses.add(WorkWindow(pr.start, pr.end));
      }
    }
    if (pauses.isEmpty) return raw;

    final cut = <WorkWindow>[];
    for (final w in raw) {
      cut.addAll(subtractIntervals(w, pauses));
    }
    return cut;
  }

  Duration _timetacProductiveOn(DateTime d) {
    final ws = workWindowsForDay(d);
    var total = Duration.zero;
    for (final w in ws) {
      total += w.duration;
    }
    return total;
  }

  Duration _meetingsIntersectedWithTimetac(DateTime d) {
    final workWindows = workWindowsForDay(d);
    if (workWindows.isEmpty) return Duration.zero;

    List<IcsEvent> meetings;
    if (userRangeCacheCoversDay(day: d, userEmail: settings.jiraEmail)) {
      meetings = meetingsForUserOnDayFast(day: d, userEmail: settings.jiraEmail);
    } else {
      meetings = buildDayCalendarCached(allEvents: icsEvents, day: d).meetings;
    }

    var sum = Duration.zero;
    for (final m in meetings) {
      for (final w in workWindows) {
        final s = m.start.isAfter(w.start) ? m.start : w.start;
        final e = m.end.isBefore(w.end) ? m.end : w.end;
        if (e.isAfter(s)) sum += e.difference(s);
      }
    }
    return sum;
  }

  List<DayTotals> get totals {
    final dates = <DateTime>{
      ...timetac.map((e) => DateTime(e.date.year, e.date.month, e.date.day)),
      ...icsEvents.map((e) => DateTime(e.start.year, e.start.month, e.start.day)),
    }.toList()
      ..sort();

    final selection = effectiveSelectedDates;
    if (selection.isNotEmpty) {
      dates.retainWhere((d) => selection.contains(DateTime(d.year, d.month, d.day)));
    }

    final out = <DayTotals>[];
    for (final d in dates) {
      final tt = _timetacProductiveOn(d);
      final mt = _meetingsIntersectedWithTimetac(d);

      // Tagessummen aus CSV
      final rows = timetac.where((r) => r.date.year == d.year && r.date.month == d.month && r.date.day == d.day);

      final ktDays = rows.fold<double>(0.0, (p, r) => p + r.sickDays);
      final ftDays = rows.fold<double>(0.0, (p, r) => p + r.holidayDays);
      final utHours = rows.fold<Duration>(Duration.zero, (p, r) => p + r.vacationHours);
      final zaHours = rows.fold<Duration>(Duration.zero, (p, r) => p + r.timeCompensationHours);

      // Arzttermin, nur wenn KT/FT/UT == 0
      final bnaSum = rows.fold<Duration>(Duration.zero, (p, r) => p + r.absenceTotal);
      final doctor = (ktDays == 0.0 && ftDays == 0.0 && utHours == Duration.zero && zaHours == Duration.zero)
          ? bnaSum
          : Duration.zero;

      out.add(DayTotals(
        date: d,
        timetacTotal: tt,
        meetingsTotal: mt,
        leftover: tt - mt - doctor,
        sickDays: ktDays,
        holidayDays: ftDays,
        vacationHours: utHours,
        doctorHours: doctor,
        timeCompensationHours: zaHours,
      ));
    }
    return out;
  }

  Map<String, dynamic>? _savedPlan;

  /// Der gespeicherte Zwischenstand, nur beim ersten Aufruf nach dem Laden.
  Map<String, dynamic>? takeSavedPlan() {
    final plan = _savedPlan;
    _savedPlan = null;
    return plan;
  }

  void _loadSavedPlan() {
    final data = draftStore?.read();
    // Mit einem anderen Jira-Konto passt nichts davon mehr
    if (data == null || data['account'] != _jiraAccountLabel) return;
    try {
      final existing = [
        for (final w in data['existing'] as List)
          JiraWorklog.fromJson(w as Map<String, dynamic>, accountId: jiraAccountId ?? ''),
      ];
      final booked = [
        for (final b in data['booked'] as List)
          (issueKey: b['issueKey'] as String, start: DateTime.parse(b['start'] as String)),
      ];
      _savedPlan = {...data['plan'] as Map<String, dynamic>, 'savedAt': data['savedAt']};
      _existingWorklogs = existing;
      _booked.addAll(booked);
    } catch (_) {
      _savedPlan = null; // aus einer anderen Version oder beschädigt
    }
  }

  String get _jiraAccountLabel => '${Uri.tryParse(settings.jiraBaseUrl)?.host} ${settings.jiraEmail.trim().toLowerCase()}';

  /// Speichert den Zwischenstand samt den bekannten Buchungen. `null` = es gibt
  /// nichts mehr zu tun, dann wird er gelöscht.
  void savePlan(Map<String, dynamic>? plan) {
    if (plan == null) {
      draftStore?.delete();
      return;
    }
    draftStore?.write({
      'account': _jiraAccountLabel,
      'savedAt': DateTime.now().toIso8601String(),
      'plan': plan,
      'existing': _existingWorklogs,
      'booked': [
        for (final b in _booked) {'issueKey': b.issueKey, 'start': b.start.toIso8601String()},
      ],
    });
  }

  // Zuletzt gebucht (siehe refreshDuplicateState)
  final List<({String issueKey, DateTime start})> _booked = [];

  /// Lädt die vorhandenen Worklogs aus Jira und markiert Duplikate/Überlappungen.
  ///
  /// Wirft, wenn Jira nicht vollständig antwortet. Ohne diese Daten ist nicht
  /// erkennbar, was schon gebucht ist, also darf dann nicht gebucht werden.
  Future<void> refreshDuplicateState(
    List<DraftLog> drafts, {
    void Function(int done, int total)? onProgress,
  }) async {
    final bookable = drafts.where((d) => !d.shouldSkipBooking).toList();

    if (deltaModeEnabled && bookable.isNotEmpty) {
      final accountId = jiraAccountId;
      if (!isJiraConfigured || accountId == null) {
        throw StateError('Jira-Benutzer konnte nicht ermittelt werden');
      }

      final service = DeleteModeService(
        jiraApi: JiraApi(baseUrl: settings.jiraBaseUrl, email: settings.jiraEmail, apiToken: settings.jiraApiToken),
        worklogApi: JiraWorklogApi(
          baseUrl: settings.jiraBaseUrl,
          email: settings.jiraEmail,
          apiToken: settings.jiraApiToken,
        ),
        currentUserAccountId: accountId,
      );

      final first = bookable.map((d) => d.start).reduce((a, b) => a.isBefore(b) ? a : b);
      final last = bookable.map((d) => d.end).reduce((a, b) => a.isAfter(b) ? a : b);
      final from = DateTime(first.year, first.month, first.day);
      final until = DateTime(last.year, last.month, last.day + 1);
      bool inPeriod(DateTime t) => !t.isBefore(from) && t.isBefore(until);

      final loaded = await service.fetchMyWorklogs(
        from: first,
        to: last,
        alsoCheckIssues: {
          ...bookable.map((d) => d.issueKey),
          for (final b in _booked)
            if (inPeriod(b.start)) b.issueKey,
        },
        onProgress: onProgress,
      );
      // Außerhalb des Zeitraums gilt weiter, was schon bekannt ist
      _existingWorklogs = [..._existingWorklogs.where((w) => !inPeriod(w.started)), ...loaded];
    }

    updateDuplicateMarkers(drafts);
  }

  /// Bewertet die Einträge neu gegen die zuletzt geladenen Worklogs, z.B. nach
  /// einer Zeit- oder Ticketänderung.
  void updateDuplicateMarkers(List<DraftLog> drafts) =>
      markExistingWorklogs(drafts, deltaModeEnabled ? _existingWorklogs : const []);

  /// Merkt sich eine erfolgreiche Buchung, damit sie nicht erneut gesendet wird.
  void registerBooked(DraftLog draft, String issueKey) {
    _booked.add((issueKey: issueKey, start: draft.start));
    _existingWorklogs = [
      ..._existingWorklogs,
      JiraWorklog(
        id: '',
        issueKey: issueKey,
        authorAccountId: jiraAccountId ?? '',
        started: draft.start,
        timeSpent: draft.duration,
      ),
    ];
  }

  /// Merkt sich die Tickets von Meetings (Titel → Ticket) als Regeln.
  Future<void> rememberMeetingTickets(Map<String, String> tickets) {
    settings.meetingRules = [
      for (final rule in settings.meetingRules)
        if (!tickets.keys.any(rule.isExactlyFor)) rule,
      for (final MapEntry(key: title, value: ticket) in tickets.entries)
        MeetingRule(pattern: '"$title"', issueKey: ticket),
    ];
    return savePrefs();
  }

  /// Merkt sich Titel, die trotz eines Non-Meeting-Keywords Meetings sind.
  Future<void> alwaysCountAsMeeting(Iterable<String> titles) {
    settings.nonMeetingHintsMultiline = [
      ...settings.nonMeetingHintsList,
      for (final title in titles) '$alwaysMeetingPrefix$title',
    ].join('\n');
    return savePrefs();
  }

  /// Gibt für einen Meeting-Titel das passende Jira-Ticket zurück.
  String resolveMeetingIssueKeyForTitle(String title) {
    // Eine Regel für genau diesen Titel ist die bewussteste Angabe
    final exact = settings.meetingRules.where((r) => r.isExactlyFor(title) && r.issueKey.trim().isNotEmpty);
    if (exact.isNotEmpty) return exact.first.issueKey.trim();

    // Ein Ticket am Titelanfang hat Vorrang: "PROJ-123: ...", "[PROJ-123] ..."
    final ticket = ticketFromMeetingTitle(title, projectKeys: jiraProjectKeys);
    if (ticket != null) return ticket;

    final rules = settings.meetingRules;
    if (rules.isEmpty) return settings.meetingIssueKey;

    final lowerTitle = title.toLowerCase();

    for (final rule in rules) {
      final pattern = rule.pattern.trim();
      if (pattern.isEmpty) continue;

      if (lowerTitle.contains(pattern.toLowerCase())) {
        final ticket = rule.issueKey.trim();
        return ticket.isEmpty ? settings.meetingIssueKey : ticket;
      }
    }

    return settings.meetingIssueKey;
  }
}
