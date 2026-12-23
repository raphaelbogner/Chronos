// lib/services/jira_worklog_api.dart
import 'dart:convert';
import 'dart:io';

import 'jira_api.dart' show JiraRequestException;
import 'request_limits.dart';

class JiraWorklogResponse {
  JiraWorklogResponse({required this.ok, this.body});
  final bool ok;
  final String? body;
}

class JiraWorklog {
  JiraWorklog({
    required this.id,
    required this.issueKey,
    required this.authorAccountId,
    required this.started,
    required this.timeSpent,
    this.comment = '',
  });

  final String id;
  final String issueKey;
  final String authorAccountId;
  final DateTime started;
  final Duration timeSpent;

  /// Kommentar als reiner Text (ohne Formatierung)
  final String comment;

  DateTime get end => started.add(timeSpent);

  Map<String, dynamic> toJson() => {
        'id': id,
        'issueKey': issueKey,
        'started': started.toIso8601String(),
        'seconds': timeSpent.inSeconds,
      };

  /// Gegenstück zu [toJson], nur für eigene Worklogs
  factory JiraWorklog.fromJson(Map<String, dynamic> m, {required String accountId}) => JiraWorklog(
        id: m['id'] as String,
        issueKey: m['issueKey'] as String,
        authorAccountId: accountId,
        started: DateTime.parse(m['started'] as String),
        timeSpent: Duration(seconds: m['seconds'] as int),
      );
}

class JiraWorklogApi {
  JiraWorklogApi({
    required this.baseUrl,
    required this.email,
    required this.apiToken,
  });

  final String baseUrl;
  final String email;
  final String apiToken;

  String get _base => baseUrl.replaceAll(RegExp(r'/+$'), '');
  String get _auth => 'Basic ${base64Encode(utf8.encode('$email:$apiToken'))}';

  // ---- Hilfsfunktionen ----

  // ADF-Comment aus einfachem Text
  Map<String, dynamic> _adfFromText(String text) {
    final t = (text.trim().isEmpty) ? '' : text.trim();
    return {
      "type": "doc",
      "version": 1,
      "content": [
        {
          "type": "paragraph",
          "content": t.isEmpty
              ? [] // leer lassen ist ok
              : [
                  {"type": "text", "text": t}
                ]
        }
      ]
    };
  }

  // Reiner Text aus einem ADF-Kommentar
  static String _textFromAdf(dynamic node) {
    if (node is String) return node; // API v2 liefert Text statt ADF
    if (node is! Map) return '';
    if (node['type'] == 'text') return (node['text'] ?? '').toString();
    if (node['type'] == 'hardBreak') return '\n';
    final children = (node['content'] as List?) ?? const [];
    return children.map(_textFromAdf).join(node['type'] == 'doc' ? '\n' : '');
  }

  // Jira-Startzeit-Format: yyyy-MM-dd'T'HH:mm:ss.SSSZ (Offset ohne Doppelpunkt)
  String _formatJiraStarted(DateTime dt) {
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final mo = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    final h = local.hour.toString().padLeft(2, '0');
    final mi = local.minute.toString().padLeft(2, '0');
    final s = local.second.toString().padLeft(2, '0');
    final ms = local.millisecond.toString().padLeft(3, '0');

    final off = local.timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    final offH = off.inHours.abs().toString().padLeft(2, '0');
    final offM = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
    final offset = '$sign$offH$offM'; // <- genau so erwartet Jira

    return '$y-$mo-${d}T$h:$mi:$s.$ms$offset';
  }

  DateTime _parseJiraStarted(String value) {
    // Beispiel: 2025-11-13T08:00:00.000+0100 (Jira-Format) :contentReference[oaicite:0]{index=0}
    if (value.length >= 5) {
      final tail = value.substring(value.length - 5);
      if (RegExp(r'[+-]\d{4}$').hasMatch(tail)) {
        final withColon = '${value.substring(0, value.length - 5)}${tail.substring(0, 3)}:${tail.substring(3)}';
        return DateTime.parse(withColon).toLocal();
      }
    }
    // Fallback: falls Jira irgendwann mal ein „normales“ ISO 8601 mit Doppelpunkt liefert
    return DateTime.parse(value).toLocal();
  }

  // Ob Jira beim Schreiben das Abschalten der Mails annimmt
  var _canMute = true;

  /// Legt an, ändert oder löscht, ohne dass Beobachter des Tickets eine Mail
  /// bekommen. Lehnt Jira das ab, geht es wie üblich mit Mail.
  Future<({int status, String body})> _write(String method, Uri uri, {Object? body}) async {
    if (_canMute) {
      final res = await _send(method, uri.replace(queryParameters: {'notifyUsers': 'false'}), body: body);
      // Nur bei diesen Antworten wurde sicher nichts gespeichert
      if (res.status != 400 && res.status != 403) return res;
    }
    final res = await _send(method, uri, body: body);
    if (_isOk(res.status)) _canMute = false;
    return res;
  }

