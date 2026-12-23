import 'dart:convert';
import 'dart:io';

/// Kleiner Ersatz für Jira und GitLab: merkt sich gebuchte Worklogs. Die Suche liefert wie das
/// echte Jira kurz nach dem Buchen noch nichts.
class FakeServer {
  late HttpServer server;
  final worklogs = <String, List<Map<String, dynamic>>>{};
  var failWorklogReads = false;

  /// Lehnt jede so vielte Buchung wegen zu vieler Anfragen ab
  int? limitEvery;
  var rejected = 0;
  var _posts = 0;

  /// Commits, neueste zuerst wie bei GitLab
  List<Map<String, dynamic>> commits = [];

  /// Projekte in GitLab: Mitglied bzw. selbst bearbeitet
  List<Map<String, dynamic>> projects = [];
  List<Map<String, dynamic>> contributed = [];
  var refuseToken = false;

  /// Tickets, die die Jira-Suche schon kennt
  Set<String> searchable = {};

  /// Tickets, die an jedem Tag in Jira bearbeitet wurden
  Set<String> touched = {};

  /// Lehnt Buchungen ohne Mail an die Beobachter ab
  var refuseMuting = false;
  var mailedBookings = 0;

  int get bookings => worklogs.values.fold(0, (sum, l) => sum + l.length);

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final path = req.uri.path;
      Object body = {};
      if (path.endsWith('/repository/commits')) {
        // Wie das echte GitLab mit all=true: jede Seite liefert dieselben neuesten Commits
        final query = req.uri.queryParameters;
        final since = DateTime.parse(query['since']!), until = DateTime.parse(query['until']!);
        body = commits.where((c) {
          final at = DateTime.parse(c['committed_date'] as String);
          return !at.isBefore(since) && !at.isAfter(until);
        }).take(int.parse(query['per_page']!)).toList();
      } else if (path.endsWith('projects')) {
        if (refuseToken) req.response.statusCode = 401;
        final page = int.parse(req.uri.queryParameters['page']!);
        final size = int.parse(req.uri.queryParameters['per_page']!);
        final list = path.endsWith('/contributed_projects') ? contributed : projects;
        body = list.skip((page - 1) * size).take(size).toList();
      } else if (path.endsWith('/myself')) {
        body = {'accountId': 'me'};
      } else if (path.endsWith('/search/jql')) {
        final jql = req.uri.queryParameters['jql']!;
        final Iterable<String> found = jql.startsWith('key in (')
            ? jql.substring(8, jql.length - 1).split(',')
            : jql.contains('updatedBy')
                ? touched
                : searchable;
        body = {
          'issues': [
            for (final key in found)
              {
                'key': key,
                'fields': {'summary': 'Titel $key'}
              }
          ]
        };
      } else if (path.endsWith('/worklog')) {
        final key = req.uri.pathSegments[req.uri.pathSegments.length - 2];
        final logs = worklogs.putIfAbsent(key, () => []);
        final muted = req.uri.queryParameters['notifyUsers'] == 'false';
        if (req.method == 'POST' && muted && refuseMuting) {
          req.response.statusCode = 403;
        } else if (req.method == 'POST' && limitEvery != null && ++_posts % limitEvery! == 0) {
          rejected++;
          req.response.statusCode = 429;
          req.response.headers.set(HttpHeaders.retryAfterHeader, '1');
        } else if (req.method == 'POST') {
          if (!muted) mailedBookings++;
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
