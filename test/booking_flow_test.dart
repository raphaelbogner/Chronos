import 'dart:convert';
import 'dart:io';

import 'package:chronos/main.dart';
import 'package:chronos/models/models.dart';
import 'package:chronos/services/ics_parser.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

  /// Lässt echte Netzwerkaufrufe laufen und zeichnet zwischendurch neu.
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(done(), isTrue, reason: 'Erwarteter Zustand wurde nicht erreicht');
  }

  Future<void> openAndCalculate(WidgetTester tester) async {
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
      IcsEvent(start: at(9), end: at(10), summary: 'Review', allDay: false, attendeeCount: 3),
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

  testWidgets('nothing is booked when existing worklogs cannot be read', (tester) async {
    await openAndCalculate(tester);
    jira.failWorklogReads = true;

    await book(tester, 'Nichts gebucht');
    expect(jira.bookings, 0);
  });
}
