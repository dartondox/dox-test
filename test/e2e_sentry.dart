import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'e2e_test.dart' show Api;

/// dox_sentry in a real app, on the database of the main run: two server
/// processes with 3 isolates each (bin/e2e_permission.dart with
/// SENTRY_DSN set), with `CoreFlags.isolateGroups` off and on, a real queue
/// worker (bin/queue.dart), and a fake Sentry ingest in this process: an
/// HTTP server that takes the envelopes at `/api/1/envelope/`. Only the
/// shutdown sends the logs (the SDK batches them), so SIGTERM and the end
/// of the worker must bring every item. e2e_test.dart calls it. The
/// Sentry of the real project is never used: the DSN points to 127.0.0.1.
void sentryTests(Api api) {
  for (bool groups in <bool>[false, true]) {
    _sentryGroup(groups);
  }
}

/// one item of an envelope: its type and its JSON payload
class SentryItem {
  SentryItem(this.type, this.json);

  final String type;
  final Map<String, dynamic> json;

  /// the trace ID of an event or a transaction
  String? get traceId =>
      (((json['contexts'] as Map<String, dynamic>?)?['trace']
              as Map<String, dynamic>?)?['trace_id'])
          as String?;
}

/// A fake Sentry ingest: takes `POST /api/1/envelope/`, checks the key of
/// the DSN, decodes the gzip body and the items.
class FakeSentry {
  late HttpServer server;
  final List<SentryItem> items = <SentryItem>[];
  final List<String> bad = <String>[];
  final StringBuffer raw = StringBuffer();

  String get dsn => 'http://publickey@127.0.0.1:${server.port}/1';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> _handle(HttpRequest req) async {
    List<int> body = <int>[
      for (List<int> chunk in await req.toList()) ...chunk,
    ];
    try {
      if (req.method != 'POST' || req.uri.path != '/api/1/envelope/') {
        bad.add('${req.method} ${req.uri}');
      } else if (!'${req.headers.value('x-sentry-auth')}'.contains(
        'sentry_key=publickey',
      )) {
        bad.add('auth: ${req.headers.value('x-sentry-auth')}');
      } else {
        if (req.headers.value('content-encoding') == 'gzip') {
          body = gzip.decode(body);
        }
        _decode(body);
      }
    } on Object catch (e) {
      bad.add('decode: $e');
    }
    req.response.headers.contentType = ContentType.json;
    req.response.write('{"id":"00000000000000000000000000000000"}');
    await req.response.close();
  }

  /// header line, then pairs of item header line and payload
  void _decode(List<int> bytes) {
    int pos = bytes.indexOf(10);
    if (pos < 0) pos = bytes.length;
    int at = pos + 1;
    while (at < bytes.length) {
      int end = bytes.indexOf(10, at);
      if (end < 0) end = bytes.length;
      Map<String, dynamic> head = jsonDecode(
        utf8.decode(bytes.sublist(at, end)),
      ) as Map<String, dynamic>;
      at = end + 1;
      int? length = head['length'] as int?;
      int stop = length != null ? at + length : bytes.indexOf(10, at);
      if (stop < 0) stop = bytes.length;
      String text = utf8.decode(bytes.sublist(at, stop));
      at = stop + 1;
      raw.writeln('${head['type']} $text');
      items.add(
        SentryItem('${head['type']}', jsonDecode(text) as Map<String, dynamic>),
      );
    }
  }

  List<SentryItem> ofType(String type) => <SentryItem>[
    for (SentryItem i in items)
      if (i.type == type) i,
  ];

  /// the log records of all `log` items
  List<Map<String, dynamic>> logs() => <Map<String, dynamic>>[
    for (SentryItem i in ofType('log'))
      for (dynamic r in i.json['items'] as List<dynamic>)
        r as Map<String, dynamic>,
  ];

  Future<void> stop() => server.close(force: true);
}

Map<String, String> _sentryEnv(String dsn) => <String, String>{
  'SENTRY_DSN': dsn,
  'SENTRY_TRACES_SAMPLE_RATE': '1',
  'SENTRY_ENVIRONMENT': 'e2e',
  'SENTRY_RELEASE': 'dox-test@e2e',
};

