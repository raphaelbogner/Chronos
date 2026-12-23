import 'dart:convert';
import 'dart:io';

import 'package:chronos/models/models.dart';
import 'package:chronos/services/ics_parser.dart';
import 'package:chronos/state/app_state.dart';
import 'package:chronos/ui/home_page.dart';
import 'package:chronos/widgets/draft_log_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Kleiner Jira-Ersatz: merkt sich gebuchte Worklogs. Die Suche liefert wie das
/// echte Jira kurz nach dem Buchen noch nichts.
class _FakeJira {
  late HttpServer server;
  final worklogs = <String, List<Map<String, dynamic>>>{};
  var failWorklogReads = false;

  int get bookings => worklogs.values.fold(0, (sum, l) => sum + l.length);

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final path = req.uri.path;
      Object body = {};
      if (path.endsWith('/myself')) {
        body = {'accountId': 'me'};
      } else if (path.endsWith('/search/jql')) {
        body = {'issues': []};
      } else if (path.endsWith('/worklog')) {
        final key = req.uri.pathSegments[req.uri.pathSegments.length - 2];
        final logs = worklogs.putIfAbsent(key, () => []);
        if (req.method == 'POST') {
          final sent = jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
          logs.add({
            ...sent,
            'id': '$key-${logs.length}',
            'author': {'accountId': 'me'}
          });
        } else {
          if (failWorklogReads) req.response.statusCode = 500;
          body = {'worklogs': logs, 'total': logs.length};
        }
      } else {
        body = {'id': req.uri.pathSegments.last};
      }
      req.response.write(jsonEncode(body));
      await req.response.close();
    });
  }
}

void main() {
  late _FakeJira jira;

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
  }) async {
    HttpOverrides.global = null; // flutter_test blockiert sonst echte Verbindungen
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    jira = _FakeJira();
    final state = AppState();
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

  testWidgets('opening a week calculates it and filters by day', (tester) async {
    await openAndCalculate(tester, meetings: ['Abstimmung'], titleRules: [
      TitleReplacementRule(triggerWord: 'Abstimmung', replacements: ['Analyse']),
    ]);
    await tester.tap(find.text('KW 19 (ab 04.05.)'));
    await settle(tester, () => find.textContaining('– 10.05.2026').evaluate().isNotEmpty && find.text('1 prüfen').evaluate().isNotEmpty);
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
