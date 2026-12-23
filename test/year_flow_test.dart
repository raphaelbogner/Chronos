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

import 'support/fake_server.dart';
import 'support/test_app_state.dart';

/// Ein ganzes Jahr von der Berechnung bis zum Buchen eines Monats.
void main() {
  setUpAll(() => initializeDateFormatting('de_DE'));

  testWidgets('a whole year is calculated once and booked month by month', (tester) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final workdays = [
      for (var i = 0; i < 365; i++) DateTime(2026, 1, 1 + i),
    ].where((d) => d.weekday <= 5).toList();
    DateTime at(DateTime d, int h, [int m = 0]) => DateTime(d.year, d.month, d.day, h, m);

    final server = FakeServer();
    final AppState state = TestAppState();
    await tester.runAsync(() async {
      await server.start();
      final url = 'http://127.0.0.1:${server.server.port}';
      state.settings = SettingsModel(
        jiraBaseUrl: url,
        jiraEmail: 'me@example.com',
        jiraApiToken: 'x',
        meetingIssueKey: 'MEET-1',
        fallbackIssueKey: 'WORK-1',
        gitlabBaseUrl: url,
        gitlabToken: 'x',
        gitlabProjectIds: '1',
      );
      expect(await state.validateJiraCredentials(), isTrue);
      expect(await state.validateGitlabCredentials(), isTrue);
    });
    addTearDown(() => server.server.close(force: true));

    // Je Tag zwei eigene Commits und viele von Kollegen: zusammen über 6.500,
    // die eigenen aus dem Januar liegen also jenseits von 5.000.
    server.commits = [
      for (final d in workdays.reversed) ...[
        for (var i = 0; i < 23; i++) _commit('OTHER-1', 'someone@example.com', at(d, 17)),
        _commit('DEV-${d.month * 10 + 1}', 'me@example.com', at(d, 16)),
        _commit('DEV-${d.month * 10}', 'me@example.com', at(d, 11)),
      ],
    ];
    expect(server.commits.length, greaterThan(6500));

    // Januar und Februar sind schon gebucht, aber auf ein anderes Ticket
    server.worklogs['OLD-1'] = [
      for (final d in workdays.where((d) => d.month <= 2))
        {
          'id': 'old-${d.month}-${d.day}',
          'author': {'accountId': 'me'},
          'started': '${at(d, 8).toUtc().toIso8601String().substring(0, 23)}+0000',
          'timeSpentSeconds': 8 * 3600,
        }
    ];
    server.searchable = {'OLD-1'};
    server.limitEvery = 50;

    state.timetac = [
      for (final d in workdays)
        TimetacRow(description: '', date: d, start: at(d, 8), end: at(d, 16), duration: const Duration(hours: 8)),
    ];
    state.icsEvents = [
      for (final d in workdays.where((d) => d.month != 7))
        IcsEvent(start: at(d, 9), end: at(d, 9, 30), summary: 'Daily', allDay: false, attendeeCount: 3),
    ];

    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 1500 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue, reason: 'Erwarteter Zustand wurde nicht erreicht');
      await tester.pump(const Duration(milliseconds: 500));
    }

    await tester.pumpWidget(ChangeNotifierProvider.value(value: state, child: const MaterialApp(home: HomePage())));
    await tester.tap(find.text('Berechnen'));
    await settle(() => find.text('Bitte prüfen').evaluate().isNotEmpty);
    expect(find.textContaining('keinen einzigen Termin für: Juli 2026'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(state.gitlabCommits, hasLength(server.commits.length));

    // Gebuchte Monate sind erledigt, gezeigt wird nur der erste offene
    expect(find.text('gebucht'), findsNWidgets(2));
    expect(find.text('Buchen: März 2026'), findsOneWidget);
    final march = workdays.where((d) => d.month == 3).length;
    expect(find.text('02.03.2026'), findsOneWidget);
    expect(find.byType(DraftLogTile), findsAtLeastNWidgets(4)); // Arbeit, Daily, Arbeit, Arbeit

    // Vergleichen betrifft denselben Monat, Durcharbeiten geht für das ganze Jahr
    expect(find.text('Zeiten vergleichen: März 2026'), findsOneWidget);
    server.searchable = {'OLD-1', 'TEAM-1'};
    final dailies = workdays.where((d) => d.month > 2 && d.month != 7).length;
    await tester.tap(find.text('Durcharbeiten'));
    await tester.pumpAndSettle();
    expect(find.textContaining('$dailies ×'), findsOneWidget);
    await tester.tap(find.text('Ticket ändern'));
    await settle(() => find.widgetWithText(ListTile, 'TEAM-1').evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(ListTile, 'TEAM-1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fertig'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Buchen: März 2026'));
    await settle(() => find.text('Buchen erfolgreich').evaluate().isNotEmpty);
    await tester.tap(find.text('OK').last);
    await tester.pumpAndSettle();

    Iterable<Map<String, dynamic>> booked() =>
        server.worklogs.entries.where((e) => e.key != 'OLD-1').expand((e) => e.value);
    expect(server.rejected, greaterThan(0));
    expect(booked(), hasLength(4 * march)); // auch die Tage, die nie sichtbar waren
    expect(booked().every((w) => (w['started'] as String).startsWith('2026-03-')), isTrue);
    expect(server.worklogs['DEV-30'], hasLength(2 * march)); // bis 11 Uhr, um das Daily herum
    expect(server.worklogs['TEAM-1'], hasLength(march));
    expect(find.text('gebucht'), findsAtLeastNWidgets(3));

    // Alles auf einmal geht auch, aber nur nach Rückfrage
    await tester.tap(find.text('Gesamt'));
    await tester.pumpAndSettle();
    expect(find.text('01.01.2026'), findsOneWidget);
    await tester.tap(find.text('Buchen (Jira)'));
    await tester.pumpAndSettle();
    expect(find.text('12 Monate auf einmal buchen?'), findsOneWidget);
    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();
    expect(booked(), hasLength(4 * march));
  });
}

var _commits = 0;

Map<String, dynamic> _commit(String ticket, String author, DateTime at) => {
      'id': '${_commits++}',
      'message': '$ticket Änderung',
      'author_email': author,
      'committed_date': at.toUtc().toIso8601String(),
    };
