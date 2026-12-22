import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_http_client/functions.dart' as http;
import 'package:test/test.dart';

import 'db_names.dart';
import 'e2e_test.dart' show Api;

/// dox_otel in a real app, on the database of the main run: two server
/// processes with 3 isolates each (bin/e2e_permission.dart with
/// OTEL_ENABLED=true), with `CoreFlags.isolateGroups` off and on, a real
/// queue worker (bin/queue.dart), and an OpenTelemetry Collector in
/// Docker that writes what it gets to a file. The export interval is 10
/// minutes, so every span comes with a shutdown (the worker ends, then
/// SIGTERM). e2e_test.dart calls it. Without Docker the group is
/// skipped.
void otelTests(Api api) {
  for (String protocol in <String>['http/protobuf', 'http/json']) {
    for (bool groups in <bool>[false, true]) {
      _otelGroup(groups, protocol);
    }
  }
}

/// An OpenTelemetry Collector in Docker: OTLP/HTTP in, a JSON file out.
class OtelCollector {
  final String name =
      'dox-otel-e2e-$pid-${DateTime.now().microsecondsSinceEpoch}';
  late Directory dir;
  late int port;

  String get endpoint => 'http://127.0.0.1:$port';

  static const String image = 'otel/opentelemetry-collector-contrib:latest';

  static const String config = '''
receivers:
  otlp:
    protocols:
      http:
        endpoint: 0.0.0.0:4318
exporters:
  file:
    path: /out/traces.json
    flush_interval: 100ms
service:
  pipelines:
    traces:
      receivers: [otlp]
      exporters: [file]
''';