/// one app server process with dox_sentry on
class _SentryApp {
  _SentryApp(this.groups, this.dsn);

  final bool groups;
  final String dsn;
  int port = 0;
  Process? server;
  final StringBuffer log = StringBuffer();

  String get base => 'http://127.0.0.1:$port';

  Future<void> start() async {
    ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
    port = free.port;
    await free.close();
    Process proc = await Process.start(
      'dart',
      <String>['run', 'bin/e2e_permission.dart'],
      environment: <String, String>{
        'APP_PORT': '$port',
        'APP_URL': base,
        'APP_TOTAL_ISOLATE': '3',
        'APP_ISOLATE_GROUPS': '$groups',
        ..._sentryEnv(dsn),
      },
    );
    server = proc;
    proc.stdout.transform(utf8.decoder).listen(log.write);
    proc.stderr.transform(utf8.decoder).listen(log.write);
    bool up = false;
    for (int i = 0; i < 2400 && !up; i++) {
      try {
        up = (await http.get(Uri.parse('$base/ping'))).statusCode == 200;
      } on Exception {
        await Future<void>.delayed(Duration(milliseconds: 100));
      }
    }
    expect(up, true, reason: '$log');
    for (int i = 0; i < 1200 && !'$log'.contains('Server started'); i++) {
      await Future<void>.delayed(Duration(milliseconds: 100));
    }
    expect('$log', contains('Server started'), reason: 'not all isolates up');
    expect('$log', isNot(contains('isolateGroups is on, but')));
  }