  /// Sendet eine Anfrage und wartet ab, falls Jira gerade zu viele bekommt.
  Future<({int status, String body})> _send(String method, Uri uri, {Object? body}) async {
    for (var attempt = 0;; attempt++) {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      final Duration? wait;
      try {
        final req = await client.openUrl(method, uri);
        req.headers
          ..set(HttpHeaders.authorizationHeader, _auth)
          ..set(HttpHeaders.acceptHeader, 'application/json');
        if (body != null) {
          req.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
          req.add(utf8.encode(jsonEncode(body)));
        }
        final resp = await req.close().timeout(const Duration(seconds: 30));
        final text = await utf8.decodeStream(resp);
        wait = retryDelay(resp.statusCode, resp.headers.value(HttpHeaders.retryAfterHeader), attempt);
        if (wait == null) return (status: resp.statusCode, body: text);
      } finally {
        client.close(force: true);
      }
      await Future<void>.delayed(wait);
    }
  }

  static bool _isOk(int status) => status >= 200 && status < 300;

  Future<JiraWorklogResponse> createWorklog({
    required String issueKeyOrId,
    required DateTime started,
    required int timeSpentSeconds,
    String comment = '',
  }) async {
    final uri = Uri.parse('$_base/rest/api/3/issue/${Uri.encodeComponent(issueKeyOrId)}/worklog');

    final body = <String, dynamic>{
      "started": _formatJiraStarted(started),
      "timeSpentSeconds": timeSpentSeconds,
      "comment": _adfFromText(comment),
    };

    try {
      final res = await _write('POST', uri, body: body);
      return JiraWorklogResponse(ok: _isOk(res.status), body: res.body.isEmpty ? null : res.body);
    } catch (e) {
      return JiraWorklogResponse(ok: false, body: '$e');
    }
  }

  Future<bool> deleteWorklog({
    required String issueKeyOrId,
    required String worklogId,
  }) async {
    final uri = Uri.parse('$_base/rest/api/3/issue/${Uri.encodeComponent(issueKeyOrId)}/worklog/${Uri.encodeComponent(worklogId)}');

    try {
      return _isOk((await _write('DELETE', uri)).status);
    } catch (_) {
      return false;
    }
  }

  /// Aktualisiert einen Worklog (Startzeit und/oder Dauer)
  Future<JiraWorklogResponse> updateWorklog({
    required String issueKeyOrId,
    required String worklogId,
    required DateTime started,
    required int timeSpentSeconds,
    String? comment,
  }) async {
    final uri = Uri.parse('$_base/rest/api/3/issue/${Uri.encodeComponent(issueKeyOrId)}/worklog/${Uri.encodeComponent(worklogId)}');

    final body = <String, dynamic>{
      "started": _formatJiraStarted(started),
      "timeSpentSeconds": timeSpentSeconds,
    };
    
    if (comment != null) {
      body["comment"] = _adfFromText(comment);
    }

    try {
      final res = await _write('PUT', uri, body: body);
      return JiraWorklogResponse(ok: _isOk(res.status), body: res.body.isEmpty ? null : res.body);
    } catch (e) {
      return JiraWorklogResponse(ok: false, body: '$e');
    }
  }

  /// Alle Worklogs eines Tickets. Ein nicht (mehr) vorhandenes Ticket ergibt eine
  /// leere Liste, jeder andere Fehler eine [JiraRequestException].
  ///
  /// Mit [from] und [to] liefert Jira nur Worklogs, die dazwischen beginnen.
  /// Auf Sammeltickets liegen sonst oft tausende von allen Kollegen.
  Future<List<JiraWorklog>> fetchWorklogsForIssue({
    required String issueKeyOrId,
    DateTime? from,
    DateTime? to,
  }) async {
    final result = <JiraWorklog>[];

    int startAt = 0;
    const maxResults = 1000;

    while (true) {
      final uri = Uri.parse(
        '$_base/rest/api/3/issue/${Uri.encodeComponent(issueKeyOrId)}/worklog'
        '?startAt=$startAt&maxResults=$maxResults'
        '${from == null ? '' : '&startedAfter=${from.millisecondsSinceEpoch - 1}'}'
        '${to == null ? '' : '&startedBefore=${to.millisecondsSinceEpoch + 1}'}',
      );

      final res = await _send('GET', uri);
      if (res.status == 404) break;
      if (!_isOk(res.status)) throw JiraRequestException('Laden der Worklogs von $issueKeyOrId', res.status);

      final json = jsonDecode(res.body) as Map;
      final worklogs = (json['worklogs'] as List?) ?? const [];
      final total = (json['total'] as num?)?.toInt() ?? worklogs.length;

      for (final wl in worklogs) {
        final m = wl as Map;

        final id = (m['id'] ?? '').toString();
        final startedRaw = (m['started'] ?? '').toString();
        final timeSpentSeconds = (m['timeSpentSeconds'] as num?)?.toInt() ?? 0;

        final author = (m['author'] as Map?) ?? const {};
        final authorAccountId = (author['accountId'] ?? '').toString();

        if (id.isEmpty || startedRaw.isEmpty || timeSpentSeconds <= 0) {
          continue;
        }

        final started = _parseJiraStarted(startedRaw);

        result.add(
          JiraWorklog(
            id: id,
            issueKey: issueKeyOrId,
            authorAccountId: authorAccountId,
            started: started,
            timeSpent: Duration(seconds: timeSpentSeconds),
            comment: _textFromAdf(m['comment']).trim(),
          ),
        );
      }

      if (worklogs.isEmpty || startAt + worklogs.length >= total) {
        break; // fertig paginiert
      }

      startAt += worklogs.length;
    }

    return result;
  }
}
