import 'dart:convert';
import 'dart:io';

import 'package:chronos/logic/duplicate_check.dart';
import 'package:chronos/logic/worklog_builder.dart';
import 'package:chronos/services/delete_mode_service.dart';
import 'package:chronos/services/jira_api.dart';
import 'package:chronos/services/jira_worklog_api.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime t(int h, [int m = 0, int s = 0]) => DateTime(2026, 5, 4, h, m, s);

DraftLog draft(DateTime start, DateTime end, String key, {bool isPause = false}) =>
    DraftLog(start: start, end: end, issueKey: key, note: '', isPause: isPause);

JiraWorklog booked(DateTime start, DateTime end, String key) =>
    JiraWorklog(id: '1', issueKey: key, authorAccountId: 'me', started: start, timeSpent: end.difference(start));

DeltaState check(DraftLog d, List<JiraWorklog> existing) {
  markExistingWorklogs([d], existing);
  return d.deltaState;
}

void main() {
  group('markExistingWorklogs', () {
    test('same ticket and time is a duplicate', () {
      expect(check(draft(t(8), t(10), 'A-1'), [booked(t(8), t(10), 'A-1')]), DeltaState.duplicate);
    });

    test('same time on another ticket is an overlap, not new', () {
      expect(check(draft(t(8), t(10), 'B-2'), [booked(t(8), t(10), 'A-1')]), DeltaState.overlap);
    });

    test('ticket keys are compared case-insensitively', () {
      expect(check(draft(t(8), t(10), 'a-1'), [booked(t(8), t(10), 'A-1')]), DeltaState.duplicate);
    });

    test('adjacent entries stay new', () {
      expect(check(draft(t(10), t(12), 'B-2'), [booked(t(8), t(10), 'A-1')]), DeltaState.newEntry);
    });

    test('rounding leftovers below one minute on another ticket are ignored', () {
      expect(check(draft(t(10), t(12), 'B-2'), [booked(t(8), t(10, 0, 30), 'A-1')]), DeltaState.newEntry);
    });

    test('state is reset when the entry moves to a free slot', () {
      final d = draft(t(8), t(10), 'A-1')..deltaState = DeltaState.duplicate;
      d.start = t(14);
      d.end = t(16);
      expect(check(d, [booked(t(8), t(10), 'A-1')]), DeltaState.newEntry);
    });

    test('time that is completely booked elsewhere needs no checking', () {
      final d = draft(t(8), t(10), 'B-2');
      check(d, [booked(t(9), t(11), 'A-1'), booked(t(7), t(9), 'C-3')]);
      expect((d.isOverlap, d.fullyBooked, d.needsCheck), (true, true, false));

      check(d, [booked(t(8), t(9), 'A-1')]); // eine Stunde fehlt
      expect((d.isOverlap, d.fullyBooked, d.needsCheck), (true, false, true));
    });

    test('pauses are never marked', () {
      expect(check(draft(t(12), t(13), '', isPause: true), [booked(t(8), t(17), 'A-1')]), DeltaState.newEntry);
    });
  });

  group('DeleteModeService.fetchMyWorklogs', () {
    late HttpServer server;
    late DeleteModeService service;
    late Map<String, List<Map<String, dynamic>>> worklogs;
    late List<List<String>> searchPages;
    late Set<String> failing;

    Map<String, dynamic> wl(String id, DateTime start, {String author = 'me'}) => {
          'id': id,
          'started': '${start.toUtc().toIso8601String().substring(0, 23)}+0000',
          'timeSpentSeconds': 3600,
          'author': {'accountId': author},
          'comment': {
            'type': 'doc',
            'content': [
              {
                'type': 'paragraph',
                'content': [
                  {'type': 'text', 'text': 'Notiz $id'}
                ]
              }
            ]
          },
        };

    setUp(() async {
      worklogs = {};
      searchPages = [[]];
      failing = {};
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final path = req.uri.path;
        Object body = {};
        if (path.endsWith('/search/jql')) {
          final page = int.parse(req.uri.queryParameters['nextPageToken'] ?? '0');
          body = {
            'issues': [for (final k in searchPages[page]) {'key': k}],
            if (page + 1 < searchPages.length) 'nextPageToken': '${page + 1}',
          };
          if (failing.contains('search')) req.response.statusCode = 503;
        } else {
          final key = req.uri.pathSegments[req.uri.pathSegments.length - 2];
          final logs = worklogs[key];
          if (logs == null) req.response.statusCode = 404;
          if (failing.contains(key)) req.response.statusCode = 500;
          body = {'worklogs': logs ?? [], 'total': logs?.length ?? 0};
        }
        req.response.write(jsonEncode(body));
        await req.response.close();
      });
      final url = 'http://127.0.0.1:${server.port}';
      service = DeleteModeService(
        jiraApi: JiraApi(baseUrl: url, email: 'me@example.com', apiToken: 'x'),
        worklogApi: JiraWorklogApi(baseUrl: url, email: 'me@example.com', apiToken: 'x'),
        currentUserAccountId: 'me',
      );
    });

    tearDown(() => server.close(force: true));

    test('finds bookings on tickets that are not planned, across all result pages', () async {
      searchPages = [
        ['A-1'],
        ['B-2']
      ];
      worklogs = {
        'A-1': [wl('1', t(8)), wl('2', t(9), author: 'someone')],
        'B-2': [wl('3', t(10)), wl('4', DateTime(2026, 5, 6, 8))],
      };

      final logs = await service.fetchMyWorklogs(from: t(8), to: t(17));

      expect(logs.map((w) => w.id), ['1', '3']);
      expect(logs.first.comment, 'Notiz 1');
    });

    test('also checks tickets the search does not know yet', () async {
      worklogs = {
        'C-3': [wl('5', t(8))]
      };
      final logs = await service.fetchMyWorklogs(from: t(8), to: t(17), alsoCheckIssues: {'c-3', '', 'GONE-1'});
      expect(logs.map((w) => w.issueKey), ['C-3']);
    });

    test('throws instead of reporting nothing when the search fails', () async {
      failing = {'search'};
      await expectLater(service.fetchMyWorklogs(from: t(8), to: t(17)), throwsA(isA<JiraRequestException>()));
    });

    test('throws when a single ticket cannot be loaded', () async {
      searchPages = [
        ['A-1']
      ];
      worklogs = {'A-1': []};
      failing = {'A-1'};
      await expectLater(service.fetchMyWorklogs(from: t(8), to: t(17)), throwsA(isA<JiraRequestException>()));
    });
  });
}