  /// SIGTERM, then wait for the end
  Future<void> stop() async {
    Process? p = server;
    if (p == null) return;
    server = null;
    p.kill();
    await p.exitCode.timeout(
      Duration(seconds: 30),
      onTimeout: () {
        p.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }

  Future<http.Response> get(String path, [Map<String, String>? headers]) =>
      http.get(Uri.parse('$base$path'), headers: headers);
}

/// the spans of a transaction item
List<Map<String, dynamic>> _spans(SentryItem t) => <Map<String, dynamic>>[
  for (dynamic s in t.json['spans'] as List<dynamic>? ?? <dynamic>[])
    s as Map<String, dynamic>,
];

/// the `trace` context of an event or a transaction
Map<String, dynamic> _traceOf(SentryItem t) =>
    (t.json['contexts'] as Map<String, dynamic>)['trace']
        as Map<String, dynamic>;

/// the value of a log attribute
Object? _attr(Map<String, dynamic> log, String key) =>
    ((log['attributes'] as Map<String, dynamic>)[key]
        as Map<String, dynamic>?)?['value'];

void _sentryGroup(bool groups) {
  FakeSentry sentry = FakeSentry();
  late _SentryApp a;
  late _SentryApp b;
  late HttpServer target;
  String run = 's${groups ? 'g' : 'n'}${DateTime.now().microsecondsSinceEpoch}';
  // what the ingest had when the worker ended, before SIGTERM
  List<Map<String, dynamic>> logsAfterWorker = <Map<String, dynamic>>[];

  /// the transactions of this run: the ones of the routes of the test
  List<SentryItem> txs(String name) => <SentryItem>[
    for (SentryItem i in sentry.ofType('transaction'))
      if (i.json['transaction'] == name &&
          '${(i.json['request'] as Map<String, dynamic>?)?['query_string']}'
              .contains(run))
        i,
  ];

  SentryItem tx(String name) {
    List<SentryItem> found = txs(name);
    expect(found, hasLength(1), reason: 'transactions $name: $found');
    return found.single;
  }

  group(
    'sentry, isolateGroups $groups |',
    timeout: Timeout(Duration(minutes: 6)),
    () {
      setUpAll(() async {
        await sentry.start();
        // the outgoing call of /sentry/work goes here: no app, no span
        target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        target.listen((HttpRequest req) => req.response.close());
        a = _SentryApp(groups, sentry.dsn);
        b = _SentryApp(groups, sentry.dsn);
        await Future.wait(<Future<void>>[a.start(), b.start()]);

        // 1: an error in a controller, with secrets in the request
        http.Response boom = await http.post(
          Uri.parse('${a.base}/sentry/boom/42?run=$run&token=supersecret-$run'),
          headers: <String, String>{
            'Content-Type': 'application/json',
            'Authorization': 'Bearer sentry-bearer-$run',
            'Cookie': 'session=sentry-cookie-$run',
          },
          body: jsonEncode(<String, String>{'password': 'sentry-body-$run'}),
        );
        expect(boom.statusCode, 500, reason: boom.body);
        // 2: log lines
        expect((await a.get('/sentry/log?run=$run')).statusCode, 200);
        // 3: queries, cache, Redis and an outgoing call
        http.Response work = await a.get(
          '/sentry/work?run=$run&target=http://127.0.0.1:${target.port}/x',
        );
        expect(work.statusCode, 200, reason: work.body);
        // 4: instance A calls instance B
        http.Response call = await a.get(
          '/sentry/call?run=$run'
          '&url=${Uri.encodeComponent('${b.base}/sentry/leaf?run=$run')}',
        );
        expect(call.body, 'called 200 leaf');
        // 5: a 404 of a controller, and a path with no route
        expect((await a.get('/sentry/missing?run=$run')).statusCode, 404);
        expect((await a.get('/sentry/nope-$run?run=$run')).statusCode, 404);
        // 6: a job on the `sentry` queue, run by a real worker process
        expect((await a.get('/sentry/dispatch?run=$run')).statusCode, 200);
        ProcessResult worker = await Process.run('dart', <String>[
          'run',
          'bin/queue.dart',
          'work',
          '--queue=sentry',
          '--stop-when-empty',
        ], environment: _sentryEnv(sentry.dsn)).timeout(Duration(minutes: 3));
        expect(worker.exitCode, 0, reason: '${worker.stdout}${worker.stderr}');
        // the worker ended: it sent what waited
        logsAfterWorker = sentry.logs();
        // 7: SIGTERM: everything that waits is sent before the process ends
        await Future.wait(<Future<void>>[a.stop(), b.stop()]);
      });

      tearDownAll(() async {
        await a.stop();
        await b.stop();
        await target.close(force: true);
        await sentry.stop();
      });

      test('the ingest got only well formed envelopes of the DSN', () {
        expect(sentry.bad, isEmpty);
        expect(sentry.items, isNotEmpty);
      });

      test('the error is one event with the exception and the route', () {
        List<SentryItem> events = sentry.ofType('event');
        // no other event: the 404, the logs and the Dox error line make none
        expect(
          events,
          hasLength(1),
          reason: '${events.map((SentryItem e) => e.json)}',
        );
        Map<String, dynamic> event = events.single.json;
        Map<String, dynamic> exception =
            ((event['exception'] as Map<String, dynamic>)['values']
                        as List<dynamic>)
                    .single
                as Map<String, dynamic>;
        expect(exception['type'], 'StateError');
        expect(exception['value'], contains('sentry-boom-$run'));
        expect(event['transaction'], 'POST /sentry/boom/{id}');
        expect(event['environment'], 'e2e');
        expect(event['release'], 'dox-test@e2e');
        // the request: method and URL, the query with the secret hidden;
        // no body, cookie, header or session
        Map<String, dynamic> request = event['request'] as Map<String, dynamic>;
        expect(request['method'], 'POST');
        expect(request['url'], endsWith('/sentry/boom/42'));
        expect(request['query_string'], contains('token=REDACTED'));
        expect(
          request.keys,
          everyElement(isIn(<String>['method', 'url', 'query_string'])),
        );
        // the trace of its transaction
        SentryItem boomTx = tx('POST /sentry/boom/{id}');
        expect(
          _traceOf(events.single)['trace_id'],
          _traceOf(boomTx)['trace_id'],
        );
        expect(_traceOf(events.single)['span_id'], _traceOf(boomTx)['span_id']);
        expect(_traceOf(boomTx)['status'], 'internal_error');
        expect(
          (boomTx.json['extra']
              as Map<String, dynamic>)['http.response.status_code'],
          500,
        );
      });

      test('the query before the error is a span of the transaction', () {
        SentryItem boomTx = tx('POST /sentry/boom/{id}');
        List<Map<String, dynamic>> spans = _spans(boomTx);
        expect(spans, hasLength(1));
        expect(spans.single['op'], 'db.sql.query');
        expect(spans.single['description'], contains('"users"'));
        expect(spans.single['parent_span_id'], _traceOf(boomTx)['span_id']);
      });

      test('a request is one transaction with a span for each source', () {
        SentryItem work = tx('GET /sentry/work');
        Map<String, dynamic> trace = _traceOf(work);
        expect(trace['op'], 'http.server');
        expect(trace['status'], 'ok');
        expect(
          (work.json['extra']
              as Map<String, dynamic>)['http.response.status_code'],
          200,
        );
        expect(
          (work.json['transaction_info'] as Map<String, dynamic>)['source'],
          'route',
        );
        List<Map<String, dynamic>> spans = _spans(work);
        expect(
          spans.map((Map<String, dynamic> s) => s['op']),
          unorderedEquals(<String>[
            'db.sql.query',
            'db.sql.query',
            'db.redis',
            'cache.put',
            'http.client',
          ]),
        );
        expect(
          spans.map((Map<String, dynamic> s) => s['parent_span_id']),
          everyElement(trace['span_id']),
        );
        expect(
          spans.map((Map<String, dynamic> s) => s['trace_id']),
          everyElement(trace['trace_id']),
        );
        expect(
          spans.map((Map<String, dynamic> s) => s['status']),
          everyElement('ok'),
        );
        Map<String, dynamic> out = spans.singleWhere(
          (Map<String, dynamic> s) => s['op'] == 'http.client',
        );
        expect(out['description'], 'GET http://127.0.0.1:${target.port}/x');
        expect(
          spans
              .where((Map<String, dynamic> s) => s['op'] == 'db.sql.query')
              .map((Map<String, dynamic> s) => s['description']),
          unorderedEquals(<Matcher>[contains('"users"'), contains('"posts"')]),
        );
      });

      test('a call to the second app: one trace over both', () {
        SentryItem call = tx('GET /sentry/call');
        SentryItem leaf = tx('GET /sentry/leaf');
        List<Map<String, dynamic>> callSpans = _spans(call);
        expect(callSpans, hasLength(1));
        expect(callSpans.single['op'], 'http.client');
        expect(_traceOf(leaf)['trace_id'], _traceOf(call)['trace_id']);
        // B's transaction is a child of the outgoing call span of A
        expect(_traceOf(leaf)['parent_span_id'], callSpans.single['span_id']);
        List<Map<String, dynamic>> leafSpans = _spans(leaf);
        expect(leafSpans, hasLength(1));
        expect(leafSpans.single['description'], contains('"tags"'));
      });

      test('a job of a real worker is a transaction with its queries', () {
        List<SentryItem> jobs = <SentryItem>[
          for (SentryItem i in sentry.ofType('transaction'))
            if (i.json['transaction'] == 'RecordStep' &&
                _spans(i).any(
                  (Map<String, dynamic> s) =>
                      '${s['description']}'.contains('"tags"'),
                ))
              i,
        ];
        expect(jobs, hasLength(1));
        SentryItem job = jobs.single;
        Map<String, dynamic> extra = job.json['extra'] as Map<String, dynamic>;
        expect(extra['messaging.destination.name'], 'sentry');
        expect(extra['dox.job.attempt'], 1);
        expect(_traceOf(job)['status'], 'ok');
        List<Map<String, dynamic>> spans = _spans(job);
        expect(
          spans.map((Map<String, dynamic> s) => s['op']),
          everyElement('db.sql.query'),
        );
        expect(
          spans.map((Map<String, dynamic> s) => s['parent_span_id']),
          everyElement(_traceOf(job)['span_id']),
        );
        expect(
          spans.map((Map<String, dynamic> s) => s['trace_id']),
          everyElement(_traceOf(job)['trace_id']),
        );
        // its own trace, not the one of the dispatch request
        expect(
          _traceOf(job)['trace_id'],
          isNot(_traceOf(tx('GET /sentry/dispatch'))['trace_id']),
        );
      });

      test('a 404 of a controller is a transaction, and no event', () {
        SentryItem missing = tx('GET /sentry/missing');
        expect(_traceOf(missing)['status'], 'not_found');
        expect(
          (missing.json['extra']
              as Map<String, dynamic>)['http.response.status_code'],
          404,
        );
      });

      test('a path with no route is a transaction with the status 404', () {
        List<SentryItem> found = <SentryItem>[
          for (SentryItem i in sentry.ofType('transaction'))
            if ('${(i.json['request'] as Map<String, dynamic>?)?['url']}'
                .endsWith('/sentry/nope-$run'))
              i,
        ];
        expect(found, hasLength(1), reason: 'no transaction for the 404');
        expect(_traceOf(found.single)['status'], 'not_found');
        expect(
          (found.single.json['extra']
              as Map<String, dynamic>)['http.response.status_code'],
          404,
        );
      });

      test('log lines arrive with the trace of their request', () {
        SentryItem logTx = tx('GET /sentry/log');
        List<Map<String, dynamic>> mine = <Map<String, dynamic>>[
          for (Map<String, dynamic> l in sentry.logs())
            if ('${l['body']}'.endsWith(run)) l,
        ];
        expect(
          mine.map((Map<String, dynamic> l) => l['body']),
          unorderedEquals(<String>['sentry-log-$run', 'sentry-warn-$run']),
        );
        expect(
          mine.map((Map<String, dynamic> l) => l['trace_id']),
          everyElement(_traceOf(logTx)['trace_id']),
        );
        expect(
          mine.map((Map<String, dynamic> l) => l['span_id']),
          everyElement(_traceOf(logTx)['span_id']),
        );
        Map<String, dynamic> info = mine.singleWhere(
          (Map<String, dynamic> l) => l['body'] == 'sentry-log-$run',
        );
        Map<String, dynamic> warn = mine.singleWhere(
          (Map<String, dynamic> l) => l['body'] == 'sentry-warn-$run',
        );
        expect(info['level'], 'info');
        expect(warn['level'], 'warn');
        expect(_attr(info, 'dox.tag'), 'app');
      });

      test('the error line of Dox is not a second report of the error', () {
        expect(
          sentry.logs().where(
            (Map<String, dynamic> l) => _attr(l, 'dox.tag') == 'error',
          ),
          isEmpty,
        );
        expect(
          sentry.logs().where(
            (Map<String, dynamic> l) => '${l['body']}'.contains('sentry-boom'),
          ),
          isEmpty,
        );
        // Dox did write the line: it is in the output of the app
        expect(a.log.toString(), contains('sentry-boom-$run'));
      });

      test('the worker sent its logs when it ended, the apps at SIGTERM', () {
        expect(
          logsAfterWorker.map((Map<String, dynamic> l) => l['body']),
          containsAll(<Matcher>[
            startsWith('running RecordStep'),
            startsWith('done RecordStep'),
            equals('worker stopped'),
          ]),
        );
        // the last line of each app is in the ingest: the process ended
        // after it had sent everything
        List<Object?> stops = <Object?>[
          for (Map<String, dynamic> l in sentry.logs())
            if ('${l['body']}'.startsWith('SIGTERM')) l['body'],
        ];
        expect(stops, hasLength(2), reason: '${a.log}\n${b.log}');
      });

      test('no SQL value, cookie, header, body or secret value anywhere', () {
        String text = sentry.raw.toString();
        for (String secret in <String>[
          'sentry-$run@x.com',
          '424242',
          'supersecret-$run',
          'sentry-bearer-$run',
          'sentry-cookie-$run',
          'sentry-body-$run',
          'secret-$run',
          'data-$run',
        ]) {
          expect(text, isNot(contains(secret)));
        }
      });
    },
  );
}
