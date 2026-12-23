import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../logic/commit_assignment.dart';
import '../logic/draft_builder.dart';
import '../logic/draft_editing.dart';
import '../logic/period_filter.dart';
import '../logic/ticket_parser.dart';
import '../logic/worklog_builder.dart';
import '../logic/worklog_plan.dart';
import '../models/models.dart';
import '../services/csv_parser.dart';
import '../services/delete_mode_service.dart';
import '../services/gitlab_api.dart';
import '../services/ics_parser.dart';
import '../services/jira_adjustment_service.dart';
import '../services/jira_api.dart';
import '../services/jira_worklog_api.dart';
import '../services/outlook_calendar.dart';
import '../services/request_limits.dart';
import '../services/time_comparison_service.dart';
import '../services/timetac_downloads.dart';
import '../services/update_service.dart';
import '../state/app_state.dart';
import '../widgets/draft_log_tile.dart';
import '../widgets/insert_divider.dart';
import '../widgets/preview_table.dart';
import '../widgets/period_overview.dart';
import 'comparison_dialogs.dart';
import 'day_picker_dialog.dart';
import 'delete_mode_screen.dart';
import 'issue_picker_dialog.dart';
import 'message_dialog.dart';
import 'preview_utils.dart';
import 'review_dialog.dart';
import 'settings_dialog.dart';
import 'update_dialog.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _busy = false;
  String? _busyText; // was gerade passiert
  String _log = '';
  final WorklogPlan _plan = WorklogPlan();
  List<DraftLog> get _drafts => _plan.drafts;
  Timer? _saveTimer;
  late final AppLifecycleListener _lifecycle;
  int _tabIndex = 1;

  bool _shownGitlabWarning = false;

  PeriodFilter _chosenPeriod = const PeriodFilter();

  /// Der Ausschnitt, der gezeigt und gebucht wird. Nach dem Löschen oder
  /// Verschieben kann die Auswahl leer sein, dann gilt wieder die Vorauswahl.
  PeriodFilter get _period =>
      _drafts.any((d) => _chosenPeriod.contains(d.start)) ? _chosenPeriod : PeriodFilter.startFor(_drafts);
  bool _onlyToCheck = false;

  // Update Service
  final UpdateService _updateService = UpdateService();

  @override
  void initState() {
    super.initState();
    _plan.addListener(_onPlanChanged);
    _lifecycle = AppLifecycleListener(onExitRequested: () async {
      _saveNow();
      return AppExitResponse.exit;
    });
    // Check for updates on app start
    _updateService.checkForUpdates().then((info) {
      if (mounted) {
        setState(() {});
        if (info != null && info.updateAvailable) {
          showUpdateDialog(context, _updateService);
        }
      }
    });
    _updateService.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final saved = context.read<AppState>().takeSavedPlan();
    if (saved != null && _drafts.isEmpty) _restore(saved);
  }

  /// Zeigt den Zwischenstand der letzten Sitzung.
  void _restore(Map<String, dynamic> saved) {
    try {
      _plan.restore(saved);
    } catch (e) {
      _log += 'Der gespeicherte Zwischenstand ist nicht lesbar: $e\n';
      return;
    }
    _chosenPeriod = PeriodFilter.startFor(_drafts);
    _tabIndex = 2;
    final savedAt = DateFormat('dd.MM.yyyy HH:mm').format(DateTime.parse(saved['savedAt'] as String));
    _log += 'Zwischenstand vom $savedAt geladen\n';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Zwischenstand vom $savedAt geladen, du kannst dort weitermachen')),
      );
    });
  }

  void _onPlanChanged() {
    if (!mounted) return;
    context.read<AppState>().updateDuplicateMarkers(_drafts);
    setState(() {});
    _saveSoon();
  }

  /// Speichert kurz nach einer Änderung, bei vielen Änderungen höchstens einmal
  /// pro Sekunde.
  void _saveSoon() {
    if (!mounted || context.read<AppState>().draftStore == null || (_saveTimer?.isActive ?? false)) return;
    _saveTimer = Timer(const Duration(seconds: 1), _save);
  }

  void _saveNow() {
    if (!(_saveTimer?.isActive ?? false)) return;
    _saveTimer!.cancel();
    _save();
  }

  void _save() {
    if (_drafts.isEmpty) return; // beim Laden oder Berechnen, der alte Stand gilt noch
    try {
      context.read<AppState>().savePlan(DraftSummary.of(_drafts).openCount == 0 ? null : _plan.toJson());
    } on FileSystemException catch (e) {
      _log += 'FEHLER: Zwischenstand konnte nicht gespeichert werden: $e\n';
    }
  }

  @override
  void deactivate() {
    _saveNow();
    super.deactivate();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _lifecycle.dispose();
    _plan.dispose();
    _updateService.dispose();
    super.dispose();
  }

  String _firstLine(String s) => s.split('\n').first.trim();

  Set<String> _emailsFromSettings(SettingsModel s) {
    final raw = (s.gitlabAuthorEmail.trim().isEmpty ? s.jiraEmail : s.gitlabAuthorEmail).trim();
    final parts = raw.split(RegExp(r'[,\s]+')).map((e) => e.trim().toLowerCase()).where((e) => e.contains('@')).toSet();
    return parts;
  }

  List<GitlabCommit> _filterCommitsByEmails(List<GitlabCommit> commits, Set<String> emails) {
    if (emails.isEmpty) return commits;
    return commits.where((c) {
      final a = c.authorEmail?.toLowerCase();
      final ce = c.committerEmail?.toLowerCase();
      return (a != null && emails.contains(a)) || (ce != null && emails.contains(ce));
    }).toList();
  }

  List<TicketCommit> _sortedCommitsWithTickets(List<GitlabCommit> commits) {
    final out = <TicketCommit>[];
    for (final c in commits) {
      final t = ticketFromCommit(c.message, projectKeys: context.read<AppState>().jiraProjectKeys);
      if (t == null) continue;
      out.add(TicketCommit(at: c.createdAt, ticket: t, projectId: c.projectId, title: _firstLine(c.message)));
    }
    out.sort((a, b) => a.at.compareTo(b.at));
    return out;
  }

  /// Ändert das Ticket. Bei einem Meeting auf Wunsch gleich für alle gleichen.
  Future<void> _changeTicket(DraftLog draft, String ticket) async {
    final same = _drafts.where((d) => d.isMeeting && d.isNew && d.meetingTitle == draft.meetingTitle).toList();
    final others = same.where((d) => d != draft && d.issueKey != ticket).length;
    var entries = [draft];
    if (draft.isMeeting && others > 0) {
      final choice = await _askForAll(draft.meetingTitle!, ticket, others);
      if (choice == null || !mounted) return;
      if (choice.all) entries = {draft, ...same}.toList();
      if (choice.remember) context.read<AppState>().rememberMeetingTickets({draft.meetingTitle!: ticket});
    }
    _plan.setTicket(entries, ticket);
    _loadSummary(ticket);
  }

  Future<({bool all, bool remember})?> _askForAll(String title, String ticket, int others) {
    var remember = true;
    return showDialog<({bool all, bool remember})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Für alle gleichen Meetings?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('„$title" ist noch $others-mal mit einem anderen Ticket geplant.'),
              const SizedBox(height: 8),
              CheckboxListTile(
                value: remember,
                onChanged: (on) => setDlg(() => remember = on!),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                title: Text('Bei „Alle" als Regel merken: dieser Titel kommt künftig auf $ticket'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Abbrechen')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, (all: false, remember: false)),
              child: const Text('Nur diesen Termin'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, (all: true, remember: remember)),
              child: Text('Alle ${others + 1}'),
            ),
          ],
        ),
      ),
    );
  }

  /// Lädt den Titel eines Tickets, falls er noch fehlt.
  Future<void> _loadSummary(String ticket) async {
    if (_plan.summaries.containsKey(ticket)) return;
    final s = context.read<AppState>().settings;
    try {
      final found = await JiraApi(baseUrl: s.jiraBaseUrl, email: s.jiraEmail, apiToken: s.jiraApiToken)
          .fetchSummariesByKeys({ticket});
      if (mounted && found.isNotEmpty) _plan.addSummaries(found);
    } catch (_) {
      // nur für die Anzeige
    }
  }

  void _openReview([ReviewKind start = ReviewKind.meetings]) =>
      showReviewDialog(context, plan: _plan, period: _period, onTicketUsed: _loadSummary, start: start);

  // ---------- UI ----------

  Widget _switchedSection(BuildContext context) {
    final state = context.watch<AppState>();

    // Index 0 is Tools, so shift others by 1
    if (_tabIndex == 1) {
      // Preview
      if (state.totals.isEmpty) {
        return const Padding(
          padding: EdgeInsets.all(12.0),
          child: Text('Keine Daten für die Vorschau.'),
        );
      }
      return PreviewTable(days: state.totals);
    }

    if (_tabIndex == 2) {
      // Geplante Worklogs, die Liste selbst baut _plannedSlivers
      return const Padding(
        padding: EdgeInsets.all(12.0),
        child: Text('Noch keine geplanten Worklogs.'),
      );
    }

    // Logs (_tabIndex == 3)
    if (_log.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(12.0),
        child: Text('Noch keine Logs.'),
      );
    }
    return _buildLogBox();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final locked = !state.isAllConfigured;
    final showPlanned = _tabIndex == 2 && _drafts.isNotEmpty;

    if (state.settings.noGitlabAccount && !_shownGitlabWarning) {
      // Post-Frame callback to show dialog
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _shownGitlabWarning = true);
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Row(children: [
              Icon(Icons.warning_amber_rounded, color: Colors.orange),
              SizedBox(width: 8),
              Text('Kein GitLab Account'),
            ]),
            content: const Text(
              'Du hast angegeben, keinen GitLab Account zu haben.\n\n'
              'Die automatische Zuordnung von Jira-Tickets basierend auf deinen Commits '
              'ist daher deaktiviert. Du musst die Tickets manuell zuordnen.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Verstanden'),
              ),
            ],
          ),
        );
      });
    }

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Chronos'),
            const SizedBox(width: 12),
            Text(
              'v${_updateService.currentVersion}',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(width: 12),
            _buildUpdateWidget(),
          ],
        ),
        actionsPadding: const EdgeInsets.only(right: 12.0),
        actions: [
          _statusPill(state.isJiraConfigured, 'Jira'),
          _statusPill(state.isTimetacConfigured, 'Timetac'),
          _statusPill(state.isGitlabConfigured, 'GitLab',
              warn: state.settings.noGitlabAccount),
          const SizedBox(width: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(state.isDark ? Icons.light_mode : Icons.dark_mode),
                  onPressed: () => context.read<AppState>().toggleTheme(),
                ),
                const SizedBox(width: 6),
                Text(
                  state.isDark ? 'Dunkles Theme aktiv' : 'Helles Theme aktiv',
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 24),
          IconButton(icon: const Icon(Icons.settings), onPressed: () => showSettingsDialog(context)),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        currentIndex: _tabIndex,
        onTap: (i) => setState(() => _tabIndex = i),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.delete_sweep),
            label: 'Löschen',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.table_chart),
            label: 'Vorschau',
          ),
          BottomNavigationBarItem(icon: Icon(Icons.view_list), label: 'Geplant'),
          BottomNavigationBarItem(
            icon: Icon(Icons.receipt_long),
            label: 'Logs',
          ),
        ],
      ),
      body: Stack(
        children: [
          AbsorbPointer(
            absorbing: locked || _busy,
            child: _tabIndex == 0
                ? const DeleteModeScreen()
                : CustomScrollView(
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.all(12),
                        sliver: SliverMainAxisGroup(
                          slivers: [
                            SliverToBoxAdapter(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 12,
                                children: [
                                  _buildImportButtons(context),
                                  _buildRangePicker(context),
                                  _buildCalculateButtons(context),
                                  if (!showPlanned) _switchedSection(context) else const SizedBox.shrink(),
                                ],
                              ),
                            ),
                            if (showPlanned) ..._plannedSlivers(context, _drafts),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
          if (locked) _lockOverlay(context, state),
          if (_busy) _busyOverlay(context),
        ],
      ),
    );
  }

  // Update-Widget für die AppBar
  Widget _buildUpdateWidget() {
    if (_updateService.isChecking) {
      return const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }

    final info = _updateService.updateInfo;
    if (info == null) {
      return const SizedBox.shrink();
    }

    if (!info.updateAvailable) {
      return Tooltip(
        message: 'Aktuelle Version',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.check_circle,
              size: 16,
              color: Colors.green.shade400,
            ),
            const SizedBox(width: 4),
            Text(
              'Aktuell',
              style: TextStyle(
                fontSize: 11,
                color: Colors.green.shade400,
              ),
            ),
          ],
        ),
      );
    }

    // Update available
    return FilledButton.tonal(
      onPressed: () => showUpdateDialog(context, _updateService),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.download, size: 14),
          const SizedBox(width: 4),
          Text(
            'Update auf v${info.latestVersion}',
            style: const TextStyle(fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(bool ok, String label, {bool warn = false}) {
    final color = warn ? Colors.orange : (ok ? Colors.green : Colors.red);
    final icon = warn ? Icons.warning_amber_rounded : (ok ? Icons.check_circle : Icons.cancel);

    return Semantics(
      label: '$label ${ok ? "konfiguriert" : "fehlt"}',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(height: 2),
            Text(
              label,
              style: const TextStyle(fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  Widget _deltaLegend() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.fiber_new, size: 16, color: Colors.green),
                SizedBox(width: 4),
                Text('Neu', style: TextStyle(fontSize: 12)),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.check_circle, size: 16, color: Colors.grey),
                SizedBox(width: 4),
                Text('Duplikat', style: TextStyle(fontSize: 12)),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.warning_amber_rounded, size: 16, color: Colors.orange),
                SizedBox(width: 4),
                Text('Überlappend', style: TextStyle(fontSize: 12)),
              ],
            ),
          ],
        ),
        Text(
          '(Überlappende/Duplizierte Buchungen werden beim Buchen übersprungen)',
          style: TextStyle(
            fontStyle: FontStyle.italic,
            fontSize: 12,
          ),
        ),
      ],
    );
  }

  // Overlay wenn gesperrt
  Widget _lockOverlay(BuildContext context, AppState state) {
    final missing = <String>[];
    if (!state.isJiraConfigured) missing.add('Jira');
    if (!state.isTimetacConfigured) missing.add('Timetac (CSV-Felder)');
    if (!state.isGitlabConfigured) missing.add('GitLab');

    return Container(
      color: Colors.black54,
      alignment: Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Card(
          elevation: 8,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('🔒', style: TextStyle(fontSize: 48)),
              const SizedBox(height: 8),
              Text('App gesperrt – fehlende Einstellungen', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(
                'Bitte vervollständige die folgenden Bereiche in den Einstellungen:\n• ${missing.join('\n• ')}',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => showSettingsDialog(context),
                icon: const Icon(Icons.settings),
                label: const Text('Einstellungen öffnen'),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  // Overlay beim Berechnen/Senden
  Widget _busyOverlay(BuildContext context) {
    return Container(
      color: Colors.black38,
      alignment: Alignment.center,
      child: Card(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 8),
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Text(_busyText ?? 'Bitte warten…'),
            const SizedBox(width: 8),
          ]),
        ),
      ),
    );
  }

  void _insertLog(int index, DateTime start, {bool isPause = false, bool isDoctorAppointment = false}) {
    final minutes = isPause ? 15 : (isDoctorAppointment ? 60 : 5);
    _plan.edit((drafts) => drafts.insertAndShift(
          index,
          DraftLog(
            start: start,
            end: start.add(Duration(minutes: minutes)),
            issueKey: (isPause || isDoctorAppointment) ? '' : context.read<AppState>().settings.fallbackIssueKey,
            note: isPause ? 'Pause' : (isDoctorAppointment ? 'Bezahlte Nichtarbeitszeit' : ''),
            isManuallyModified: true,
            isPause: isPause,
            isDoctorAppointment: isDoctorAppointment,
          ),
        ));
  }

  List<Widget> _plannedSlivers(BuildContext context, List<DraftLog> drafts) {
    final period = _period;
    final shown = drafts.where((d) => period.contains(d.start)).toList();
    final byDay = <String, List<DraftLog>>{};
    for (final d in shown) {
      if (_onlyToCheck && !d.needsCheck) continue;
      final key = DateFormat('dd.MM.yyyy').format(d.start);
      (byDay[key] ??= []).add(d);
    }
    final dayKeys = byDay.keys.toList()
      ..sort((a, b) {
        final dateA = DateFormat('dd.MM.yyyy').parse(a);
        final dateB = DateFormat('dd.MM.yyyy').parse(b);
        return dateA.compareTo(dateB);
      });

    final openTitles = shown.where((d) => d.hasOpenTitleSuggestion).length;
    final toCheck = shown.where((d) => d.needsCheck).length;
    final skippedTitles = {for (final s in _plan.openSkipped) s.meetingTitle};

    // Berechne maximale Ticket-Breite basierend auf der längsten Ticket-Nummer
    final maxTicketLength = drafts.fold<int>(0, (max, d) => d.issueKey.length > max ? d.issueKey.length : max);
    // Monospace-Schrift: ca. 8.5px pro Zeichen + etwas Puffer
    final ticketWidth = (maxTicketLength * 8.5 + 12).clamp(80.0, 200.0);

    final header = Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12.0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Geplante Worklogs', style: Theme.of(context).textTheme.titleMedium),
              TextButton.icon(
                onPressed: _plan.resetAll,
                icon: const Icon(Icons.restore, size: 16),
                label: const Text('Alle Zeitänderungen zurücksetzen'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonalIcon(
                onPressed: _openReview,
                icon: const Icon(Icons.checklist),
                label: const Text('Durcharbeiten'),
              ),
              const Text('Gleiche Meetings und Tickets gesammelt prüfen und ändern'),
              if (skippedTitles.isNotEmpty)
                TextButton.icon(
                  onPressed: () => _openReview(ReviewKind.skipped),
                  icon: const Icon(Icons.event_busy, size: 18),
                  label: Text('${skippedTitles.length} Termin(e) zählen nicht als Meeting. Bitte prüfen'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _deltaLegend(),
          const SizedBox(height: 12),
          PeriodOverview(
            drafts: drafts,
            period: period,
            onChanged: (period) => setState(() => _chosenPeriod = period),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilterChip(
                label: Text('Nur zu prüfende ($toCheck)'),
                selected: _onlyToCheck,
                onSelected: toCheck == 0 && !_onlyToCheck ? null : (on) => setState(() => _onlyToCheck = on),
              ),
              if (openTitles > 0)
                Text('$openTitles Meeting(s) mit Titelvorschlag. Ohne deine Auswahl wird der Originaltitel gebucht.'),
            ],
          ),
          const SizedBox(height: 16),
          if (dayKeys.isEmpty) const Text('Nichts mehr zu prüfen.'),
        ]),
      ),
    );

    // Nur sichtbare Tage werden gezeichnet, ein ganzes Jahr hat sonst tausende Zeilen
    return [
      SliverToBoxAdapter(child: header),
      SliverList.builder(
        itemCount: dayKeys.length,
        itemBuilder: (context, index) {
          final day = dayKeys[index];
          return Card(
            margin: const EdgeInsets.only(top: 12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
            Builder(builder: (context) {
              final dayLogs = drafts.where((d) => isSameDay(d.start, byDay[day]!.first.start));
              // Gesamtdauer: Pausen ausschließen, bezahlte Nichtarbeitszeit einschließen
              final totalDuration = dayLogs
                .where((log) => !log.isPause)  // Pausen nicht mitzählen
                .fold<Duration>(
                  Duration.zero,
                  (sum, log) => sum + log.duration,
                );
              final hours = totalDuration.inHours;
              final minutes = totalDuration.inMinutes.remainder(60);
              final totalStr = '${hours}h ${minutes.toString().padLeft(2, '0')}m';
              
              return Row(
                children: [
                  Text(day, style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(width: 8),
                  Text(
                    '($totalStr)',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: () => _plan.resetDay(byDay[day]!.first.start),
                    icon: const Icon(Icons.restore, size: 16),
                    label: const Text('Zeitänderungen zurücksetzen'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
                ],
              );
            }),
            const SizedBox(height: 8),
            for (final w in byDay[day]!)
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 2),
                child: Builder(builder: (_) {
                  final idx = _drafts.indexOf(w);
                  final canUp = _drafts.canMerge(w, above: true);
                  final canDown = _drafts.canMerge(w, above: false);

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Insert Divider BEFORE first log of day
                      if (w == byDay[day]!.first)
                        InsertDivider(
                          onInsertWorklog: () {
                             // Insert before this log
                             // Start = w.start - 5min
                             final start = w.start.subtract(const Duration(minutes: 5));
                             _insertLog(idx, start);
                          },
                          onInsertPause: () {
                             final start = w.start.subtract(const Duration(minutes: 15));
                             _insertLog(idx, start, isPause: true);
                          },
                          onInsertDoctorAppointment: () {
                             final start = w.start.subtract(const Duration(minutes: 60));
                             _insertLog(idx, start, isDoctorAppointment: true);
                          },
                        ),

                      DraftLogTile(
                        key: ValueKey(w),
                        draft: w,
                        ticketWidth: ticketWidth,
                        canMergeUp: canUp,
                        canMergeDown: canDown,
                        onChanged: () => _plan.edit((_) {}),
                        onSplit: () => _plan.edit((drafts) => drafts.split(w)),
                        onMerge: (up) => _plan.edit((drafts) => drafts.merge(w, above: up)),
                        onTimeChanged: (s, e) => _plan.edit((drafts) => drafts.changeTime(w, s, e)),
                        onDelete: () => _plan.edit((drafts) => drafts.deleteAndClose(w)),
                        onTitleChosen: (title) => _plan.chooseTitle(w, title),
                        onConfirmed: () => _plan.confirm([w]),
                        onTicketChanged: (newKey) => _changeTicket(w, newKey),
                        onPickTicket: () => showIssuePicker(
                          context,
                          originalKey: w.issueKey,
                          suggestions: {for (final s in w.ticketSuggestions) s: _plan.summaries[s] ?? ''},
                          title: 'Ticket für ${DateFormat('dd.MM.yyyy HH:mm').format(w.start)} ändern',
                        ),
                      ),
                      // Insert Divider
                      InsertDivider(
                        onInsertWorklog: () {
                           // Insert after this log
                           // Default start is this log's end
                           _insertLog(idx + 1, w.end);
                        },
                        onInsertPause: () {
                           _insertLog(idx + 1, w.end, isPause: true);
                        },
                        onInsertDoctorAppointment: () {
                           _insertLog(idx + 1, w.end, isDoctorAppointment: true);
                        },
                      ),
                    ],
                  );
                }),
              ),
                ],
              ),
            ),
          );
        },
      ),
    ];
  }

  Future<void> _loadLatestTimetacCsv() async {
    File? file;
    try {
      final downloads = downloadsDirectory();
      if (downloads != null) file = await findLatestTimetacCsv(downloads, context.read<AppState>().settings);
    } on FileSystemException catch (e) {
      _log += 'FEHLER Download-Ordner: $e\n';
    }
    if (!mounted) return;
    if (file == null) {
      await showMessageDialog(context, 
        'Kein Timetac-Export gefunden',
        'Im Download-Ordner liegt keine CSV-Datei mit den eingestellten Timetac-Spalten.\n\n'
            'Exportiere sie zuerst in Timetac oder wähle die Datei über „Timetac CSV laden" aus.',
      );
      return;
    }
    await _loadTimetacCsv(file);
  }

  Future<void> _loadTimetacCsv(File file) async {
    if (!await _confirmDiscard() || !mounted) return;
    final state = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    final List<String> missing;
    try {
      final bytes = await file.readAsBytes();
      final modified = await file.lastModified();
      final parsed = TimetacCsvParser.parseWithConfig(bytes, state.settings);
      missing = TimetacCsvParser.missingColumns(bytes, state.settings);
      if (!mounted) return;

      final name = file.uri.pathSegments.last;
      final days = parsed.map((r) => r.date).toSet().toList()..sort();
      final fmt = DateFormat('dd.MM.yyyy');
      _plan.clear();
      final period = days.isEmpty ? 'keine Tage' : '${fmt.format(days.first)} – ${fmt.format(days.last)}';
      setState(() {
        state.timetac = parsed;
        _log = 'CSV geladen: $name vom ${DateFormat('dd.MM.yyyy HH:mm').format(modified)}, '
            '${parsed.length} Zeilen, $period (${days.length} Tage)\n';
      });
      messenger.showSnackBar(SnackBar(content: Text('$name geladen: $period')));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(const SnackBar(content: Text('CSV-Import fehlgeschlagen')));
      setState(() => _log += 'FEHLER CSV-Import: $e\n');
      return;
    }

    if (missing.isNotEmpty) {
      setState(() => _log += 'WARNUNG: Spalten nicht gefunden: ${missing.join(', ')}\n');
      await showMessageDialog(context, 
        'Spalten nicht gefunden',
        'Diese Spalten aus den Einstellungen fehlen in der CSV-Datei: ${missing.join(', ')}\n\n'
            'Chronos nimmt dafür eine feste Position, die falsch sein kann. '
            'Bitte prüfe die Vorschau und die Spaltennamen unter Einstellungen → Timetac.',
      );
    }
  }

  /// Lädt Termine über [read] und übernimmt sie. `null` = vom Benutzer abgebrochen.
  Future<void> _loadCalendar(Future<List<IcsEvent>?> Function() read) async {
    if (!await _confirmDiscard() || !mounted) return;
    final state = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final events = await read();
      if (events == null || !mounted) return;
      clearIcsDayCache();
      clearIcsRangeCache();
      _plan.clear();
      setState(() {
        state.icsEvents = events;
        _log += 'Kalender geladen: ${events.length} Termine\n';
      });
      messenger.showSnackBar(SnackBar(content: Text('Kalender geladen: ${events.length} Termine')));
    } catch (e) {
      if (!mounted) return;
      setState(() => _log += 'FEHLER Kalender: $e\n');
      await showMessageDialog(context, 'Kalender konnte nicht geladen werden', '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Zeitraum der geladenen CSV, sonst Anfang des Vormonats bis heute.
  Future<List<IcsEvent>> _readFromOutlook() {
    final days = context.read<AppState>().timetac.map((r) => r.date).toList()..sort();
    final now = DateTime.now();
    final from = days.isEmpty ? DateTime(now.year, now.month - 1) : days.first;
    final to = days.isEmpty ? now : days.last;
    final fmt = DateFormat('dd.MM.yyyy');
    _log += 'Lese Outlook-Kalender ${fmt.format(from)} – ${fmt.format(to)}…\n';
    return readOutlookCalendar(from, to);
  }

  Future<List<IcsEvent>?> _readFromIcsFile() async {
    final selfEmail = context.read<AppState>().settings.jiraEmail;
    final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['ics']);
    final path = picked?.path;
    if (path == null) return null;
    return parseIcs(await File(path).readAsString(), selfEmail: selfEmail).events;
  }

  Widget _buildImportButtons(BuildContext context) {
    final state = context.watch<AppState>();
    String fmt(Duration d) => formatDuration(d);
    final ttSum = state.timetac.fold<Duration>(Duration.zero, (p, e) => p + e.duration);
    final evSum = state.totals.fold<Duration>(Duration.zero, (sum, day) => sum + day.meetingsTotal);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12.0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Datenquellen', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Row(children: [
            FilledButton.icon(
              onPressed: () async {
                setState(() => _busy = true);
                try {
                  final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['csv']);
                  final path = picked?.path;
                  if (path != null) await _loadTimetacCsv(File(path));
                } finally {
                  if (mounted) setState(() => _busy = false);
                }
              },
              icon: const Icon(Icons.table_chart),
              label: const Text('Timetac CSV laden'),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () async {
                setState(() => _busy = true);
                try {
                  await _loadLatestTimetacCsv();
                } finally {
                  if (mounted) setState(() => _busy = false);
                }
              },
              icon: const Icon(Icons.download_done),
              label: const Text('Neueste aus Downloads'),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Info zu CSV-Import',
              icon: const Icon(Icons.info_outline),
              onPressed: () {
                showMessageDialog(context, 
                  'Timetac CSV-Datei bekommen - Anleitung',
                  'Schritt 1: Öffne Timetac.\n'
                      'Schritt 2: Wechsle zum Tab "Stundenabrechnung".\n'
                      'Schritt 3: Gebe in die Datumsfelder jeweils das Start- und Enddatum ein für den Zeitraum den du buchen willst (Am Besten gleich wie bei Outlook)\n'
                      'Schritt 4: Drücke auf den Aktualisieren-Button.\n'
                      'Schritt 5: Klicke rechts auf den Button "Exportieren als CSV-Datei".\n'
                      'Schritt 6: Klicke im geöffneten Dialog auf "Herunterladen".\n'
                      'Schritt 7: In dieser Anwendung die CSV-Datei importieren und kurz warten.\n',
                );
              },
            ),
            const SizedBox(width: 12),
            Text(ttSum == Duration.zero ? '—' : 'Summe Timetac: ${fmt(ttSum)}'),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            if (Platform.isWindows) ...[
              FilledButton.icon(
                onPressed: () => _loadCalendar(_readFromOutlook),
                icon: const Icon(Icons.event),
                label: const Text('Aus Outlook laden'),
              ),
              const SizedBox(width: 8),
            ],
            OutlinedButton.icon(
              onPressed: () => _loadCalendar(_readFromIcsFile),
              icon: const Icon(Icons.upload_file),
              label: const Text('Outlook .ics laden'),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Info zu ICS-Import',
              icon: const Icon(Icons.info_outline),
              onPressed: () {
                showMessageDialog(context, 
                  'Kalender laden',
                  '„Aus Outlook laden" liest den Kalender direkt aus dem klassischen Outlook. Es muss installiert sein, '
                      'aber nicht geöffnet. Beim ersten Mal musst du dich dort einmal mit deinem Firmenkonto anmelden und warten, '
                      'bis alle Ordner geladen sind. Lade zuerst die Timetac-CSV, dann passt der Zeitraum.\n\n'
                      'Alternativ über eine ICS-Datei:\n'
                  'Schritt 1: Outlook (Classic) öffnen (WICHTIG! Es muss wirklich Outlook Classic sein.)\n'
                      'Schritt 2: Links auf den Kalendar-Tab wechseln.\n'
                      'Schritt 3: Oben auf den Reiter "Datei" klicken.\n'
                      'Schritt 4: Links im Menü "Kalendar speichern" klicken.\n'
                      'Schritt 5: Im Explorer-Fenster unten auf "Weitere Optionen" klicken\n'
                      'Schritt 6: Bei Datumsbereich "Datum angeben..." auswählen und gewünschtes Beginn- und Enddatum für die Zeitbuchung wählen (Am Besten gleich wie bei Timetac).\n'
                      'Schritt 7: Bei Detail "Alle Details" auswählen.\n'
                      'Schritt 8: Bei Erweitert auf ">> Einblenden" klicken.\n'
                      'Schritt 9: "Details von als privat markierten Elementen einschließen" aktivieren.\n'
                      'Schritt 10: Auf "OK" klicken und die Datei irgendwo speichern, warten bis Outlook alles exportiert hat.\n'
                      'Schritt 11: In dieser Anwendung die ICS-Datei importieren und etwas länger warten (Keine Sorge, das ist normal, dass sich das Programm kurz aufhängt).\n',
                );
              },
            ),
            const SizedBox(width: 12),
            Text(evSum == Duration.zero ? '—' : 'Meetings (gemergt) gesamt: ${fmt(evSum)}'),
          ]),
        ]),
      ),
    );
  }

  Widget _buildRangePicker(BuildContext context) {
    final state = context.watch<AppState>();
    final activeRange = state.range;
    final dates = {
      ...state.timetac.map((e) => e.date),
      ...state.icsEvents.map((e) => DateTime(e.start.year, e.start.month, e.start.day)),
    }.toList()
      ..sort();
    final minDate = dates.isNotEmpty ? dates.first : DateTime.now();
    final maxDate = dates.isNotEmpty ? dates.last : DateTime.now();
    
    final isRangeMode = state.dateSelectionRangeMode;
    final selectedCount = state.selectedDates.length;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12.0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Datumsbereich', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Row(children: [
            FilledButton.tonalIcon(
              onPressed: dates.isEmpty
                  ? null
                  : () => _pickDays(minDate, maxDate),
              icon: Icon(isRangeMode ? Icons.date_range : Icons.check_box_outlined),
              label: Text(
                isRangeMode
                    ? (activeRange == null
                        ? 'Zeitraum wählen'
                        : '${DateFormat('dd.MM.yyyy').format(activeRange.start)} – '
                            '${DateFormat('dd.MM.yyyy').format(activeRange.end)}')
                    : (selectedCount == 0
                        ? 'Tage auswählen'
                        : '$selectedCount ${selectedCount == 1 ? 'Tag' : 'Tage'} ausgewählt'),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
  
  void _showProgress(String text) {
    if (mounted) setState(() => _busyText = text);
  }

  /// Fragt nach, bevor ungebuchte Änderungen verloren gehen.
  Future<bool> _confirmDiscard() async {
    if (!_drafts.any((d) => d.isManuallyModified && d.isNew)) return true;
    return await _confirm(
      'Änderungen verwerfen?',
      'Geänderte Zeiten und Texte der geplanten Worklogs sind noch nicht gebucht und gehen dabei verloren. '
          'Gewählte Tickets, Titel und Bestätigungen bleiben erhalten.',
      'Verwerfen',
    );
  }

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Abbrechen')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
          ],
        ),
      ) ??
      false;

  /// Monate mit Arbeitszeit, für die der Kalender keinen einzigen Termin enthält.
  List<String> _monthsWithoutEvents(AppState state, List<DateTime> days) {
    if (state.icsEvents.any((e) => (e.rrule ?? '').isNotEmpty)) return const []; // Serien reichen über Monate
    final withEvents = {for (final e in state.icsEvents) (e.start.year, e.start.month)};
    return {
      for (final d in days)
        if (!withEvents.contains((d.year, d.month)) && state.workWindowsForDay(d).isNotEmpty)
          DateFormat('MMMM yyyy', 'de_DE').format(d),
    }.toList();
  }

  Future<void> _pickDays(DateTime minDate, DateTime maxDate) async {
    final picked = await showDayPicker(context, minDate, maxDate);
    if (picked == null || !mounted || !await _confirmDiscard() || !mounted) return;
    final state = context.read<AppState>();
    final fmt = DateFormat('dd.MM.yyyy');
    final range = picked.range;
    _plan.clear();
    setState(() {
      if (range != null) {
        state.selectRange(range);
        _log += 'Zeitraum: ${fmt.format(range.start)} – ${fmt.format(range.end)}\n';
      } else {
        state.selectDays(picked.days);
        _log += 'Einzeltage: ${picked.days.length} Tage ausgewählt\n';
      }
    });
  }

  Widget _buildCalculateButtons(BuildContext context) {
    final state = context.watch<AppState>();
    final locked = !state.isAllConfigured;
    final canCalculate = !locked && state.hasCsv && state.hasIcs;
    final canCompare = _daysToCompare(state).isNotEmpty && !_busy;
    final comparesPeriod = _drafts.isNotEmpty && !_period.isEverything;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Row(children: [
              FilledButton.icon(
                onPressed: canCalculate
                    ? () async {
                        if (await _confirmDiscard() && context.mounted) await _calculate(context);
                      }
                    : null,
                icon: const Icon(Icons.calculate),
                label: const Text('Berechnen'),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: locked || _drafts.isEmpty ? null : () => _bookToJira(context),
                icon: const Icon(Icons.send),
                label: Text(_period.isEverything ? 'Buchen (Jira)' : 'Buchen: ${_period.label}'),
              ),
              const SizedBox(width: 64), // Mehr Abstand
              FilledButton.icon(
                onPressed: canCompare ? () => _compareWithTimetac(context) : null,
                icon: const Icon(Icons.compare_arrows),
                label: Text(comparesPeriod ? 'Zeiten vergleichen: ${_period.label}' : 'Zeiten vergleichen'),
              ),
              const SizedBox(width: 16),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Vollständig'), icon: Icon(Icons.checklist, size: 16)),
                  ButtonSegment(value: true, label: Text('Nur Ausreißer'), icon: Icon(Icons.warning_amber, size: 16)),
                ],
                selected: {state.settings.timeCheckOutlierModeOnly},
                onSelectionChanged: canCompare ? (selected) {
                  setState(() {
                    state.settings.timeCheckOutlierModeOnly = selected.first;
                  });
                  state.savePrefs();
                } : null,
                style: ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  textStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12)),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Info zu Vergleichsmodi',
                icon: Icon(
                  Icons.info_outline,
                  size: 18,
                  color: canCompare ? null : Colors.grey,
                ),
                onPressed: () {
                  showMessageDialog(context, 
                    'Vergleichsmodi',
                    '🔍 Vollständig:\n'
                    'Vergleicht alle Aspekte zwischen Timetac und Jira:\n'
                    '• Arbeitsbeginn\n'
                    '• Arbeitsende\n'
                    '• Pausenzeiten\n'
                    '• Netto-Arbeitszeit\n\n'
                    '⚠️ Nur Ausreißer:\n'
                    'Meldet nur Jira-Buchungen die problematisch sind:\n'
                    '• Jira startet VOR dem Timetac-Arbeitsbeginn\n'
                    '• Jira endet NACH dem Timetac-Arbeitsende\n'
                    '• Jira während einer Pause gebucht\n'
                    '• Jira an Abwesenheitstagen (Krank, Urlaub, etc.)\n\n'
                    'Tipp: "Nur Ausreißer" ignoriert, wenn Jira später startet oder früher endet als Timetac.',
                  );
                },
              ),
            ]),
            if (!state.hasCsv || !state.hasIcs)
              const Text(
                'CSV und Kalender laden, um „Berechnen" zu aktivieren.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLogBox() {
    const shownLines = 1000; // ein ganzes Jahr hat weit mehr
    final lines = _log.split('\n');
    final hidden = lines.length > shownLines ? lines.length - shownLines : 0;
    return Card(
        child: Padding(
          padding: const EdgeInsets.all(12.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: () => Clipboard.setData(ClipboardData(text: _log)),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Ganzes Log kopieren'),
              ),
              if (hidden > 0) Text('Hier stehen die letzten $shownLines Zeilen, $hidden ältere sind ausgeblendet.'),
              SelectableText(
                lines.skip(hidden).join('\n'),
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ],
          ),
        ),
      );
  }

  Future<void> _calculate(BuildContext context) async {
    final state = context.read<AppState>();
    final jira = JiraApi(
      baseUrl: state.settings.jiraBaseUrl,
      email: state.settings.jiraEmail,
      apiToken: state.settings.jiraApiToken,
    );

    final warnings = <String>[];

    setState(() {
      _busy = true;
      _log += 'Berechne…\n';
    });
    _plan.clear();

    try {
      clearIcsDayCache(); // defensiv
      _showProgress('Lade Jira-Projekte…');
      await state.loadJiraProjectKeys();

      // CSV-Tage ermitteln
      final csvDaysSet = state.timetac.map((t) => DateTime(t.date.year, t.date.month, t.date.day)).toSet();
      if (csvDaysSet.isEmpty) {
        _log += 'Hinweis: Keine CSV-Daten geladen.\n';
        setState(() => _busy = false);
        return;
      }

      var csvDays = csvDaysSet.toList()..sort();
      late DateTime rangeStart, rangeEnd;
      
      final effectiveDates = state.effectiveSelectedDates;

      if (effectiveDates.isNotEmpty) {
        final sortedDates = effectiveDates.toList()..sort();
        rangeStart = sortedDates.first;
        rangeEnd = sortedDates.last;
        
        // In individual days mode, filter CSV days to only selected dates
        if (!state.dateSelectionRangeMode) {
          csvDays = csvDays.where((d) => effectiveDates.contains(d)).toList();
        } else {
          csvDays = csvDays.where((d) => !d.isBefore(rangeStart) && !d.isAfter(rangeEnd)).toList();
        }
        
        _log += state.dateSelectionRangeMode
            ? 'Zeitraum aktiv: ${DateFormat('dd.MM.yyyy').format(rangeStart)} – ${DateFormat('dd.MM.yyyy').format(rangeEnd)}\n'
            : 'Einzeltage: ${effectiveDates.length} Tage ausgewählt\n';
      } else {
        rangeStart = csvDays.first;
        rangeEnd = csvDays.last;
      }

      _log += 'CSV-Tage erkannt: ${csvDaysSet.length} (im Zeitraum: ${csvDays.length})\n';
      if (csvDays.isEmpty) {
        _log += 'Hinweis: Im gewählten Zeitraum wurden keine CSV-Tage gefunden.\n';
        setState(() => _busy = false);
        return;
      }

      // Meetings für Zeitraum vorbereiten (Fast-Cache)
      prepareUserMeetingsRange(
        allEvents: state.icsEvents,
        userEmail: state.settings.jiraEmail,
        from: rangeStart,
        to: rangeEnd,
      );

      // GitLab vorbereiten
      final s = state.settings;
      final lookbackStart = rangeStart.subtract(Duration(days: s.gitlabLookbackDays));
      final until = rangeEnd.add(const Duration(days: 1));
      final authorEmails = _emailsFromSettings(s);

      List<TicketCommit> ordered = [];
      state.gitlabCommits = [];

      if (!s.noGitlabAccount && s.gitlabBaseUrl.isNotEmpty && s.gitlabToken.isNotEmpty && s.gitlabProjectIds.isNotEmpty) {
        final api = GitlabApi(baseUrl: s.gitlabBaseUrl, token: s.gitlabToken);
        final ids = s.gitlabProjectIdList;

        final allFetched = <GitlabCommit>[];
        final perProject = <String, int>{};
        int totalFetched = 0;

        _showProgress('Lade GitLab-Commits aus ${ids.length} Projekt(en)…');
        await mapParallel(ids, 4, (id) async {
          final List<GitlabCommit> commits;
          try {
            commits = await api.fetchCommits(
              projectId: id,
              since: lookbackStart,
              until: until,
            );
          } catch (e) {
            warnings.add('GitLab-Projekt ${s.gitlabProjectNames[id] ?? id} konnte nicht geladen werden ($e). '
                'Arbeitszeit kann dadurch auf dem falschen Ticket landen.');
            return;
          }
          allFetched.addAll(commits);
          totalFetched += commits.length;
          perProject[id] = (perProject[id] ?? 0) + commits.length;
        });

        state.gitlabCommits = allFetched;

        _log += 'GitLab-Commits geladen: $totalFetched\n';
        for (final id in ids) {
          _log += '  • Projekt ${s.gitlabProjectNames[id] ?? id}: ${perProject[id] ?? 0}\n';
        }

        final before = state.gitlabCommits.length;
        final filtered = _filterCommitsByEmails(state.gitlabCommits, authorEmails);
        final after = filtered.length;
        _log += 'Commits nach Autor-Filter: $after (von $before) — Filter: '
            '${authorEmails.isEmpty ? '(leer → Jira-Mail verwendet)' : authorEmails.join(', ')}\n';

        ordered = _sortedCommitsWithTickets(filtered);
        _log += 'Commits mit Ticket-Präfix (nach Filter): ${ordered.length}\n';

        final months = countCommitsByMonth(
          csvDays.where((d) => state.workWindowsForDay(d).isNotEmpty),
          loaded: allFetched.map((c) => c.createdAt),
          own: filtered.map((c) => c.createdAt),
          withTicket: ordered.map((c) => c.at),
        );
        for (final m in months) {
          _log += '  • ${m.name}: ${m.loaded} geladen, ${m.own} eigene, ${m.withTicket} mit Ticket\n';
        }
        final missingCommits = missingCommitsWarning(months);
        if (missingCommits != null) warnings.add(missingCommits);
      } else {
        _log += 'GitLab deaktiviert – kein Commit-basiertes Routing.\n';
      }

      final missingMonths = _monthsWithoutEvents(state, csvDays);
      if (missingMonths.isNotEmpty) {
        warnings.add('Der geladene Kalender enthält keinen einzigen Termin für: ${missingMonths.join(', ')}. '
            'Lade ihn für den ganzen Zeitraum neu, sonst werden Meetings als Arbeit gebucht.');
      }

      _showProgress('Berechne ${csvDays.length} Tage…');
      final dayLog = StringBuffer();
      final allDrafts = <DraftLog>[];
      final builder = DraftBuilder(
        state: state,
        commits: ordered,
        titleChoices: _plan.titleChoices,
        log: dayLog.write,
      );

      for (final day in csvDays) {
        allDrafts.addAll(builder.buildDay(day).where((d) => d.duration.inMinutes >= 1));
      }
      allDrafts.forEach(_plan.applyChoices);

      _log += dayLog.toString();

      try {
        await state.refreshDuplicateState(
          allDrafts,
          onProgress: (done, total) => _showProgress('Gleiche mit Jira ab: Ticket $done von $total…'),
        );
      } catch (e) {
        warnings.add('Der Abgleich mit Jira ist fehlgeschlagen ($e). '
            'Bereits gebuchte Einträge sind deshalb nicht markiert. '
            'Vor dem Buchen wird der Abgleich wiederholt.');
      }

      await _suggestFromJiraActivity(jira, allDrafts);

      final tickets = {
        for (final d in allDrafts)
          if (!d.shouldSkipBooking) ...{d.issueKey, ...d.ticketSuggestions},
      }..remove('');
      _showProgress('Lade Titel von ${tickets.length} Tickets…');
      final summaries = await jira.fetchSummariesByKeys(tickets);
      _log += 'Jira Summaries geholt: ${summaries.length}/${tickets.length}\n';

      _plan
        ..replace(allDrafts, skipped: builder.skipped)
        ..addSummaries(summaries);
      setState(() {
        _chosenPeriod = PeriodFilter.startFor(allDrafts);
        _onlyToCheck = false;
      });

      if (allDrafts.isEmpty) {
        _log += 'Hinweis: Keine Worklogs erzeugt. Prüfe CSV/ICS, Zeitraum und Commit-Filter.\n';
      }

      _log += 'Drafts: ${allDrafts.length}\n';
    } catch (e, st) {
      _log += 'EXCEPTION in Berechnung: $e\n$st\n';
      warnings.add('Die Berechnung wurde abgebrochen: $e');
    } finally {
      setState(() {
        _tabIndex = 2; // Wechsle zu "Geplante Worklogs" Tab
        _busy = false;
        _busyText = null;
      });
    }

    if (warnings.isNotEmpty) {
      setState(() => _log += warnings.map((w) => 'WARNUNG: $w\n').join());
      if (mounted) await showMessageDialog(context, 'Bitte prüfen', warnings.join('\n\n'));
    }
  }

  /// Sucht für offene Arbeit an Tagen ohne Commits, welche Tickets an dem Tag in
  /// Jira bearbeitet wurden. Das sind nur Vorschläge, ohne sie geht es auch.
  Future<void> _suggestFromJiraActivity(JiraApi jira, List<DraftLog> drafts) async {
    final state = context.read<AppState>();
    final accountId = state.jiraAccountId;
    final guessed = drafts
        .where((d) => d.isWork && d.isNew && (d.question != null || state.settings.noGitlabAccount))
        .toList();
    if (accountId == null || guessed.isEmpty) return;

    DateTime dayOf(DraftLog d) => DateTime(d.start.year, d.start.month, d.start.day);
    final days = {for (final d in guessed) dayOf(d)}.toList();
    var done = 0;
    try {
      final found = await mapParallel(days, 4, (day) async {
        final tickets = await jira.fetchTicketsTouchedOn(day, accountId);
        _showProgress('Suche Vorschläge in Jira: Tag ${++done} von ${days.length}…');
        return tickets;
      });
      final byDay = {for (final (i, day) in days.indexed) day: found[i]};
      for (final d in guessed) {
        d.ticketSuggestions = byDay[dayOf(d)]!;
      }
      _log += 'Jira-Aktivität: Vorschläge für ${found.where((t) => t.isNotEmpty).length} von ${days.length} Tagen\n';
    } catch (e) {
      _log += 'Jira-Aktivität nicht verfügbar, deshalb keine Vorschläge: $e\n';
    }
  }

  Future<void> _bookToJira(BuildContext context) async {
    final state = context.read<AppState>();

    if (_drafts.isEmpty) {
      setState(() => _log += 'Keine Worklogs zu senden.\n');
      await showMessageDialog(context, 'Buchen', 'Keine Worklogs zu senden.');
      return;
    }
    if (!state.isJiraConfigured) {
      setState(() => _log += 'FEHLER: Jira-Zugangsdaten fehlen.\n');
      await showMessageDialog(context, 'Buchen fehlgeschlagen', 'Jira-Zugangsdaten fehlen.');
      return;
    }

    final period = _period;
    final drafts = _drafts.where((d) => period.contains(d.start)).toList();
    final months = PeriodFilter.monthsOf(drafts);
    if (months.length > 1) {
      final summary = DraftSummary.of(drafts);
      final confirmed = await _confirm(
        '${months.length} Monate auf einmal buchen?',
        '${summary.openCount} Einträge mit zusammen ${formatDuration(summary.open)} werden in Jira angelegt.'
            '${summary.toCheck == 0 ? '' : '\n${summary.toCheck} davon sind noch zu prüfen.'}\n\n'
            'Wähle oben einen Monat, wenn du lieber Monat für Monat buchen möchtest.',
        'Alles buchen',
      );
      if (!confirmed || !context.mounted) return;
    }

    setState(() {
      _busy = true;
      _busyText = 'Prüfe vorhandene Buchungen in Jira…';
      _log += 'Prüfe vorhandene Buchungen in Jira…\n';
    });

    // Direkt vor dem Buchen neu abgleichen: Seit dem Berechnen können Tickets
    // geändert oder Einträge gebucht worden sein.
    try {
      await state.refreshDuplicateState(
        drafts,
        onProgress: (done, total) => _showProgress('Prüfe vorhandene Buchungen: Ticket $done von $total…'),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyText = null;
        _log += 'FEHLER: Abgleich mit Jira fehlgeschlagen, nichts gebucht: $e\n';
      });
      await showMessageDialog(context, 
        'Nichts gebucht',
        'Die vorhandenen Buchungen konnten nicht aus Jira geladen werden. '
            'Um Doppelbuchungen zu vermeiden, wurde nichts gesendet.\n\n$e',
      );
      return;
    }
    if (!mounted || !context.mounted) return;
    setState(() => _log += 'Sende an Jira…\n');

    // Progress-Dialog mit ValueNotifier für Live-Updates
    var stopped = false;
    final progressNotifier = ValueNotifier<(int, int, String)>((0, 1, 'Vorbereitung...'));
    
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Buche Worklogs...'),
          content: ValueListenableBuilder<(int, int, String)>(
            valueListenable: progressNotifier,
            builder: (_, value, __) {
              final (current, total, label) = value;
              final progress = total > 0 ? current / total : 0.0;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 16),
                  Text('Eintrag $current / $total'),
                  const SizedBox(height: 8),
                  Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                ],
              );
            },
          ),
          actions: [
            TextButton(
              onPressed: () {
                stopped = true;
                progressNotifier.value = (progressNotifier.value.$1, progressNotifier.value.$2, 'Wird angehalten…');
              },
              child: const Text('Anhalten'),
            ),
          ],
        ),
      ),
    );

    try {
      final jira = JiraApi(
        baseUrl: state.settings.jiraBaseUrl,
        email: state.settings.jiraEmail,
        apiToken: state.settings.jiraApiToken,
      );
      final worklogApi = JiraWorklogApi(
        baseUrl: state.settings.jiraBaseUrl,
        email: state.settings.jiraEmail,
        apiToken: state.settings.jiraApiToken,
      );

      // ---------- Delta-Filter anwenden ----------
      final skippedDrafts = <DraftLog>[];
      final draftsToSend = <DraftLog>[];

      for (final d in drafts) {
        // Pausen und Arzttermine niemals buchen
        if (d.shouldSkipBooking) continue;
        
        final isDeltaProtected =
            state.deltaModeEnabled && (d.deltaState == DeltaState.duplicate || d.deltaState == DeltaState.overlap);

        if (isDeltaProtected) {
          skippedDrafts.add(d);
        } else {
          draftsToSend.add(d);
        }
      }

      // Wenn alles nur Duplikat/Overlap ist → nichts senden, Infos anzeigen
      if (draftsToSend.isEmpty) {
        final skippedCount = skippedDrafts.length;

        _log += 'Delta-Modus: Keine Worklogs gesendet, '
            '$skippedCount Eintrag(e) wegen Duplikat/Überlappung übersprungen.\n';

        final skippedDetails = skippedDrafts.take(25).map((d) {
          final reason = d.deltaState == DeltaState.duplicate ? 'Duplikat' : 'Überlappung';
          return '$reason: ${d.issueKey} '
              '${DateFormat('dd.MM.yyyy HH:mm').format(d.start)}–${DateFormat('HH:mm').format(d.end)} '
              '(${formatDuration(d.duration)}) '
              '${d.note}';
        }).join('\n');

        setState(() {});

        await showMessageDialog(context, 
          'Keine Buchungen vorgenommen',
          'Es wurden keine Worklogs an Jira gesendet, weil alle '
              'im gewählten Zeitraum bereits als Duplikat oder überlappend erkannt wurden.\n\n'
              'Übersprungene Einträge: $skippedCount\n\n'
              '${skippedDetails.isEmpty ? '' : skippedDetails}',
        );
        return;
      }

      _log += 'Delta-Modus: ${skippedDrafts.length} Eintrag(e) wegen Duplikat/Überlappung übersprungen, '
          '${draftsToSend.length} werden gesendet.\n';

      // ---------- Issues auflösen (nur für die, die wir WIRKLICH schicken) ----------
      final keys = draftsToSend.map((d) => d.issueKey).toSet().toList();
      final keyToId = <String, String>{};
      final ids = await mapParallel(keys, 5, jira.resolveIssueId);
      for (final (i, k) in keys.indexed) {
        final id = ids[i];
        if (id != null) {
          _log += 'Resolved $k → $id\n';
          keyToId[k] = id;
        } else {
          _log += 'WARN: Konnte IssueId für $k nicht auflösen – buche mit Key.\n';
        }
      }

      int ok = 0, fail = 0;
      var totalBookedDuration = Duration.zero;
      final failures = <String>[];
      var failuresInARow = 0;
      final total = draftsToSend.length;

      for (int i = 0; i < draftsToSend.length && !stopped; i++) {
        final d = draftsToSend[i];
        final key = d.issueKey;
        final keyOrId = keyToId[key] ?? key;
        
        // Update progress
        progressNotifier.value = (i + 1, total, '$key – ${DateFormat('dd.MM.yyyy').format(d.start)}');
        
        final res = await worklogApi.createWorklog(
          issueKeyOrId: keyOrId,
          started: d.start,
          timeSpentSeconds: d.duration.inSeconds,
          comment: d.jiraComment,
        );
        if (res.ok) {
          ok++;
          failuresInARow = 0;
          totalBookedDuration += d.duration;
          state.registerBooked(d, key);
          _saveSoon();
          _log += 'OK (Jira) $key '
              '${DateFormat('dd.MM.yyyy').format(d.start)} '
              '${d.duration.inMinutes}m\n';
        } else {
          fail++;
          final line = 'FEHLER $key ${DateFormat('dd.MM.yyyy HH:mm').format(d.start)}: ${res.body ?? ''}';
          failures.add(line);
          if (++failuresInARow == 5) stopped = true; // Jira oder Verbindung gestört
          _log += '$line\n';
        }
      }

      final skippedCount = skippedDrafts.length;
      final notSent = total - ok - fail;
      final stopNote = notSent == 0
          ? ''
          : '${failuresInARow == 5 ? 'Nach 5 Fehlern in Folge angehalten' : 'Angehalten'}: $notSent Einträge sind noch offen. '
              'Beim nächsten Buchen geht es dort weiter.\n\n';
      _log += stopNote;

      // Gesamtzeit der erfolgreich gebuchten Worklogs
      final totalHours = totalBookedDuration.inHours;
      final totalMinutes = totalBookedDuration.inMinutes.remainder(60);
      final totalTimeStr = '${totalHours}h ${totalMinutes.toString().padLeft(2, '0')}m';
      
      _log += '\nFertig. Erfolgreich: $ok, Fehler: $fail, '
          'Übersprungen (Duplikat/Überlappung): $skippedCount\n'
          'Gesamtzeit gebucht: $totalTimeStr\n';
      setState(() {});

      // Dialog-Text zusammensetzen
      if (fail == 0) {
        final skippedDetails = skippedDrafts.take(25).map((d) {
          final reason = d.deltaState == DeltaState.duplicate ? 'Duplikat' : 'Überlappung';
          return '$reason: ${d.issueKey} '
              '${DateFormat('dd.MM.yyyy HH:mm').format(d.start)}–${DateFormat('HH:mm').format(d.end)} '
              '(${formatDuration(d.duration)}) '
              '${d.note}';
        }).join('\n');

        final msg = StringBuffer()
          ..writeln('Erfolgreich gebuchte Worklogs: $ok')
          ..writeln('Gesamtzeit gebucht: $totalTimeStr')
          ..writeln('Fehler: $fail')
          ..writeln('Übersprungen (Duplikat/Überlappung): $skippedCount');

        if (skippedCount > 0 && skippedDetails.isNotEmpty) {
          msg
            ..writeln()
            ..writeln('Übersprungene Einträge (Auszug):')
            ..writeln(skippedDetails);
        }

        await showMessageDialog(context, notSent == 0 ? 'Buchen erfolgreich' : 'Buchen angehalten', '$stopNote$msg');
      } else {
        final details = failures.take(25).join('\n');

        final skippedDetails = skippedDrafts.take(25).map((d) {
          final reason = d.deltaState == DeltaState.duplicate ? 'Duplikat' : 'Überlappung';
          return '$reason: ${d.issueKey} '
              '${DateFormat('dd.MM.yyyy HH:mm').format(d.start)}–${DateFormat('HH:mm').format(d.end)} '
              '(${formatDuration(d.duration)}) '
              '${d.note}';
        }).join('\n');

        final msg = StringBuffer()
          ..writeln('Erfolgreich: $ok')
          ..writeln('Gesamtzeit gebucht: $totalTimeStr')
          ..writeln('Fehler: $fail')
          ..writeln('Übersprungen (Duplikat/Überlappung): ${skippedDrafts.length}')
          ..writeln()
          ..writeln('Fehlschläge (Auszug):')
          ..writeln(details);

        if (skippedDrafts.isNotEmpty && skippedDetails.isNotEmpty) {
          msg
            ..writeln()
            ..writeln('Übersprungene Einträge (Auszug):')
            ..writeln(skippedDetails);
        }

        await showMessageDialog(context, 
          'Buchen teilweise/fehlgeschlagen',
          '$stopNote$msg',
        );
      }
    } catch (e, st) {
      setState(() => _log += 'EXCEPTION beim Senden: $e\n$st\n');
      await showMessageDialog(context, 'Buchen fehlgeschlagen', '$e');
    } finally {
      progressNotifier.dispose();
      if (mounted) {
        if (context.mounted) Navigator.of(context).pop(); // Progress-Dialog schließen
        setState(() {
          _busy = false;
          _busyText = null;
        });
        _onPlanChanged(); // was gebucht ist, neu markieren
      }
    }
  }

  /// Die gewählten Tage, sonst alle aus der CSV. Nach dem Berechnen zählt davon
  /// nur der Ausschnitt, der gerade gezeigt wird.
  Set<DateTime> _daysToCompare(AppState state) {
    if (!state.hasCsv) return const {};
    final chosen = state.effectiveSelectedDates;
    final days = chosen.isNotEmpty ? chosen : {for (final r in state.timetac) r.date};
    final period = _drafts.isEmpty ? const PeriodFilter() : _period;
    return days.where(period.contains).toSet();
  }

  Future<void> _compareWithTimetac(BuildContext context) async {
    final state = context.read<AppState>();
    
    // Check if dates are selected (works for both modes)
    final selectedDates = _daysToCompare(state);
    if (selectedDates.isEmpty) {
      await showMessageDialog(context, 'Keine Tage ausgewählt', 'Bitte wähle zuerst einen Zeitraum oder einzelne Tage aus.');
      return;
    }

    if (state.jiraAccountId == null) {
      await showMessageDialog(context, 'Jira nicht konfiguriert', 'Bitte stelle sicher, dass Jira korrekt konfiguriert ist.');
      return;
    }

    setState(() {
      _busy = true;
      _log += '\n=== Zeiten vergleichen ===\n';
      _log += state.settings.timeCheckOutlierModeOnly 
          ? 'Modus: Nur Ausreißer (Jira außerhalb Timetac-Zeiten)\n'
          : 'Modus: Vollständiger Vergleich\n';
    });

    try {
      // Logging für den ausgewählten Bereich
      final sortedDates = selectedDates.toList()..sort();
      final firstDate = sortedDates.first;
      final lastDate = sortedDates.last;
      
      setState(() => _log += state.dateSelectionRangeMode
          ? 'Zeitraum: ${DateFormat('dd.MM.yyyy').format(firstDate)} - ${DateFormat('dd.MM.yyyy').format(lastDate)}\n'
          : 'Einzeltage: ${selectedDates.length} Tage ausgewählt\n');

      setState(() => _log += 'Lade Jira Worklogs für ${selectedDates.length} Tage via JQL...\n');

      // Nutze DeleteModeService für korrekte JQL-basierte Abfrage
      final jiraApi = JiraApi(
        baseUrl: state.settings.jiraBaseUrl,
        email: state.settings.jiraEmail,
        apiToken: state.settings.jiraApiToken,
      );
      final worklogApi = JiraWorklogApi(
        baseUrl: state.settings.jiraBaseUrl,
        email: state.settings.jiraEmail,
        apiToken: state.settings.jiraApiToken,
      );
      final deleteService = DeleteModeService(
        jiraApi: jiraApi,
        worklogApi: worklogApi,
        currentUserAccountId: state.jiraAccountId!,
      );

      final allJiraWorklogs = await deleteService.fetchWorklogsForPeriod(firstDate, lastDate);

      // Debug: Zeige was geladen wurde
      int totalWorklogs = 0;
      for (final entry in allJiraWorklogs.entries) {
        totalWorklogs += entry.value.length;
      }
      setState(() => _log += 'Gefunden: $totalWorklogs Jira-Worklogs an ${allJiraWorklogs.length} Tagen\n');

      // Debug: Zeige Details pro Tag
      for (final entry in allJiraWorklogs.entries) {
        final dayLogs = entry.value;
        if (dayLogs.isNotEmpty) {
          final earliest = dayLogs.map((w) => w.started).reduce((a, b) => a.isBefore(b) ? a : b);
          final latest = dayLogs.map((w) => w.end).reduce((a, b) => a.isAfter(b) ? a : b);
          setState(() => _log += '  ${entry.key}: ${dayLogs.length} Worklogs, ${DateFormat('HH:mm').format(earliest)} - ${DateFormat('HH:mm').format(latest)}\n');
        }
      }

      setState(() => _log += 'Vergleiche Zeiten...\n');

      // Vergleich durchführen
      final comparisonService = TimeComparisonService();
      final results = comparisonService.compare(
        timetacRows: state.timetac,
        jiraWorklogs: allJiraWorklogs,
        selectedDates: selectedDates,
        outlierModeOnly: state.settings.timeCheckOutlierModeOnly,
      );

      setState(() {
        _busy = false;
        _log += 'Vergleich abgeschlossen.\n';
      });

      if (!mounted) return;
      if (await showComparisonDialog(context, results)) {
        await _adjustJira(results.where((r) => r.differences.isNotEmpty).toList(), allJiraWorklogs);
      }

    } catch (e, st) {
      setState(() {
        _busy = false;
        _log += 'Fehler beim Vergleich: $e\n$st\n';
      });
      await showMessageDialog(context, 'Vergleich fehlgeschlagen', '$e');
    }
  }

  /// Plant die Anpassungen, zeigt sie und wendet sie nach Bestätigung an
  Future<void> _adjustJira(
    List<DayComparisonResult> daysWithDifferences, 
    Map<String, List<JiraWorklog>> jiraWorklogs,
  ) async {
    final state = context.read<AppState>();
    final s = state.settings;
    
    final worklogApi = JiraWorklogApi(
      baseUrl: s.jiraBaseUrl,
      email: s.jiraEmail,
      apiToken: s.jiraApiToken,
    );
    final adjustmentService = JiraAdjustmentService(worklogApi);
    
    // Generiere Anpassungspläne für alle Tage
    final allPlans = <DayAdjustmentPlan>[];
    for (final dayResult in daysWithDifferences) {
      final dayKey = DateFormat('yyyy-MM-dd').format(dayResult.date);
      final dayJira = jiraWorklogs[dayKey] ?? [];
      final dayTimetac = state.timetac.where((r) => 
        r.date.year == dayResult.date.year && 
        r.date.month == dayResult.date.month && 
        r.date.day == dayResult.date.day
      ).toList();
      
      final plan = adjustmentService.generatePlan(
        date: dayResult.date,
        timetacRows: dayTimetac,
        jiraWorklogs: dayJira,
        outlierModeOnly: s.timeCheckOutlierModeOnly,
      );
      
      if (plan.hasChanges) {
        allPlans.add(plan);
      }
    }
    
    if (allPlans.isEmpty) {
      if (!mounted) return;
      await showMessageDialog(context, 'Keine Anpassungen', 'Es konnten keine konkreten Anpassungen generiert werden.');
      return;
    }
    
    if (!mounted) return;
    
    if (!await showAdjustmentPreview(context, allPlans) || !mounted) return;

    // Anpassungen anwenden
    setState(() => _busy = true);
    
    final allResults = <String>[];
    for (final plan in allPlans) {
      final results = await adjustmentService.applyPlan(plan);
      allResults.addAll(results);
    }
    
    setState(() {
      _busy = false;
      _log += '\n=== Jira-Anpassungen ===\n';
      _log += allResults.join('\n');
      _log += '\n';
    });
    
    if (!mounted) return;
    await showMessageDialog(context, 
      'Anpassungen abgeschlossen',
      '${allResults.where((r) => r.startsWith('✓')).length} Änderungen erfolgreich angewendet.\n\n'
      '${allResults.where((r) => r.startsWith('✗')).length} Fehler.',
    );
  }

}