  static Future<bool> dockerAvailable() async {
    try {
      ProcessResult r = await Process.run('docker', <String>['info']);
      return r.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  Future<void> start() async {
    dir = await Directory.systemTemp.createTemp('dox-otel-e2e-');
    Directory out = Directory('${dir.path}/out')..createSync();
    // the collector runs as another user
    await Process.run('chmod', <String>['777', out.path]);
    File('${dir.path}/config.yaml').writeAsStringSync(config);
    ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
    port = free.port;
    await free.close();
    ProcessResult run = await Process.run('docker', <String>[
      'run',
      '-d',
      '--name',
      name,
      '-p',
      '127.0.0.1:$port:4318',
      '-v',
      '${out.path}:/out',
      '-v',
      '${dir.path}/config.yaml:/etc/otelcol-contrib/config.yaml',
      image,
    ]);
    expect(run.exitCode, 0, reason: '${run.stderr}');
    for (int i = 0; i < 300; i++) {
      try {
        http.DoxHttpClientResponse r = await http.post(
          Uri.parse('$endpoint/v1/traces'),
          headers: <String, String>{'content-type': 'application/json'},
          body: '{}',
        );
        if (r.statusCode == 200) return;
      } on Exception {
        // not up yet
      }
      await Future<void>.delayed(Duration(milliseconds: 100));
    }
    fail('the collector did not start: ${await logs()}');
  }

  Future<String> logs() async =>
      '${(await Process.run('docker', <String>['logs', name])).stderr}';

  /// every span the collector wrote, with `service.name` of its resource
  List<Map<String, dynamic>> spans() {
    File file = File('${dir.path}/out/traces.json');
    if (!file.existsSync()) return <Map<String, dynamic>>[];
    List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
    List<String> lines = file.readAsLinesSync();
    for (int i = 0; i < lines.length; i++) {
      String line = lines[i];
      if (line.trim().isEmpty) continue;
      Map<String, dynamic> body;
      try {
        body = jsonDecode(line) as Map<String, dynamic>;
      } on FormatException {
        // the collector may be in the middle of the last line: read it
        // on the next call
        if (i == lines.length - 1) continue;
        rethrow;
      }
      for (dynamic rs in body['resourceSpans'] as List<dynamic>) {
        for (dynamic ss in rs['scopeSpans'] as List<dynamic>) {
          for (dynamic s in ss['spans'] as List<dynamic>) {
            out.add(s as Map<String, dynamic>);
          }
        }
      }
    }
    return out;
  }

  /// the raw text the collector wrote
  String text() {
    File file = File('${dir.path}/out/traces.json');
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  /// waits until [count] spans are written, at most [limit]
  Future<List<Map<String, dynamic>>> waitFor(
    bool Function(List<Map<String, dynamic>> spans) done, {
    Duration limit = const Duration(seconds: 20),
  }) async {
    Stopwatch watch = Stopwatch()..start();
    List<Map<String, dynamic>> got = spans();
    while (!done(got) && watch.elapsed < limit) {
      await Future<void>.delayed(Duration(milliseconds: 200));
      got = spans();
    }
    return got;
  }

  Future<void> stop() async {
    await Process.run('docker', <String>['rm', '-f', name]);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

/// one app server process with dox_otel on
class _OtelApp {
  _OtelApp(this.groups, this.endpoint, this.protocol);

  final bool groups;
  final String endpoint;
  final String protocol;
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
        ..._otelEnv(endpoint, protocol),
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

  Future<http.DoxHttpClientResponse> get(
    String path, [
    Map<String, String>? headers,
  ]) => http.get(Uri.parse('$base$path'), headers: headers);
}

Map<String, String> _otelEnv(String endpoint, String protocol) =>
    <String, String>{
      'OTEL_ENABLED': 'true',
      'OTEL_EXPORTER_OTLP_PROTOCOL': protocol,
      'OTEL_EXPORTER_OTLP_ENDPOINT': endpoint,
      // only a shutdown sends: the worker end and SIGTERM
      'OTEL_EXPORT_MS': '600000',
    };

/// the attributes of a span as key to plain value
Map<String, dynamic> _attrs(Map<String, dynamic> span) => <String, dynamic>{
  for (dynamic a in span['attributes'] as List<dynamic>? ?? <dynamic>[])
    a['key'] as String: (a['value'] as Map<String, dynamic>).values.single,
};

void _otelGroup(bool groups, String protocol) {
  OtelCollector collector = OtelCollector();
  late _OtelApp a;
  late _OtelApp b;
  late HttpServer target;
  String run = 'o${groups ? 'g' : 'n'}${DateTime.now().microsecondsSinceEpoch}';
  bool docker = true;

  group('otel, $protocol, isolateGroups $groups |', () {
    setUpAll(() async {
      docker = await OtelCollector.dockerAvailable();
      if (!docker) return;
      await collector.start();
      // the outgoing call of /otel/work goes here: no app, no span
      target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      target.listen((HttpRequest req) => req.response.close());
      a = _OtelApp(groups, collector.endpoint, protocol);
      b = _OtelApp(groups, collector.endpoint, protocol);
      await Future.wait(<Future<void>>[a.start(), b.start()]);
    });

    tearDownAll(() async {
      if (!docker) return;
      await a.stop();
      await b.stop();
      await target.close(force: true);
      await collector.stop();
    });

    test('requests, a job by a worker, then SIGTERM: the collector gets '
        'every trace', () async {
      if (!docker) {
        markTestSkipped('no Docker');
        return;
      }
      // 2: two queries and one outgoing call, with secrets in the request
      http.DoxHttpClientResponse work = await a.get(
        '/otel/work?run=$run&token=supersecret-$run&page=1'
        '&target=http://127.0.0.1:${target.port}/x',
        <String, String>{
          'Authorization': 'Bearer otel-bearer-$run',
          'Cookie': 'session=otel-cookie-$run',
        },
      );
      expect(work.statusCode, 200, reason: work.body);
      // 3: instance A calls instance B
      http.DoxHttpClientResponse call = await a.get(
        '/otel/call?run=$run&url=${Uri.encodeComponent('${b.base}/otel/leaf')}',
      );
      expect(call.body, 'called 200 leaf');
      // the other sources of the app: Redis and mail, a view, Inertia
      expect((await a.get('/otel/sources?run=$run')).statusCode, 200);
      expect((await a.get('/views/')).statusCode, 200);
      // an Inertia visit gets JSON: no built page assets needed
      http.DoxHttpClientResponse inertia = await a.get(
        '/inertia/',
        <String, String>{'X-Inertia': 'true'},
      );
      expect(inertia.statusCode, anyOf(200, 409), reason: inertia.body);
      // 4: a job on the `otel` queue, run by a real worker process
      expect((await a.get('/otel/dispatch?run=$run')).statusCode, 200);
      // the interval is 10 minutes: nothing came yet
      expect(collector.spans(), isEmpty);
      ProcessResult worker = await Process.run(
        'dart',
        <String>[
          'run',
          'bin/queue.dart',
          'work',
          '--queue=otel',
          '--stop-when-empty',
        ],
        environment: _otelEnv(collector.endpoint, protocol),
      ).timeout(Duration(minutes: 3));
      expect(worker.exitCode, 0, reason: '${worker.stdout}${worker.stderr}');
      // the worker sent its spans when it stopped
      List<Map<String, dynamic>> spans = await collector.waitFor(
        (List<Map<String, dynamic>> s) =>
            s.any((Map<String, dynamic> x) => x['kind'] == 5),
      );
      Map<String, dynamic> job = spans.singleWhere(
        (Map<String, dynamic> s) => s['kind'] == 5,
        orElse: () => fail('no job span: ${worker.stdout}${worker.stderr}'),
      );
      expect(job['name'], 'process otel');
      expect(_attrs(job)['messaging.destination.name'], 'otel');
      expect(_attrs(job)['dox.job.name'], 'RecordStep');
      List<Map<String, dynamic>> jobQueries = <Map<String, dynamic>>[
        for (Map<String, dynamic> s in spans)
          if (s['parentSpanId'] == job['spanId'] && s['kind'] == 3) s,
      ];
      expect(jobQueries, isNotEmpty);
      expect(
        jobQueries.map((Map<String, dynamic> s) => _attrs(s)['db.system.name']),
        everyElement(DbNames.otelSystem),
      );
      expect(
        jobQueries.map((Map<String, dynamic> s) => s['traceId']),
        everyElement(job['traceId']),
      );

      // 5: SIGTERM, then the last spans of both apps arrive
      await Future.wait(<Future<void>>[a.stop(), b.stop()]);
      // wait for the SERVER span of every route that is read below, of
      // both apps: the collector may still be writing the last export
      // when the apps end
      bool hasServer(List<Map<String, dynamic>> s, String path) => s.any(
        (Map<String, dynamic> x) =>
            x['kind'] == 2 && _attrs(x)['url.path'] == path,
      );
      const List<String> routes = <String>[
        '/otel/work',
        '/otel/call',
        '/otel/leaf',
        '/otel/sources',
        '/views/',
        '/inertia/',
      ];
      spans = await collector.waitFor(
        (List<Map<String, dynamic>> s) =>
            routes.every((String path) => hasServer(s, path)),
      );
      expect(
        <String, bool>{
          for (String path in routes) path: hasServer(spans, path),
        },
        isNot(containsValue(false)),
        reason:
            'a SERVER span did not arrive after SIGTERM\n'
            'app a log:\n${a.log}\napp b log:\n${b.log}',
      );
      List<Map<String, dynamic>> servers(String path) => <Map<String, dynamic>>[
        for (Map<String, dynamic> s in spans)
          if (s['kind'] == 2 && _attrs(s)['url.path'] == path) s,
      ];
      List<Map<String, dynamic>> childrenOf(Map<String, dynamic> parent) =>
          <Map<String, dynamic>>[
            for (Map<String, dynamic> s in spans)
              if (s['parentSpanId'] == parent['spanId']) s,
          ];

      // 2: one trace, one SERVER span and three CLIENT spans below it
      Map<String, dynamic> workSpan = servers('/otel/work').single;
      List<Map<String, dynamic>> workTrace = <Map<String, dynamic>>[
        for (Map<String, dynamic> s in spans)
          if (s['traceId'] == workSpan['traceId']) s,
      ];
      expect(workTrace, hasLength(4), reason: '$workTrace');
      List<Map<String, dynamic>> workKids = childrenOf(workSpan);
      expect(workKids, hasLength(3));
      expect(
        workKids.map((Map<String, dynamic> s) => s['kind']),
        everyElement(3),
      );
      expect(
        workKids
            .where(
              (Map<String, dynamic> s) =>
                  _attrs(s)['db.system.name'] == DbNames.otelSystem,
            )
            .map((Map<String, dynamic> s) => s['name']),
        unorderedEquals(<String>['SELECT users', 'SELECT posts']),
      );
      Map<String, dynamic> out = workKids.singleWhere(
        (Map<String, dynamic> s) => _attrs(s)['http.request.method'] == 'GET',
      );
      expect(_attrs(out)['url.full'], 'http://127.0.0.1:${target.port}/x');

      // 3: A and B share one trace; B's SERVER span is a child of A's
      // CLIENT span
      Map<String, dynamic> callSpan = servers('/otel/call').single;
      Map<String, dynamic> callOut = childrenOf(callSpan)
          .singleWhere((Map<String, dynamic> s) => s['kind'] == 3);
      Map<String, dynamic> leaf = servers('/otel/leaf').single;
      expect(leaf['traceId'], callSpan['traceId']);
      expect(leaf['parentSpanId'], callOut['spanId']);
      expect(
        childrenOf(leaf).map((Map<String, dynamic> s) => s['name']),
        <String>['SELECT tags'],
      );

      // the other sources
      Map<String, dynamic> sources = servers('/otel/sources').single;
      List<Map<String, dynamic>> srcKids = childrenOf(sources);
      expect(
        srcKids.where(
          (Map<String, dynamic> s) => _attrs(s)['db.system.name'] == 'redis',
        ),
        isNotEmpty,
        reason: '$srcKids',
      );
      expect(
        srcKids.map((Map<String, dynamic> s) => s['name']),
        containsAll(<String>['cache set', 'mail send']),
      );
      expect(childrenOf(servers('/views/').single), isNotEmpty);
      expect(
        childrenOf(servers('/inertia/').single)
            .where((Map<String, dynamic> s) => s['kind'] == 1),
        isNotEmpty,
      );

      // the log line of /otel/work links to its SERVER span
      Map<String, dynamic> logLine(String message) {
        for (String l in '${a.log}'.split('\n')) {
          if (!l.startsWith('{')) continue;
          Map<String, dynamic> j = jsonDecode(l) as Map<String, dynamic>;
          if (j['message'] == message) return j;
        }
        return fail('no log line "$message" in:\n${a.log}');
      }

      Map<String, dynamic> workLog = logLine('otel work $run');
      expect(workLog['trace_id'], workSpan['traceId']);
      expect(workLog['span_id'], workSpan['spanId']);
      String low(String hex) =>
          BigInt.parse(hex.substring(hex.length - 16), radix: 16).toString();
      expect(workLog['dd'], <String, dynamic>{
        'trace_id': low(workSpan['traceId'] as String),
        'span_id': low(workSpan['spanId'] as String),
      });
      // a line outside a request has no trace fields
      Map<String, dynamic> started = <String, dynamic>{
        for (String l in '${a.log}'.split('\n'))
          if (l.startsWith('{') && l.contains('Server started'))
            ...jsonDecode(l) as Map<String, dynamic>,
      };
      expect(started, isNotEmpty, reason: '${a.log}');
      expect(started.containsKey('trace_id'), isFalse);
      expect(started.containsKey('dd'), isFalse);

      // 6: no SQL value, cookie, Authorization or secret query value
      String text = collector.text();
      for (String secret in <String>[
        'otel-$run@x.com',
        '424242',
        'supersecret-$run',
        'otel-bearer-$run',
        'otel-cookie-$run',
        'secret-$run',
      ]) {
        expect(text, isNot(contains(secret)));
      }
      expect(_attrs(workSpan)['url.query'], contains('token=REDACTED'));
      // ignore: avoid_print
      print(
        'otel, $protocol, isolateGroups $groups: ${spans.length} spans; by kind '
        '${<int, int>{for (int k = 1; k <= 5; k++) k: spans.where((Map<String, dynamic> s) => s['kind'] == k).length}}',
      );
    }, timeout: const Timeout(Duration(minutes: 6)));
  });
}
