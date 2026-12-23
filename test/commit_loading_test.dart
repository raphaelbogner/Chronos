import 'dart:io';

import 'package:chronos/logic/commit_assignment.dart';
import 'package:chronos/services/gitlab_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'support/fake_server.dart';

void main() {
  late FakeServer gitlab;

  setUp(() async {
    HttpOverrides.global = null;
    gitlab = FakeServer();
    await gitlab.start();
  });
  tearDown(() => gitlab.server.close(force: true));

  Future<List<GitlabCommit>> load() => GitlabApi(baseUrl: 'http://127.0.0.1:${gitlab.server.port}', token: 'x')
      .fetchCommits(projectId: '1', since: DateTime.utc(2026), until: DateTime.utc(2027));

  Map<String, dynamic> commit(int id, DateTime at) =>
      {'id': '$id', 'message': 'A-$id x', 'committed_date': at.toIso8601String()};

  test('finds every commit although GitLab repeats the first page', () async {
    final newest = DateTime.utc(2026, 12, 20);
    gitlab.commits = [for (var i = 0; i < 2500; i++) commit(i, newest.subtract(Duration(hours: 3 * i)))];

    final commits = await load();

    expect(commits.map((c) => c.id).toSet(), hasLength(2500));
    expect(commits, hasLength(2500));
  });

  test('ends when many commits share the same second', () async {
    gitlab.commits = [for (var i = 0; i < 150; i++) commit(i, DateTime.utc(2026, 5, 4, 10))];

    expect(await load(), hasLength(100));
  });

  test('says why a month has no usable commits', () async {
    await initializeDateFormatting('de_DE');
    final months = [for (var m = 1; m <= 4; m++) DateTime(2026, m, 5)];

    final counted = countCommitsByMonth(
      months,
      loaded: [months[1], months[1], months[2], months[3]],
      own: [months[2], months[3]],
      withTicket: [months[3]],
    );
    final warning = missingCommitsWarning(counted)!;

    expect(warning, contains('Januar 2026: keine Commits in den gewählten Projekten'));
    expect(warning, contains('Februar 2026: 2 Commits, aber keiner mit deiner Author-E-Mail'));
    expect(warning, contains('März 2026: 1 eigene Commits, aber keiner mit Ticketnummer'));
    expect(warning, isNot(contains('April')));
    expect(missingCommitsWarning(counted.sublist(3)), isNull);
  });
}
