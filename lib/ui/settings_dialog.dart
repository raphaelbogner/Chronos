import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/models.dart';
import '../services/gitlab_api.dart';
import '../services/title_replacement_service.dart';
import '../state/app_state.dart';
import 'issue_picker_dialog.dart';
import 'message_dialog.dart';
import 'project_picker_dialog.dart';

Future<void> showSettingsDialog(BuildContext context) async {
  final s = context.read<AppState>().settings;

  final baseCtl = TextEditingController(text: s.jiraBaseUrl);
  final mailCtl = TextEditingController(text: s.jiraEmail);
  final jiraTokCtl = TextEditingController(text: s.jiraApiToken);
  final meetingCtl = TextEditingController(text: s.meetingIssueKey);
  final fallbackCtl = TextEditingController(text: s.fallbackIssueKey);

  final delimCtl = TextEditingController(text: s.csvDelimiter);
  bool hasHeader = s.csvHasHeader;
  final descCtl = TextEditingController(text: s.csvColDescription);
  final dateCtl = TextEditingController(text: s.csvColDate);
  final startCtl = TextEditingController(text: s.csvColStart);
  final endCtl = TextEditingController(text: s.csvColEnd);
  final durCtl = TextEditingController(text: s.csvColDuration);
  final pauseTotalCtl = TextEditingController(text: s.csvColPauseTotal);
  final pauseRangesCtl = TextEditingController(text: s.csvColPauseRanges);
  final bnaCtl = TextEditingController(text: s.csvColAbsenceTotal);
  final ktCtl = TextEditingController(text: s.csvColSick);
  final ftCtl = TextEditingController(text: s.csvColHoliday);
  final utCtl = TextEditingController(text: s.csvColVacation);
  final zaCtl = TextEditingController(text: s.csvColTimeCompensation);

  final glBaseCtl = TextEditingController(text: s.gitlabBaseUrl);
  final glTokCtl = TextEditingController(text: s.gitlabToken);
  final glProjCtl = TextEditingController(text: s.gitlabProjectIds);
  var glProjectNames = s.gitlabProjectNames;
  final glMailCtl = TextEditingController(text: s.gitlabAuthorEmail);
  bool noGitlab = s.noGitlabAccount;

  // Non-Meeting-Hints: Defaults + aktiver Zustand + Custom-Controller
  const defaultsNonMeeting = SettingsModel.defaultNonMeetingHintsList;
  final activeHintsInit = s.nonMeetingHintsList.toSet();

  // aktive Defaults = Schnittmenge von aktiven Hints und Default-Liste
  Set<String> activeDefaults = defaultsNonMeeting.where((d) => activeHintsInit.contains(d)).toSet();

  // Custom-Hints = alles was aktiv ist, aber kein Default ist
  List<TextEditingController> customHintCtrls = activeHintsInit
      .where((h) => !defaultsNonMeeting.contains(h))
      .map((h) => TextEditingController(text: h))
      .toList();

  // Meeting-Regeln
  final meetingRules = List<MeetingRule>.from(s.meetingRules);
  final meetingRulePatternCtrls = <TextEditingController>[];
  final meetingRuleTicketCtrls = <TextEditingController>[];

  for (final r in meetingRules) {
    meetingRulePatternCtrls.add(TextEditingController(text: r.pattern));
    meetingRuleTicketCtrls.add(TextEditingController(text: r.issueKey));
  }

  // Alle vorhandenen Meeting-Titel aus ICS (einmalig für Suggestions)
  final allMeetingTitles = context
      .read<AppState>()
      .icsEvents
      .map((e) => e.summary.trim())
      .where((t) => t.isNotEmpty)
      .toSet()
      .toList()
    ..sort();

  // Titel-Ersetzungsregeln
  final titleReplacementRules = List<TitleReplacementRule>.from(s.titleReplacementRules);
  final titleReplacementTriggerCtrls = <TextEditingController>[];
  final titleReplacementReplacementsCtrls = <TextEditingController>[];

  for (final r in titleReplacementRules) {
    titleReplacementTriggerCtrls.add(TextEditingController(text: r.triggerWord));
    titleReplacementReplacementsCtrls.add(TextEditingController(text: r.replacements.join('\n')));
  }

  await showDialog(
    context: context,
    useSafeArea: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlg) => DefaultTabController(
        length: 6,
        child: LayoutBuilder(
          builder: (c, cons) {
            final media = MediaQuery.of(c);
            final maxW = media.size.width - 32;
            final maxH = media.size.height - 32;
            final dialogW = maxW.clamp(360.0, 920.0);
            final dialogH = (maxH * 0.88).clamp(360.0, 820.0);
            final bottomInset = media.viewInsets.bottom;

            void markRebuild(void Function(void Function()) s) => s(() {});

            bool jiraOk() => context.read<AppState>().isJiraConfigured;
            bool timetacOk() => context.read<AppState>().isTimetacConfigured;
            bool gitlabOk() => context.read<AppState>().isGitlabConfigured;
            bool noGitlabAcc() => context.read<AppState>().settings.noGitlabAccount;

            bool jiraTesting = false;
            bool gitlabTesting = false;

            Widget settingsIcon(bool ok, {bool warn = false}) => Icon(
                  warn ? Icons.warning_amber_rounded : (ok ? Icons.check_circle : Icons.cancel),
                  size: 18,
                  color: warn ? Colors.orange : (ok ? Colors.green : Colors.red),
                );

            Widget sectionTitle(BuildContext ctx, String t) => Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8.0, bottom: 4.0),
                    child: Text(t, style: Theme.of(ctx).textTheme.titleSmall),
                  ),
                );

            return Dialog(
              insetPadding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: dialogW,
                  maxHeight: dialogH,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      // Titelzeile mit Import/Export
                      Row(
                        children: [
                          const Expanded(
                            child: Text('Einstellungen', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                          ),
                          // Global Import Button
                          IconButton(
                            tooltip: 'Alle Einstellungen importieren (JSON)',
                            onPressed: () async {
                              final picked = await FilePicker.pickFile(
                                type: FileType.custom,
                                allowedExtensions: ['json'],
                                dialogTitle: 'Einstellungen importieren',
                              );
                              final path = picked?.path;
                              if (path == null) return;
                              try {
                                final jsonStr = await File(path).readAsString();
                                final imported = SettingsModel.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>);
                                
                                // Update all controllers
                                baseCtl.text = imported.jiraBaseUrl;
                                mailCtl.text = imported.jiraEmail;
                                // Exporte enthalten keine Tokens, vorhandene also behalten
                                if (imported.jiraApiToken.isNotEmpty) jiraTokCtl.text = imported.jiraApiToken;
                                meetingCtl.text = imported.meetingIssueKey;
                                fallbackCtl.text = imported.fallbackIssueKey;
                                delimCtl.text = imported.csvDelimiter;
                                hasHeader = imported.csvHasHeader;
                                descCtl.text = imported.csvColDescription;
                                dateCtl.text = imported.csvColDate;
                                startCtl.text = imported.csvColStart;
                                endCtl.text = imported.csvColEnd;
                                durCtl.text = imported.csvColDuration;
                                pauseTotalCtl.text = imported.csvColPauseTotal;
                                pauseRangesCtl.text = imported.csvColPauseRanges;
                                bnaCtl.text = imported.csvColAbsenceTotal;
                                ktCtl.text = imported.csvColSick;
                                ftCtl.text = imported.csvColHoliday;
                                utCtl.text = imported.csvColVacation;
                                zaCtl.text = imported.csvColTimeCompensation;
                                glBaseCtl.text = imported.gitlabBaseUrl;
                                if (imported.gitlabToken.isNotEmpty) glTokCtl.text = imported.gitlabToken;
                                glProjCtl.text = imported.gitlabProjectIds;
                                glProjectNames = imported.gitlabProjectNames;
                                glMailCtl.text = imported.gitlabAuthorEmail;
                                noGitlab = imported.noGitlabAccount;
                                
                                // Non-Meeting Keywords
                                activeDefaults = SettingsModel.defaultNonMeetingHintsList
                                    .where((d) => imported.nonMeetingHintsList.contains(d))
                                    .toSet();
                                customHintCtrls.clear();
                                for (final h in imported.nonMeetingHintsList) {
                                  if (!SettingsModel.defaultNonMeetingHintsList.contains(h)) {
                                    customHintCtrls.add(TextEditingController(text: h));
                                  }
                                }
                                
                                // Meeting Rules
                                meetingRulePatternCtrls.clear();
                                meetingRuleTicketCtrls.clear();
                                for (final r in imported.meetingRules) {
                                  meetingRulePatternCtrls.add(TextEditingController(text: r.pattern));
                                  meetingRuleTicketCtrls.add(TextEditingController(text: r.issueKey));
                                }
                                
                                // Title Replacement Rules
                                titleReplacementTriggerCtrls.clear();
                                titleReplacementReplacementsCtrls.clear();
                                for (final r in imported.titleReplacementRules) {
                                  titleReplacementTriggerCtrls.add(TextEditingController(text: r.triggerWord));
                                  titleReplacementReplacementsCtrls.add(TextEditingController(text: r.replacements.join('\n')));
                                }
                                
                                markRebuild(setDlg);
                                if (ctx.mounted) {
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    const SnackBar(content: Text('Einstellungen erfolgreich importiert')),
                                  );
                                }
                              } catch (e) {
                                if (ctx.mounted) {
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(content: Text('Fehler beim Import: $e')),
                                  );
                                }
                              }
                            },
                            icon: const Icon(Icons.file_download),
                          ),
                          // Global Export Button
                          IconButton(
                            tooltip: 'Alle Einstellungen exportieren (JSON)',
                            onPressed: () async {
                              // Build current settings from controllers (ohne Tokens)
                              final exportSettings = SettingsModel(
                                jiraBaseUrl: baseCtl.text.trim(),
                                jiraEmail: mailCtl.text.trim(),
                                meetingIssueKey: meetingCtl.text.trim(),
                                fallbackIssueKey: fallbackCtl.text.trim(),
                                csvDelimiter: delimCtl.text.trim(),
                                csvHasHeader: hasHeader,
                                csvColDescription: descCtl.text.trim(),
                                csvColDate: dateCtl.text.trim(),
                                csvColStart: startCtl.text.trim(),
                                csvColEnd: endCtl.text.trim(),
                                csvColDuration: durCtl.text.trim(),
                                csvColPauseTotal: pauseTotalCtl.text.trim(),
                                csvColPauseRanges: pauseRangesCtl.text.trim(),
                                csvColAbsenceTotal: bnaCtl.text.trim(),
                                csvColSick: ktCtl.text.trim(),
                                csvColHoliday: ftCtl.text.trim(),
                                csvColVacation: utCtl.text.trim(),
                                csvColTimeCompensation: zaCtl.text.trim(),
                                gitlabBaseUrl: glBaseCtl.text.trim(),
                                gitlabProjectIds: glProjCtl.text.trim(),
                                gitlabProjectNames: glProjectNames,
                                gitlabAuthorEmail: glMailCtl.text.trim(),
                                noGitlabAccount: noGitlab,
                                nonMeetingHintsMultiline: [
                                  ...activeDefaults,
                                  ...customHintCtrls.map((c) => c.text.trim()).where((s) => s.isNotEmpty),
                                ].join('\n'),
                                meetingRules: [
                                  for (var i = 0; i < meetingRulePatternCtrls.length; i++)
                                    if (meetingRulePatternCtrls[i].text.trim().isNotEmpty &&
                                        meetingRuleTicketCtrls[i].text.trim().isNotEmpty)
                                      MeetingRule(
                                        pattern: meetingRulePatternCtrls[i].text.trim(),
                                        issueKey: meetingRuleTicketCtrls[i].text.trim(),
                                      ),
                                ],
                                titleReplacementRules: [
                                  for (var i = 0; i < titleReplacementTriggerCtrls.length; i++)
                                    if (titleReplacementTriggerCtrls[i].text.trim().isNotEmpty &&
                                        titleReplacementReplacementsCtrls[i].text.trim().isNotEmpty)
                                      TitleReplacementRule(
                                        triggerWord: titleReplacementTriggerCtrls[i].text.trim(),
                                        replacements: titleReplacementReplacementsCtrls[i].text
                                            .split(RegExp(r'\r?\n'))
                                            .map((s) => s.trim())
                                            .where((s) => s.isNotEmpty)
                                            .toList(),
                                      ),
                                ],
                              );
                              
                              final jsonStr = const JsonEncoder.withIndent('  ').convert(exportSettings.toJson());
                              try {
                                final saved = await FilePicker.saveFile(
                                  dialogTitle: 'Einstellungen exportieren',
                                  fileName: 'chronos_settings.json',
                                  bytes: utf8.encode(jsonStr),
                                );
                                if (saved == null) return;
                                if (ctx.mounted) {
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    const SnackBar(content: Text('Einstellungen exportiert (ohne Tokens)')),
                                  );
                                }
                              } catch (e) {
                                if (ctx.mounted) {
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(content: Text('Fehler beim Export: $e')),
                                  );
                                }
                              }
                            },
                            icon: const Icon(Icons.file_upload),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            tooltip: 'Schließen',
                            onPressed: () => Navigator.pop(ctx),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      // Tabs mit Live-Status
                      TabBar(
                        isScrollable: true,
                        tabs: [
                          const Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [Text('Meeting-Regeln')],
                            ),
                          ),
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                settingsIcon(jiraOk()),
                                const SizedBox(width: 6),
                                const Text('Jira'),
                              ],
                            ),
                          ),
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                settingsIcon(timetacOk()),
                                const SizedBox(width: 6),
                                const Text('Timetac'),
                              ],
                            ),
                          ),
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                settingsIcon(gitlabOk(), warn: noGitlabAcc()),
                                const SizedBox(width: 6),
                                const Text('GitLab'),
                              ],
                            ),
                          ),
                          const Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('Non-Meeting Keywords'),
                              ],
                            ),
                          ),
                          const Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('Titel-Ersetzung'),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      // Flexibler, scrollbarerer Inhalt
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(bottom: bottomInset),
                          child: TabBarView(
                            physics: const NeverScrollableScrollPhysics(),
                            children: [
                              // ------- MEETING-REGELN -------
                              SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: 8,
                                  children: [
                                    sectionTitle(ctx, 'Meeting-Regeln'),
                                    const Text(
                                      'Regeln werden von oben nach unten geprüft. '
                                      'Die erste passende Regel bestimmt das Ticket. '
                                      'Verglichen wird gegen den Meeting-Titel (Summary). '
                                      'Steht ein Titel in Anführungszeichen, gilt die Regel nur für genau diesen Titel '
                                      'und hat Vorrang.',
                                    ),
                                    const SizedBox(height: 8),
                                    ListView.builder(
                                      shrinkWrap: true,
                                      physics: const NeverScrollableScrollPhysics(),
                                      itemCount: meetingRulePatternCtrls.length,
                                      itemBuilder: (ctx2, i) {
                                        return Card(
                                          margin: const EdgeInsets.symmetric(vertical: 4),
                                          child: Padding(
                                            padding: const EdgeInsets.all(8.0),
                                            child: Row(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                // Up/Down zum Reihenfolge ändern
                                                Column(
                                                  children: [
                                                    IconButton(
                                                      tooltip: 'Nach oben',
                                                      icon: const Icon(Icons.arrow_upward, size: 18),
                                                      onPressed: i == 0
                                                          ? null
                                                          : () {
                                                              final p = meetingRulePatternCtrls.removeAt(i);
                                                              final t = meetingRuleTicketCtrls.removeAt(i);
                                                              meetingRulePatternCtrls.insert(i - 1, p);
                                                              meetingRuleTicketCtrls.insert(i - 1, t);
                                                              markRebuild(setDlg);
                                                            },
                                                    ),
                                                    IconButton(
                                                      tooltip: 'Nach unten',
                                                      icon: const Icon(Icons.arrow_downward, size: 18),
                                                      onPressed: i == meetingRulePatternCtrls.length - 1
                                                          ? null
                                                          : () {
                                                              final p = meetingRulePatternCtrls.removeAt(i);
                                                              final t = meetingRuleTicketCtrls.removeAt(i);
                                                              meetingRulePatternCtrls.insert(i + 1, p);
                                                              meetingRuleTicketCtrls.insert(i + 1, t);
                                                              markRebuild(setDlg);
                                                            },
                                                    ),
                                                  ],
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      Row(
                                                        children: [
                                                          Expanded(
                                                            child: TextField(
                                                              controller: meetingRulePatternCtrls[i],
                                                              decoration: const InputDecoration(
                                                                labelText: 'Meeting-Titel enthält…',
                                                              ),
                                                              onChanged: (_) => markRebuild(setDlg),
                                                            ),
                                                          ),
                                                          const SizedBox(width: 8),
                                                          if (allMeetingTitles.isNotEmpty)
                                                            PopupMenuButton<String>(
                                                              tooltip: 'Vorschläge aus vorhandenen Meeting-Titeln',
                                                              icon: const Icon(Icons.arrow_drop_down),
                                                              itemBuilder: (_) {
                                                                final query = meetingRulePatternCtrls[i]
                                                                    .text
                                                                    .trim()
                                                                    .toLowerCase();

                                                                // Wenn nichts eingegeben → alles, sonst gefiltert
                                                                final filtered = allMeetingTitles
                                                                    .where((t) {
                                                                      if (query.isEmpty) return true;
                                                                      return t.toLowerCase().contains(query);
                                                                    })
                                                                    .take(25)
                                                                    .toList(); // Hard-Cap, damit das Menü nicht explodiert

                                                                if (filtered.isEmpty) {
                                                                  return const [
                                                                    PopupMenuItem<String>(
                                                                      enabled: false,
                                                                      value: '',
                                                                      child: Text('Keine passenden Titel gefunden'),
                                                                    ),
                                                                  ];
                                                                }

                                                                return filtered
                                                                    .map(
                                                                      (t) => PopupMenuItem<String>(
                                                                        value: t,
                                                                        child: Text(
                                                                          t,
                                                                          overflow: TextOverflow.ellipsis,
                                                                        ),
                                                                      ),
                                                                    )
                                                                    .toList();
                                                              },
                                                              onSelected: (value) {
                                                                if (value.isEmpty) return;
                                                                meetingRulePatternCtrls[i].text = value;
                                                                markRebuild(setDlg);
                                                              },
                                                            ),
                                                        ],
                                                      ),
                                                      const SizedBox(height: 8),
                                                      Row(
                                                        children: [
                                                          Expanded(
                                                            child: TextField(
                                                              controller: meetingRuleTicketCtrls[i],
                                                              decoration: const InputDecoration(
                                                                labelText: 'Jira-Ticket (z. B. ABC-123)',
                                                              ),
                                                              onChanged: (_) => markRebuild(setDlg),
                                                            ),
                                                          ),
                                                          const SizedBox(width: 8),
                                                          IconButton(
                                                            tooltip: 'Ticket suchen',
                                                            icon: const Icon(Icons.search),
                                                            onPressed: () async {
                                                              final current = meetingRuleTicketCtrls[i].text.trim();
                                                              final picked = await showIssuePicker(
                                                context,
                                                                originalKey: current.isEmpty ? 'ABC-123' : current,
                                                                currentKey: current,
                                                                title: 'Meeting-Regel: Ticket wählen',
                                                                showOriginalHint: false,
                                                              );
                                                              if (picked != null && picked.isNotEmpty) {
                                                                meetingRuleTicketCtrls[i].text = picked;
                                                                markRebuild(setDlg);
                                                              }
                                                            },
                                                          ),
                                                          IconButton(
                                                            tooltip: 'Regel löschen',
                                                            icon: const Icon(Icons.delete),
                                                            onPressed: () {
                                                              meetingRulePatternCtrls.removeAt(i);
                                                              meetingRuleTicketCtrls.removeAt(i);
                                                              markRebuild(setDlg);
                                                            },
                                                          ),
                                                        ],
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                    const SizedBox(height: 8),
                                    FilledButton.icon(
                                      onPressed: () {
                                        meetingRulePatternCtrls.add(TextEditingController());
                                        meetingRuleTicketCtrls.add(TextEditingController());
                                        markRebuild(setDlg);
                                      },
                                      icon: const Icon(Icons.add),
                                      label: const Text('Neue Regel hinzufügen'),
                                    ),
                                  ],
                                ),
                              ),

                              // ------- JIRA -------
                              SingleChildScrollView(
                                child: Column(
                                  spacing: 8,
                                  children: [
                                    sectionTitle(ctx, 'Ticket-Zuordnung'),
                                    Row(children: [
                                      Expanded(
                                        child: TextFormField(
                                          controller: meetingCtl,
                                          decoration: const InputDecoration(
                                            labelText: 'Jira Ticket (Meetings, z. B. ABC-123)',
                                          ),
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      IconButton(
                                        tooltip: 'Ticket wählen',
                                        icon: const Icon(Icons.search),
                                        onPressed: () async {
                                          final picked = await showIssuePicker(
                                                context,
                                            originalKey:
                                                meetingCtl.text.trim().isEmpty ? 'ABC-123' : meetingCtl.text.trim(),
                                            currentKey: meetingCtl.text.trim(),
                                            title: 'Meeting-Ticket wählen',
                                            showOriginalHint: false,
                                          );
                                          if (picked != null) {
                                            meetingCtl.text = picked;
                                            markRebuild(setDlg);
                                          }
                                        },
                                      ),
                                    ]),
                                    const SizedBox(height: 8),
                                    Row(children: [
                                      Expanded(
                                        child: TextFormField(
                                          controller: fallbackCtl,
                                          decoration: const InputDecoration(
                                            labelText: 'Jira Ticket (Fallback, z. B. ABC-999)',
                                          ),
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      IconButton(
                                        tooltip: 'Ticket wählen',
                                        icon: const Icon(Icons.search),
                                        onPressed: () async {
                                          final picked = await showIssuePicker(
                                                context,
                                            originalKey:
                                                fallbackCtl.text.trim().isEmpty ? 'ABC-999' : fallbackCtl.text.trim(),
                                            currentKey: fallbackCtl.text.trim(),
                                            title: 'Fallback-Ticket wählen',
                                            showOriginalHint: false,
                                          );
                                          if (picked != null) {
                                            fallbackCtl.text = picked;
                                            markRebuild(setDlg);
                                          }
                                        },
                                      ),
                                    ]),
                                    sectionTitle(ctx, 'Jira Arbeit'),
                                    TextFormField(
                                      decoration: const InputDecoration(
                                        labelText: 'Jira Base URL (https://…atlassian.net)',
                                      ),
                                      controller: baseCtl,
                                      onChanged: (_) => markRebuild(setDlg),
                                    ),
                                    TextFormField(
                                      decoration: const InputDecoration(labelText: 'Jira E-Mail'),
                                      controller: mailCtl,
                                      onChanged: (_) => markRebuild(setDlg),
                                    ),
                                    TextFormField(
                                      decoration: const InputDecoration(labelText: 'Jira API Token'),
                                      controller: jiraTokCtl,
                                      obscureText: true,
                                      onChanged: (_) => markRebuild(setDlg),
                                    ),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                        icon: const Icon(Icons.open_in_new),
                                        label: const Text('Jira-Seite zum Erstellen/Verwalten des API-Tokens öffnen'),
                                        onPressed: () async {
                                          const url = 'https://id.atlassian.com/manage-profile/security/api-tokens';
                                          final uri = Uri.parse(url);
                                          if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
                                            showMessageDialog(ctx, 
                                              'Link konnte nicht geöffnet werden',
                                              'Es wurde versucht "$url" zu öffnen',
                                            );
                                          }
                                        },
                                      ),
                                    ),
                                    sectionTitle(ctx, 'Verbindung'),
                                    Row(
                                      children: [
                                        OutlinedButton.icon(
                                          onPressed: () async {
                                            // Eingaben nach settings übernehmen und speichern
                                            final st = context.read<AppState>().settings;
                                            st.jiraBaseUrl = baseCtl.text.trim().replaceAll(RegExp(r'/+$'), '');
                                            st.jiraEmail = mailCtl.text.trim();
                                            st.jiraApiToken = jiraTokCtl.text.trim();
                                            st.meetingIssueKey = meetingCtl.text.trim();
                                            st.fallbackIssueKey = fallbackCtl.text.trim();
                                            await context.read<AppState>().savePrefs();

                                            // Status zurücksetzen und testen
                                            if (context.mounted) {
                                              final app = context.read<AppState>();

                                              // Reset auth status
                                              app.markJiraUnknown();
                                              setDlg(() => jiraTesting = true);
                                              final ok = await app.validateJiraCredentials(requireTickets: false);
                                              setDlg(() => jiraTesting = false);

                                              final credsOk = app.jiraCredentialFieldsFilled;
                                              final ticketsOk = app.jiraTicketFieldsFilled;

                                              String message;

                                              if (!credsOk) {
                                                // Ohne URL + Mail + Token macht ein Test keinen Sinn
                                                message = 'Fehler: Jira-Zugangsdaten (URL, E-Mail, API-Token) '
                                                          'fehlen oder sind unvollständig.';
                                              } else if (!ticketsOk) {
                                                if (ok) {
                                                  // Login ok, Tickets fehlen → Haken ist trotzdem grün
                                                  message = 'Jira-Verbindung erfolgreich!\n\n'
                                                            'Hinweis: Die Tickets für Meetings und Fallback sind '
                                                            'noch nicht befüllt.';
                                                } else {
                                                  message = 'Fehler: Jira-Verbindung fehlgeschlagen. '
                                                            'Bitte Zugangsdaten prüfen.';
                                                }
                                              } else {
                                                // Zugangsdaten + Tickets gefüllt
                                                message = ok
                                                    ? 'Jira-Verbindung erfolgreich!'
                                                    : 'Fehler: Jira-Verbindung fehlgeschlagen. '
                                                      'Bitte Zugangsdaten prüfen.';
                                              }

                                              showMessageDialog(ctx, 'Jira-Verbindung', message);
                                            }
                                          },
                                          icon: const Icon(Icons.link),
                                          label: const Text('Verbindung testen'),
                                        ),
                                        const SizedBox(width: 12),
                                        Builder(
                                          builder: (ctx) {
                                            final ok = context.watch<AppState>().jiraAuthOk;
                                            return Row(children: [
                                              Icon(ok ? Icons.check_circle : Icons.cancel,
                                                  size: 18, color: ok ? Colors.green : Colors.red),
                                              const SizedBox(width: 6),
                                              Text(ok ? 'Verbunden' : 'Nicht verbunden'),
                                            ]);
                                          },
                                        ),
                                      ],
                                    ),
                                    if (jiraTesting)
                                      const Padding(
                                        padding: EdgeInsets.only(top: 8.0),
                                        child: LinearProgressIndicator(),
                                      ),
                                    const SizedBox(width: 8),
                                  ],
                                ),
                              ),

                              // ------- TIMETAC -------
                              SingleChildScrollView(
                                child: Column(
                                  spacing: 8,
                                  children: [
                                    sectionTitle(ctx, 'CSV (Timetac) – Importkonfiguration'),
                                    Row(children: [
                                      Expanded(
                                        child: TextFormField(
                                          decoration: const InputDecoration(labelText: 'Delimiter (Standard: ;)'),
                                          controller: delimCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Row(children: [
                                          Checkbox(
                                            value: hasHeader,
                                            onChanged: (v) {
                                              hasHeader = v ?? false;
                                              markRebuild(setDlg);
                                            },
                                          ),
                                          const Expanded(child: Text('Erste Zeile enthält Spaltennamen')),
                                        ]),
                                      ),
                                    ]),
                                    TextFormField(
                                      decoration: const InputDecoration(
                                          labelText: 'Spalte: Beschreibung/Aktion (Standard: Kommentar)'),
                                      controller: descCtl,
                                      onChanged: (_) => markRebuild(setDlg),
                                    ),
                                    Row(children: [
                                      Expanded(
                                        child: TextFormField(
                                          decoration:
                                              const InputDecoration(labelText: 'Spalte: Datum (Standard: Datum)'),
                                          controller: dateCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: TextFormField(
                                          decoration:
                                              const InputDecoration(labelText: 'Spalte: Beginn (Standard: K)'),
                                          controller: startCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                    ]),
                                    Row(children: [
                                      Expanded(
                                        child: TextFormField(
                                          decoration: const InputDecoration(labelText: 'Spalte: Ende (Standard: G)'),
                                          controller: endCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: TextFormField(
                                          decoration:
                                              const InputDecoration(labelText: 'Spalte: Dauer (Standard: GIBA)'),
                                          controller: durCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                    ]),
                                    Row(children: [
                                      Expanded(
                                        child: TextFormField(
                                          decoration:
                                              const InputDecoration(labelText: 'Spalte: Gesamtpause (Standard: P)'),
                                          controller: pauseTotalCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: TextFormField(
                                          decoration: const InputDecoration(
                                              labelText: 'Spalte: Pausen-Ranges (Standard: Pausen)'),
                                          controller: pauseRangesCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                    ]),
                                    Row(children: [
                                      Expanded(
                                        child: TextFormField(
                                          decoration: const InputDecoration(
                                              labelText: 'Spalte: Krankheitstage (Standard: KT)'),
                                          controller: ktCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: TextFormField(
                                          decoration:
                                              const InputDecoration(labelText: 'Spalte: Feiertage (Standard: FT)'),
                                          controller: ftCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                    ]),
                                    Row(children: [
                                      Expanded(
                                        child: TextFormField(
                                          decoration: const InputDecoration(
                                              labelText: 'Spalte: Urlaubsstunden (Standard: UT)'),
                                          controller: utCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: TextFormField(
                                          decoration: const InputDecoration(
                                              labelText: 'Spalte: Gesamte Nichtarbeitszeit (Standard: BNA)'),
                                          controller: bnaCtl,
                                          onChanged: (_) => markRebuild(setDlg),
                                        ),
                                      ),
                                    ]),
                                    TextFormField(
                                      decoration:
                                          const InputDecoration(labelText: 'Spalte: Zeitausgleich (Standard: ZA)'),
                                      controller: zaCtl,
                                      onChanged: (_) => markRebuild(setDlg),
                                    ),
                                  ],
                                ),
                              ),

                              // ------- GITLAB -------
                              SingleChildScrollView(
                                child: Column(
                                  spacing: 8,
                                  children: [
                                    sectionTitle(ctx, 'GitLab (für Arbeitszeit Ticket-Automatik)'),
                                    SwitchListTile(
                                      title: const Text('Ich habe keinen GitLab Account'),
                                      subtitle: const Text(
                                          'Deaktiviert die Commit-Suche. App wird nicht gesperrt.'),
                                      value: noGitlab,
                                      onChanged: (v) {
                                        noGitlab = v;
                                        markRebuild(setDlg);
                                      },
                                    ),
                                    if (!noGitlab) ...[
                                      TextFormField(
                                        decoration: const InputDecoration(
                                            labelText: 'GitLab Base URL (https://gitlab.example.com)'),
                                        controller: glBaseCtl,
                                        onChanged: (_) => markRebuild(setDlg),
                                      ),
                                      TextFormField(
                                        decoration: const InputDecoration(labelText: 'GitLab Author E-Mail'),
                                        controller: glMailCtl,
                                        onChanged: (_) => markRebuild(setDlg),
                                      ),
                                      TextFormField(
                                        decoration: const InputDecoration(labelText: 'GitLab PRIVATE-TOKEN'),
                                        controller: glTokCtl,
                                        obscureText: true,
                                        onChanged: (_) => markRebuild(setDlg),
                                      ),
                                      Align(
                                        alignment: Alignment.centerLeft,
                                        child: TextButton.icon(
                                          icon: const Icon(Icons.open_in_new),
                                          label: const Text(
                                            'Gitlab-Seite zum Erstellen/Verwalten des API-Tokens öffnen (NUR READ-API SETZEN)',
                                          ),
                                          onPressed: () async {
                                            if (glBaseCtl.text.isNotEmpty) {
                                              var url = glBaseCtl.text.trim();
                                              if (url.endsWith('/')) url = url.substring(0, url.length - 1);
                                              url = '$url/-/user_settings/personal_access_tokens';
                                              final uri = Uri.parse(url);
                                              if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
                                                showMessageDialog(ctx, 
                                                  'Link konnte nicht geöffnet werden',
                                                  'Es wurde versucht "$url" zu öffnen',
                                                );
                                              }
                                            } else {
                                              showMessageDialog(ctx, 
                                                'Link konnte nicht geöffnet werden',
                                                'URL-Feld muss ausgefüllt sein.',
                                              );
                                            }
                                          },
                                        ),
                                      ),
                                      ProjectSelection(
                                        ids: SettingsModel.parseProjectIds(glProjCtl.text),
                                        names: glProjectNames,
                                        onRemove: (id) {
                                          glProjCtl.text = (SettingsModel.parseProjectIds(glProjCtl.text)..remove(id))
                                              .join(', ');
                                          markRebuild(setDlg);
                                        },
                                        onPick: () async {
                                          if (glBaseCtl.text.trim().isEmpty || glTokCtl.text.trim().isEmpty) {
                                            showMessageDialog(ctx, 'Projekte auswählen',
                                                'Trag zuerst die GitLab-URL und den Token ein.');
                                            return;
                                          }
                                          final picked = await showProjectPicker(
                                            ctx,
                                            api: GitlabApi(
                                              baseUrl: AppState.normalizeBaseUrl(glBaseCtl.text),
                                              token: glTokCtl.text.trim(),
                                            ),
                                            selected: SettingsModel.parseProjectIds(glProjCtl.text),
                                            names: glProjectNames,
                                          );
                                          if (picked == null) return;
                                          glProjectNames = picked;
                                          glProjCtl.text = picked.keys.join(', ');
                                          markRebuild(setDlg);
                                        },
                                      ),
                                    ],
                                    if (!noGitlab)
                                    sectionTitle(ctx, 'Verbindung'),
                                    if (!noGitlab)
                                    Row(
                                      children: [
                                          OutlinedButton.icon(
                                            onPressed: () async {
                                              final st = context.read<AppState>().settings;
                                              // Nur GitLab-Felder speichern für den Test
                                              st.gitlabBaseUrl = glBaseCtl.text.trim().replaceAll(RegExp(r'/+$'), '');
                                              st.gitlabToken = glTokCtl.text.trim();
                                              st.gitlabProjectIds = glProjCtl.text.trim();
                                              st.gitlabProjectNames = glProjectNames;
                                              st.gitlabAuthorEmail = glMailCtl.text.trim();
                                              st.noGitlabAccount = false; // Ensure we actually test
                                              
                                              await context.read<AppState>().savePrefs();
                                              
                                              if (context.mounted) {
                                                context.read<AppState>().markGitlabUnknown();
                                                setDlg(() => gitlabTesting = true);
                                                final ok = await context.read<AppState>().validateGitlabCredentials();
                                                setDlg(() => gitlabTesting = false);

                                                showMessageDialog(ctx, 
                                                  'Gitlab-Verbindung',
                                                  ok
                                                      ? 'GitLab-Verbindung erfolgreich'
                                                      : 'GitLab-Verbindung fehlgeschlagen',
                                                );
                                              }
                                            },
                                            icon: const Icon(Icons.link),
                                            label: const Text('Verbindung testen'),
                                          ),
                                        const SizedBox(width: 12),
                                        Builder(
                                          builder: (_) {
                                            final ok = context.watch<AppState>().gitlabAuthOk;
                                            return Row(
                                              children: [
                                                Icon(ok ? Icons.check_circle : Icons.cancel,
                                                    size: 18, color: ok ? Colors.green : Colors.red),
                                                const SizedBox(width: 6),
                                                Text(ok ? 'Verbunden' : 'Nicht verbunden'),
                                              ],
                                            );
                                          },
                                        ),
                                      ],
                                    ),
                                    if (gitlabTesting)
                                      const Padding(
                                        padding: EdgeInsets.only(top: 8),
                                        child: LinearProgressIndicator(),
                                      ),
                                    const SizedBox(width: 8),
                                  ],
                                ),
                              ),

                              // ------- NON-MEETING KEYWORDS -------
                              SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: 8,
                                  children: [
                                    sectionTitle(ctx, 'Nicht-Meeting-Titel (eine Zeile pro Stichwort)'),
                                    const Text(
                                        'Termine wo diese Phrasen vorkommen, werden ignoriert und nicht als Meeting gezählt. '
                                        'Mit ! am Anfang (z.B. „!Skill-Workshop") zählen Termine mit genau diesem Titel '
                                        'trotzdem als Meeting.'),
                                    Container(
                                      decoration: BoxDecoration(
                                        border: Border.all(color: Theme.of(ctx).dividerColor),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Column(
                                        children: [
                                          Container(
                                            width: double.infinity,
                                            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                                            color: Theme.of(ctx).colorScheme.surfaceContainerHighest.withAlpha(102),
                                            child: const Text(
                                              'Standard-Begriffe (deaktivierte sind durchgestrichen)',
                                              style: TextStyle(fontWeight: FontWeight.w600),
                                            ),
                                          ),
                                          for (final hint in defaultsNonMeeting)
                                            ListTile(
                                              dense: true,
                                              title: Text(
                                                hint,
                                                style: TextStyle(
                                                  decoration: activeDefaults.contains(hint)
                                                      ? TextDecoration.none
                                                      : TextDecoration.lineThrough,
                                                  color: activeDefaults.contains(hint)
                                                      ? null
                                                      : Theme.of(ctx).disabledColor,
                                                ),
                                              ),
                                              trailing: IconButton(
                                                tooltip: activeDefaults.contains(hint)
                                                    ? 'Diesen Standardbegriff deaktivieren'
                                                    : 'Diesen Standardbegriff wieder aktivieren',
                                                icon: Icon(
                                                  activeDefaults.contains(hint)
                                                      ? Icons.remove_circle
                                                      : Icons.add_circle,
                                                ),
                                                onPressed: () {
                                                  if (activeDefaults.contains(hint)) {
                                                    activeDefaults.remove(hint);
                                                  } else {
                                                    activeDefaults.add(hint);
                                                  }
                                                  markRebuild(setDlg);
                                                },
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),

                                    const SizedBox(height: 12),

                                    // Eigene (benutzerdefinierte) Begriffe zum Ausschließen
                                    Container(
                                      decoration: BoxDecoration(
                                        border: Border.all(color: Theme.of(ctx).dividerColor),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Column(
                                        children: [
                                          Container(
                                            width: double.infinity,
                                            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                                            color: Theme.of(ctx).colorScheme.surfaceContainerHighest.withAlpha(102),
                                            child: Row(
                                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                              children: [
                                                const Text('Eigene Begriffe',
                                                    style: TextStyle(fontWeight: FontWeight.w600)),
                                                TextButton.icon(
                                                  icon: const Icon(Icons.add),
                                                  label: const Text('Neue Zeile'),
                                                  onPressed: () {
                                                    customHintCtrls.add(TextEditingController());
                                                    markRebuild(setDlg);
                                                  },
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (customHintCtrls.isEmpty)
                                            const ListTile(
                                              dense: true,
                                              title: Text('Keine eigenen Begriffe angelegt.'),
                                            ),
                                          for (int i = 0; i < customHintCtrls.length; i++)
                                            ListTile(
                                              dense: true,
                                              title: TextField(
                                                controller: customHintCtrls[i],
                                                decoration: const InputDecoration(
                                                  hintText: 'Begriff, z. B. "focus"',
                                                  border: InputBorder.none,
                                                  isDense: true,
                                                ),
                                                onChanged: (_) => markRebuild(setDlg),
                                              ),
                                              trailing: IconButton(
                                                tooltip: 'Diese Zeile löschen',
                                                icon: const Icon(Icons.delete),
                                                onPressed: () {
                                                  customHintCtrls.removeAt(i);
                                                  markRebuild(setDlg);
                                                },
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              // ------- TITEL-ERSETZUNG -------
                              SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: 8,
                                  children: [
                                    sectionTitle(ctx, 'Titel-Ersetzung (für Förderung)'),
                                    const Text(
                                      'Enthält ein Meeting-Titel das Trigger-Wort, schlägt Chronos die Alternativen vor. '
                                      'Ersetzt wird nur, was du in den geplanten Worklogs auswählst. '
                                      'Z.B. "Abstimmung" → "Technische Abstimmung"',
                                    ),
                                    const SizedBox(height: 8),

                                    // Vorschläge für Trigger-Wörter
                                    if (TitleReplacementService.suggestedTriggerWords.isNotEmpty)
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 4,
                                        children: [
                                          const Text('Vorschläge: ', style: TextStyle(fontStyle: FontStyle.italic)),
                                          ...TitleReplacementService.suggestedTriggerWords.map(
                                            (w) => ActionChip(
                                              label: Text(w),
                                              onPressed: () {
                                                // Prüfen ob das Trigger-Wort schon existiert
                                                final exists = titleReplacementTriggerCtrls.any(
                                                  (c) => c.text.toLowerCase() == w.toLowerCase(),
                                                );
                                                if (!exists) {
                                                  titleReplacementTriggerCtrls.add(TextEditingController(text: w));
                                                  final suggestions = TitleReplacementService.suggestedReplacements[w] ?? [];
                                                  titleReplacementReplacementsCtrls.add(
                                                    TextEditingController(text: suggestions.join('\n')),
                                                  );
                                                  markRebuild(setDlg);
                                                }
                                              },
                                            ),
                                          ),
                                        ],
                                      ),

                                    const SizedBox(height: 12),

                                    // Liste der Regeln
                                    ListView.builder(
                                      shrinkWrap: true,
                                      physics: const NeverScrollableScrollPhysics(),
                                      itemCount: titleReplacementTriggerCtrls.length,
                                      itemBuilder: (ctx2, i) {
                                        return Card(
                                          margin: const EdgeInsets.symmetric(vertical: 6),
                                          child: Padding(
                                            padding: const EdgeInsets.all(12.0),
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Expanded(
                                                      child: TextField(
                                                        controller: titleReplacementTriggerCtrls[i],
                                                        decoration: const InputDecoration(
                                                          labelText: 'Trigger-Wort (z.B. "Abstimmung")',
                                                          border: OutlineInputBorder(),
                                                        ),
                                                        onChanged: (_) => markRebuild(setDlg),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    IconButton(
                                                      tooltip: 'Regel löschen',
                                                      icon: const Icon(Icons.delete, color: Colors.red),
                                                      onPressed: () {
                                                        titleReplacementTriggerCtrls.removeAt(i);
                                                        titleReplacementReplacementsCtrls.removeAt(i);
                                                        markRebuild(setDlg);
                                                      },
                                                    ),
                                                  ],
                                                ),
                                                const SizedBox(height: 12),
                                                TextField(
                                                  controller: titleReplacementReplacementsCtrls[i],
                                                  decoration: const InputDecoration(
                                                    labelText: 'Ersetzungen (eine pro Zeile)',
                                                    border: OutlineInputBorder(),
                                                    alignLabelWithHint: true,
                                                  ),
                                                  maxLines: 4,
                                                  onChanged: (_) => markRebuild(setDlg),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      },
                                    ),

                                    if (titleReplacementTriggerCtrls.isEmpty)
                                      const Padding(
                                        padding: EdgeInsets.symmetric(vertical: 16),
                                        child: Text(
                                          'Keine Ersetzungsregeln vorhanden. '
                                          'Klicke auf einen Vorschlag oben oder füge eine neue Regel hinzu.',
                                          style: TextStyle(fontStyle: FontStyle.italic, color: Colors.grey),
                                        ),
                                      ),

                                    const SizedBox(height: 8),
                                    FilledButton.icon(
                                      onPressed: () {
                                        titleReplacementTriggerCtrls.add(TextEditingController());
                                        titleReplacementReplacementsCtrls.add(TextEditingController());
                                        markRebuild(setDlg);
                                      },
                                      icon: const Icon(Icons.add),
                                      label: const Text('Neue Regel hinzufügen'),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(height: 8),

                      // Aktionen
                      Row(
                        children: [
                          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Schließen')),
                          const Spacer(),
                          FilledButton(
                            onPressed: () async {
                              final app = context.read<AppState>();
                              final st = app.settings;

                              // Jira
                              st.jiraBaseUrl = baseCtl.text.trim().replaceAll(RegExp(r'/+$'), '');
                              st.jiraEmail = mailCtl.text.trim();
                              st.jiraApiToken = jiraTokCtl.text.trim();
                              st.meetingIssueKey = meetingCtl.text.trim();
                              st.fallbackIssueKey = fallbackCtl.text.trim();

                              // CSV
                              st.csvDelimiter = delimCtl.text.trim().isEmpty ? ';' : delimCtl.text.trim();
                              st.csvHasHeader = hasHeader;
                              st.csvColDescription = descCtl.text.trim();
                              st.csvColDate = dateCtl.text.trim();
                              st.csvColStart = startCtl.text.trim();
                              st.csvColEnd = endCtl.text.trim();
                              st.csvColDuration = durCtl.text.trim();
                              st.csvColPauseTotal = pauseTotalCtl.text.trim();
                              st.csvColPauseRanges = pauseRangesCtl.text.trim();
                              st.csvColAbsenceTotal = bnaCtl.text.trim();
                              st.csvColSick = ktCtl.text.trim();
                              st.csvColHoliday = ftCtl.text.trim();
                              st.csvColVacation = utCtl.text.trim();
                              st.csvColTimeCompensation = zaCtl.text.trim();

                              // GitLab
                              st.gitlabBaseUrl = glBaseCtl.text.trim().replaceAll(RegExp(r'/+$'), '');
                              st.gitlabToken = glTokCtl.text.trim();
                              st.gitlabProjectIds = glProjCtl.text.trim();
                              st.gitlabProjectNames = glProjectNames;
                              st.gitlabAuthorEmail = glMailCtl.text.trim();
                              st.noGitlabAccount = noGitlab;

                              // Meeting-Regeln übernehmen
                              final newMeetingRules = <MeetingRule>[];
                              for (var i = 0; i < meetingRulePatternCtrls.length; i++) {
                                final pattern = meetingRulePatternCtrls[i].text.trim();
                                final ticket = meetingRuleTicketCtrls[i].text.trim();
                                if (pattern.isEmpty || ticket.isEmpty) continue;
                                newMeetingRules.add(
                                  MeetingRule(pattern: pattern, issueKey: ticket),
                                );
                              }
                              st.meetingRules = newMeetingRules;

                              // Non-Meeting Keywords übernehmen
                              final allHints = <String>[
                                ...activeDefaults,
                                ...customHintCtrls.map((c) => c.text.trim()).where((s) => s.isNotEmpty),
                              ];
                              st.nonMeetingHintsMultiline = allHints.join('\n');

                              // Titel-Ersetzungsregeln übernehmen
                              final newTitleReplacementRules = <TitleReplacementRule>[];
                              for (var i = 0; i < titleReplacementTriggerCtrls.length; i++) {
                                final trigger = titleReplacementTriggerCtrls[i].text.trim();
                                final replacementsText = titleReplacementReplacementsCtrls[i].text.trim();
                                if (trigger.isEmpty || replacementsText.isEmpty) continue;
                                final replacements = replacementsText
                                    .split(RegExp(r'\r?\n'))
                                    .map((s) => s.trim())
                                    .where((s) => s.isNotEmpty)
                                    .toList();
                                if (replacements.isEmpty) continue;
                                newTitleReplacementRules.add(
                                  TitleReplacementRule(triggerWord: trigger, replacements: replacements),
                                );
                              }
                              st.titleReplacementRules = newTitleReplacementRules;

                              await app.savePrefs();

                              // Validieren
                              app.markJiraUnknown();
                              app.markGitlabUnknown();
                              final jiraOkay = await app.validateJiraCredentials();
                              final gitlabOkay = await app.validateGitlabCredentials();
                              if (!ctx.mounted || !context.mounted) return;

                              if (jiraOkay && gitlabOkay) {
                                Navigator.of(ctx).pop(); // Settings schließen
                                ScaffoldMessenger.of(context)
                                    .showSnackBar(const SnackBar(content: Text('Gespeichert und verbunden')));
                                return;
                              }

                              // Fehlerfall: Settings-Dialog offen lassen und Fehlgrund anzeigen
                              final problems = <String>[];

                              // Jira-Fehler differenziert
                              if (!jiraOkay) {
                                final jiraCredsOk = app.jiraCredentialFieldsFilled;
                                final jiraTicketsOk = app.jiraTicketFieldsFilled;

                                if (!jiraCredsOk && !jiraTicketsOk) {
                                  problems.add(
                                    'Jira: Zugangsdaten (Base-URL, E-Mail, API-Token) '
                                    'UND Tickets (Meeting/Fallback) sind nicht vollständig.',
                                  );
                                } else if (!jiraCredsOk) {
                                  problems.add(
                                    'Jira: Zugangsdaten (Base-URL, E-Mail, API-Token) fehlen '
                                    'oder sind ungültig.',
                                  );
                                } else if (!jiraTicketsOk) {
                                  problems.add(
                                    'Jira: Verbindung wäre möglich, aber die Tickets für '
                                    'Meetings und Fallback sind nicht gesetzt.',
                                  );
                                } else {
                                  problems.add(
                                    'Jira: Verbindungstest ist fehlgeschlagen. Bitte Zugangsdaten '
                                    'und Berechtigungen prüfen.',
                                  );
                                }
                              }

                              // GitLab-Fehler differenziert
                              if (!gitlabOkay) {
                                final gitlabFieldsOk = app.gitlabFieldsFilled;

                                if (!gitlabFieldsOk) {
                                  problems.add(
                                    'GitLab: URL, PRIVATE-TOKEN oder Projekt-IDs sind nicht vollständig.',
                                  );
                                } else {
                                  problems.add(
                                    'GitLab: Verbindungstest ist fehlgeschlagen. Bitte Base-URL, Token '
                                    'und Projekt-IDs (sowie Token-Rechte) prüfen.',
                                  );
                                }
                              }

                              final buffer = StringBuffer()
                                ..writeln('Die Einstellungen wurden gespeichert,')
                                ..writeln('aber es gab Probleme bei den Verbindungen:')
                                ..writeln()
                                ..writeln(problems.join('\n\n'));

                              await showMessageDialog(ctx, 'Verbindung fehlgeschlagen', buffer.toString());
                            },
                            child: const Text('Speichern'),
                          )
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
