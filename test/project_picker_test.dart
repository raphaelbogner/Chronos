import 'dart:io';

import 'package:chronos/models/models.dart';
import 'package:chronos/services/gitlab_api.dart';
import 'package:chronos/state/app_state.dart';
import 'package:chronos/ui/project_picker_dialog.dart';
import 'package:chronos/ui/settings_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/fake_server.dart';

void main() {
  late FakeServer gitlab;
  Map<String, String>? result;

  Map<String, dynamic> project(int id, String path) =>
      {'id': id, 'path_with_namespace': path, 'last_activity_at': '2026-05-04T10:00:00Z'};

  Future<void> start() async {
    HttpOverrides.global = null;
    gitlab = FakeServer()
      ..projects = [project(1, 'team/app'), project(2, 'team/server'), project(3, 'privat/notizen')]
      ..contributed = [project(2, 'team/server'), project(9, 'intern/werkzeug')];
    await gitlab.start();
  }

  GitlabApi api() => GitlabApi(baseUrl: 'http://127.0.0.1:${gitlab.server.port}/', token: 'x');

  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(done(), isTrue);
  }

  Future<void> open(WidgetTester tester, List<String> selected, {bool refuse = false}) async {
    result = null;
    await tester.runAsync(start);
    gitlab.refuseToken = refuse;
    addTearDown(() => gitlab.server.close(force: true));
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await showProjectPicker(context, api: api(), selected: selected),
          child: const Text('öffnen'),
        ),
      ),
    ));
    await tester.tap(find.text('öffnen'));
    await tester.pump();
    await settle(tester, () => find.byType(LinearProgressIndicator).evaluate().isEmpty);
  }

  test('lists every page once, own projects first', () async {
    await start();
    addTearDown(() => gitlab.server.close(force: true));
    gitlab.projects = [for (var i = 1; i <= 250; i++) project(i, 'team/p$i')];

    final projects = await api().fetchProjects();

    expect(projects, hasLength(250));
    expect(projects.take(2).map((p) => p.id), ['2', '9']);
    expect(projects.where((p) => p.contributed), hasLength(2));
  });

  testWidgets('picks projects by name and keeps unknown ones', (tester) async {
    await open(tester, ['77', 'team/app']);

    expect(find.text('Projekt 77'), findsOneWidget);
    expect(find.textContaining('nicht in deiner Projektliste'), findsOneWidget);
    await tester.tap(find.text('Alle auswählen'));
    await tester.enterText(find.byType(TextField), 'notiz');
    await tester.pump();
    expect(find.text('team/app'), findsNothing);
    await tester.tap(find.text('privat/notizen'));
    await tester.pump();
    await tester.tap(find.text('Übernehmen (5)'));
    await tester.pumpAndSettle();

    expect(result, {
      '77': 'Projekt 77',
      '1': 'team/app',
      '2': 'team/server',
      '9': 'intern/werkzeug',
      '3': 'privat/notizen',
    });
  });

  testWidgets('adds a project that is not in the list', (tester) async {
    await open(tester, []);

    await tester.enterText(find.byType(TextField), '4711');
    await tester.pump();
    await tester.tap(find.text('Projekt „4711" hinzufügen'));
    await tester.pump();
    await tester.tap(find.text('Übernehmen (1)'));
    await tester.pumpAndSettle();

    expect(result!.keys, ['4711']);
  });

  testWidgets('explains a refused token and keeps the selection', (tester) async {
    await open(tester, ['1'], refuse: true);

    expect(find.textContaining('Token abgelehnt'), findsOneWidget);
    expect(find.text('Übernehmen (1)'), findsOneWidget);

    // Die zweite Anfrage läuft noch nach
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
  });

  testWidgets('settings show names and ask for URL and token first', (tester) async {
    tester.view.physicalSize = const Size(1800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState()
      ..settings = SettingsModel(gitlabProjectIds: '1, 5', gitlabProjectNames: {'1': 'team/app'});
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: state,
      child: MaterialApp(
        home: Builder(
          builder: (context) => TextButton(onPressed: () => showSettingsDialog(context), child: const Text('öffnen')),
        ),
      ),
    ));
    await tester.tap(find.text('öffnen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('GitLab').first);
    await tester.pumpAndSettle();

    expect(find.text('team/app'), findsOneWidget);
    expect(find.text('Projekt 5'), findsOneWidget);
    await tester.tap(find.byTooltip('Entfernen').first);
    await tester.pumpAndSettle();
    expect(find.text('team/app'), findsNothing);

    await tester.ensureVisible(find.text('Projekte auswählen'));
    await tester.tap(find.text('Projekte auswählen'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Trag zuerst'), findsOneWidget);
  });

  test('project names survive saving', () {
    final s = SettingsModel(gitlabProjectIds: '1 2,2', gitlabProjectNames: {'1': 'team/app'});
    final back = SettingsModel.fromJson(s.toJson());
    expect(back.gitlabProjectIdList, ['1', '2']);
    expect(back.gitlabProjectNames, {'1': 'team/app'});
    expect(SettingsModel.fromJson({}).gitlabProjectNames, isEmpty);
  });
}
