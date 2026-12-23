import 'dart:convert';
import 'dart:io';

import 'package:chronos/models/models.dart';
import 'package:chronos/services/draft_store.dart';
import 'package:chronos/services/ics_parser.dart';
import 'package:chronos/state/app_state.dart';
import 'package:chronos/ui/home_page.dart';
import 'package:chronos/widgets/draft_log_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_server.dart';
import 'support/test_app_state.dart';

void main() {
  late FakeServer jira;

  setUpAll(() => initializeDateFormatting('de_DE'));

  /// Lässt echte Netzwerkaufrufe laufen und zeichnet zwischendurch neu.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(done(), isTrue, reason: 'Erwarteter Zustand wurde nicht erreicht');
  }

  Future<void> openAndCalculate(
    WidgetTester tester, {
    List<String> meetings = const ['Review'],
    List<TitleReplacementRule> titleRules = const [],
    Set<String> touched = const {},
    DraftStore? store,
  }) async {
    HttpOverrides.global = null; // flutter_test blockiert sonst echte Verbindungen
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    setNonMeetingHints(SettingsModel.defaultNonMeetingHintsList);
    jira = FakeServer()..touched = touched;
    final AppState state = TestAppState(draftStore: store);
    await tester.runAsync(() async {
      await jira.start();
      state.settings = SettingsModel(
        jiraBaseUrl: 'http://127.0.0.1:${jira.server.port}',
        jiraEmail: 'me@example.com',
        jiraApiToken: 'x',
        meetingIssueKey: 'MEET-1',
        fallbackIssueKey: 'WORK-1',
        noGitlabAccount: true,
        titleReplacementRules: titleRules,
      );
      expect(await state.validateJiraCredentials(), isTrue);
      expect(await state.validateGitlabCredentials(), isTrue);
    });
    addTearDown(() => jira.server.close(force: true));

    final day = DateTime(2026, 5, 4);
    DateTime at(int h) => DateTime(2026, 5, 4, h);
    state.timetac = [
      TimetacRow(description: '', date: day, start: at(8), end: at(16), duration: const Duration(hours: 8)),
    ];
    state.icsEvents = [
      for (final (i, title) in meetings.indexed)
        IcsEvent(start: at(9 + 2 * i), end: at(10 + 2 * i), summary: title, allDay: false, attendeeCount: 3),
    ];

    await tester.pumpWidget(ChangeNotifierProvider.value(value: state, child: const MaterialApp(home: HomePage())));
    await tester.pump();
    await tester.tap(find.text('Verstanden')); // Hinweis "Kein GitLab Account"
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(find.text('Berechnen'));
    await settle(tester, () => find.text('Geplante Worklogs').evaluate().isNotEmpty);
  }

  Future<void> book(WidgetTester tester, String expectedDialog) async {
    await tester.tap(find.text('Buchen (Jira)'));
    await settle(tester, () => find.text(expectedDialog).evaluate().isNotEmpty);
    await tester.tap(find.text('OK').last);
    await settle(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
    expect(find.byType(HomePage), findsOneWidget);
  }

  testWidgets('booking twice only books once', (tester) async {
    await openAndCalculate(tester);

    await book(tester, 'Buchen erfolgreich');
    expect(jira.bookings, 3); // 8–9 Arbeit, 9–10 Meeting, 10–16 Arbeit
    expect(find.byTooltip('Schon in Jira gebucht (wird übersprungen)'), findsNWidgets(3));

    await book(tester, 'Keine Buchungen vorgenommen');
    expect(jira.bookings, 3);
  });

  testWidgets('meeting titles only change after being chosen', (tester) async {
    await openAndCalculate(
      tester,
      meetings: ['Abstimmung A', 'Abstimmung A', 'Abstimmung B'],
      titleRules: [
        TitleReplacementRule(triggerWord: 'Abstimmung', replacements: ['Konzept', 'Analyse']),
        TitleReplacementRule(triggerWord: 'Meeting', replacements: ['Projektmeeting']),
      ],
    );
    expect(find.text('Meeting – Abstimmung A'), findsNWidgets(2));
    expect(find.textContaining('3 Meeting(s) mit Titelvorschlag'), findsOneWidget);

    await tester.tap(find.byTooltip('Titelvorschlag auswählen').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Projektmeeting'), findsNothing); // Präfix „Meeting –" zählt nicht
    await tester.tap(find.text('Meeting – Analyse A'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Meeting – Analyse A'), findsNWidgets(2));
    expect(find.textContaining('1 Meeting(s) mit Titelvorschlag'), findsOneWidget);

    await book(tester, 'Buchen erfolgreich');
    final comments = [for (final w in jira.worklogs['MEET-1']!) jsonEncode(w['comment'])];
    expect(comments.where((c) => c.contains('Analyse A')), hasLength(2));
    expect(comments.where((c) => c.contains('Abstimmung B')), hasLength(1));
  });

  testWidgets('the overview shows what needs checking and filters the list', (tester) async {
    await openAndCalculate(tester, meetings: ['Abstimmung'], titleRules: [
      TitleReplacementRule(triggerWord: 'Abstimmung', replacements: ['Analyse']),
    ]);
    expect(find.text('1 prüfen'), findsOneWidget);
    expect(find.text('8h 00m offen'), findsOneWidget);

    await tester.tap(find.text('Nur zu prüfende (1)'));
    await tester.pumpAndSettle();
    expect(find.byType(DraftLogTile), findsOneWidget);

    await tester.tap(find.byTooltip('Titelvorschlag auswählen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Original behalten: Meeting – Abstimmung'));
    await tester.pumpAndSettle();
    expect(find.text('Nichts mehr zu prüfen.'), findsOneWidget);

    await tester.tap(find.text('Nur zu prüfende (0)'));
    await book(tester, 'Buchen erfolgreich');
    expect(find.text('gebucht'), findsOneWidget);
  });

  AppState stateOf(WidgetTester tester) =>
      Provider.of<AppState>(tester.element(find.byType(HomePage)), listen: false);

  /// Wählt im offenen Suchfenster das Ticket aus den Treffern.
  Future<void> pickTicket(WidgetTester tester, String ticket) async {
    final hit = find.widgetWithText(ListTile, ticket);
    await settle(tester, () => hit.evaluate().isNotEmpty);
    await tester.tap(hit);
    await tester.pumpAndSettle();
  }

  testWidgets('the review window changes equal meetings together', (tester) async {
    await openAndCalculate(tester, meetings: ['Daily', 'Daily', 'Skill-Workshop']);
    jira.searchable = {'TEAM-1'};

    // „ski" steckt in „Skill", deshalb fehlt der Workshop zuerst
    expect(find.widgetWithText(TextField, 'Meeting – Skill-Workshop'), findsNothing);
    await tester.tap(find.textContaining('1 Termin(e) zählen nicht als Meeting'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Keyword „ski"'), findsOneWidget);
    await tester.tap(find.text('Doch ein Meeting'));
    await tester.pumpAndSettle();
    expect(find.text('Hier gibt es nichts mehr zu tun.'), findsOneWidget);

    await tester.tap(find.text('Meetings (2)'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 ×  ·  2h 00m'), findsOneWidget);
    await tester.tap(find.text('Ticket ändern').first); // Daily hat die meiste Zeit
    await tester.pump(const Duration(milliseconds: 300));
    await pickTicket(tester, 'TEAM-1');
    await tester.tap(find.text('Fertig'));
    await tester.pumpAndSettle();

    expect(stateOf(tester).settings.meetingRules.single.pattern, '"Daily"');
    expect(stateOf(tester).settings.nonMeetingHintsList, contains('!skill-workshop'));

    await book(tester, 'Buchen erfolgreich');
    expect(jira.worklogs['TEAM-1'], hasLength(2));
    expect(jira.worklogs['MEET-1'], hasLength(1));
    expect(jira.worklogs['WORK-1'], hasLength(4)); // 8–9, 10–11, 12–13, 14–16
    expect(jira.mailedBookings, 0);

    // Beim nächsten Berechnen gilt beides von selbst
    jira.worklogs.clear();
    await tester.tap(find.text('Berechnen'));
    await tester.pump(); // die alte Liste verschwindet
    await settle(tester, () => find.text('TEAM-1').evaluate().length == 2);
    expect(find.widgetWithText(TextField, 'Meeting – Skill-Workshop'), findsOneWidget);
  });

  testWidgets('changing one meeting offers to change all of them', (tester) async {
    await openAndCalculate(tester, meetings: ['Daily', 'Daily', 'Daily']);
    jira.searchable = {'TEAM-1', 'TEAM-2'};
    final changeDaily = find.descendant(
      of: find.ancestor(
        of: find.widgetWithText(TextField, 'Meeting – Daily').first,
        matching: find.byType(DraftLogTile),
      ),
      matching: find.byTooltip('Ticket ändern'),
    );

    await tester.tap(changeDaily);
    await tester.pump(const Duration(milliseconds: 300));
    await pickTicket(tester, 'TEAM-1');
    await tester.tap(find.text('Nur diesen Termin'));
    await tester.pumpAndSettle();
    expect(find.text('TEAM-1'), findsOneWidget);
    expect(stateOf(tester).settings.meetingRules, isEmpty);

    await tester.tap(changeDaily);
    await tester.pump(const Duration(milliseconds: 300));
    await pickTicket(tester, 'TEAM-2');
    await tester.tap(find.text('Alle 3'));
    await tester.pumpAndSettle();
    expect(find.text('TEAM-2'), findsNWidgets(3));
    expect(stateOf(tester).settings.meetingRules.single.issueKey, 'TEAM-2');
    for (var i = 0; i < 10; i++) {
      // Der Titel des Tickets lädt noch
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
  });

  testWidgets('tickets touched in Jira are offered for guessed work', (tester) async {
    await openAndCalculate(tester, touched: {'DEV-7'});
    await tester.tap(find.text('Durcharbeiten'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Arbeit (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(Dialog), matching: find.text('WORK-1 – Titel WORK-1'))); // aufklappen
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ActionChip, 'DEV-7 Titel DEV-7'), findsNWidgets(2));
    await tester.tap(find.widgetWithText(ActionChip, 'DEV-7 Titel DEV-7').first);
    await tester.pumpAndSettle();
    expect(find.text('Arbeit (2)'), findsOneWidget);
    expect(find.text('DEV-7 – Titel DEV-7'), findsOneWidget);

    // Den Rest über die Auswahl
    jira.searchable = {'DEV-8'};
    await tester.tap(find.text('Alle auswählen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ticket für Auswahl ändern'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField).last, 'DEV-8'); // verschiedene Tickets, deshalb leer
    await pickTicket(tester, 'DEV-8');
    await tester.tap(find.text('Fertig'));
    await tester.pumpAndSettle();
    await book(tester, 'Buchen erfolgreich');
    expect(jira.worklogs['DEV-8'], hasLength(2));
  });

  testWidgets('unfinished work is still there after a restart', (tester) async {
    final folder = Directory.systemTemp.createTempSync('chronos_test');
    addTearDown(() => folder.deleteSync(recursive: true));
    final store = DraftStore(File('${folder.path}/stand.dat'));
    await openAndCalculate(tester, store: store);
    final old = stateOf(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Meeting – Review'), 'Meeting – Mein Text');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(seconds: 2));
    expect(store.file.existsSync(), isTrue);

    await tester.pumpWidget(const SizedBox()); // Chronos wird geschlossen
    await tester.runAsync(old.savePrefs);
    final state = AppState(draftStore: store);
    await tester.runAsync(state.loadPrefs);
    // loadPrefs macht aus der Testadresse https
    state.settings.jiraBaseUrl = 'http://127.0.0.1:${jira.server.port}';
    await tester.runAsync(state.validateJiraCredentials);

    await tester.pumpWidget(ChangeNotifierProvider.value(value: state, child: const MaterialApp(home: HomePage())));
    await tester.pump();
    await tester.tap(find.text('Verstanden'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.widgetWithText(TextField, 'Meeting – Mein Text'), findsOneWidget);
    expect(find.textContaining('Zwischenstand vom'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));

    await book(tester, 'Buchen erfolgreich');
    await tester.pump(const Duration(seconds: 2));
    expect(jsonEncode(jira.worklogs['MEET-1']), contains('Mein Text'));
    expect(store.file.existsSync(), isFalse); // alles gebucht, nichts aufzuheben
  });

  testWidgets('booking still works when Jira insists on mails', (tester) async {
    await openAndCalculate(tester);
    jira.refuseMuting = true;
    await book(tester, 'Buchen erfolgreich');
    expect(jira.bookings, 3);
    expect(jira.mailedBookings, 3);
  });

  testWidgets('settings, day picker and ticket search open and work', (tester) async {
    await openAndCalculate(tester);
    final state = Provider.of<AppState>(tester.element(find.byType(HomePage)), listen: false);

    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();
    for (final tab in tester.widgetList<Tab>(find.byType(Tab)).toList()) {
      await tester.tap(find.byWidget(tab));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.text('Schließen'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Zeitraum wählen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Einzeltage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alle auswählen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Übernehmen'));
    await tester.pumpAndSettle();
    expect(state.effectiveSelectedDates, {DateTime(2026, 5, 4)});

    await tester.tap(find.text('Berechnen'));
    await settle(tester, () => find.byType(DraftLogTile).evaluate().isNotEmpty);
    await tester.tap(find.byTooltip('Ticket ändern').first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Abbrechen')); // während die Suche noch läuft
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(seconds: 2));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing is booked when existing worklogs cannot be read', (tester) async {
    await openAndCalculate(tester);
    jira.failWorklogReads = true;

    await book(tester, 'Nichts gebucht');
    expect(jira.bookings, 0);
  });
}
