import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_orm/dox_orm.dart' show QueryBuilder;
import 'package:dox_http_client/functions.dart' as http;
import 'package:ioredis/ioredis.dart';
import 'package:test/test.dart';

import 'db_names.dart';
import 'e2e_310_core.dart' show PortApi;
import 'e2e_test.dart' show Api;

/// dox_telescope in a real app: a server with 3 isolates
/// (bin/e2e_permission.dart, with TELESCOPE_ENABLED=true), with
/// `CoreFlags.isolateGroups` off and on. Each isolate records on its
/// own and writes to the `telescope_entries` table of the app database.
/// The test reads the table and the dashboard at /telescope.
/// e2e_test.dart calls it.
void telescopeTests(Api api) {
  for (bool groups in <bool>[false, true]) {
    _telescopeGroup(groups);
  }
  _productionLike();
  _errorBatches();
}

/// A server whose batch filter keeps only the batches with an error.
void _errorBatches() {
  _TelescopeApp app = _TelescopeApp(
    false,
    // one isolate: the slow and the fast request share one recorder
    env: <String, String>{
      'TELESCOPE_ERROR_BATCHES': 'true',
      'APP_TOTAL_ISOLATE': '1',
    },
  );
  String run = 'b${DateTime.now().microsecondsSinceEpoch}';

  group('telescope, batch filter |', () {
    setUpAll(app.start);
    tearDownAll(app.stop);

    test('a slow failing request keeps its query, also when a fast one '
        'ends first', () async {
      String since = await _lastSequence();
      Future<http.DoxHttpClientResponse> slow = app.get(
        '/tel/slow-fail?run=$run-slow',
      );
      await Future<void>.delayed(Duration(milliseconds: 50));
      expect((await app.get('/tel/boom?run=$run-fast')).statusCode, 500);
      expect((await app.get('/ping')).statusCode, 200);
      expect((await slow).statusCode, 500);
      List<Map<String, dynamic>> req = await _entries(
        'requests',
        'run=$run-slow',
      );
      expect(req, hasLength(1));
      List<Map<String, dynamic>> queries = await _batch(
        '${req.single['batch_id']}',
        'queries',
      );
      expect(
        queries.map((Map<String, dynamic> q) => _content(q)['sql']),
        contains(contains(DbNames.quoted('users'))),
      );
      expect(await _entries('requests', 'run=$run-fast'), hasLength(1));
      // the batch with no error is dropped
      await Future<void>.delayed(Duration(milliseconds: 2500));
      List<Map<String, dynamic>> pings =
          await QueryBuilder.table('telescope_entries')
              .where('sequence', '>', since)
              .where('content', 'like', '%"uri":"/ping"%')
              .get();
      expect(pings, isEmpty);
    });
  });
}

/// A server with the filter of production (only problems) and a flush
/// interval of 10 minutes: only the shutdown writes the entries.
void _productionLike() {
  _TelescopeApp app = _TelescopeApp(
    false,
    env: <String, String>{
      'TELESCOPE_PROBLEMS_ONLY': 'true',
      'TELESCOPE_FLUSH_MS': '600000',
    },
  );
  String run = 'p${DateTime.now().microsecondsSinceEpoch}';

  group('telescope, production filter |', () {
    setUpAll(app.start);
    tearDownAll(() async {
      await app.stop();
      await QueryBuilder.table('telescope_monitoring')
          .where('tag', 'run:$run-keep')
          .delete();
    });

    test('a monitored tag is kept; the last entries survive the '
        'shutdown', () async {
      http.DoxHttpClientResponse monitor = await app.child.send(
        'POST',
        '/telescope/monitoring',
        headers: <String, String>{
          'Content-Type': 'application/x-www-form-urlencoded',
          'Origin': app.child.base,
        },
        body: 'tag=run:$run-keep',
      );
      expect(monitor.statusCode, 303, reason: monitor.body);
      // the other isolates read the monitored tags within 2 s
      await Future<void>.delayed(Duration(milliseconds: 2500));
      // many requests, each on a new connection. Which isolate accepts
      // a connection is up to the kernel (all can land on one, seen on
      // macOS), so go on until two isolates answered a kept request, at
      // most 60 rounds
      Set<String> answered = <String>{};
      for (int i = 0; i < 60 && (i < 12 || answered.length < 2); i++) {
        http.DoxHttpClientResponse keep = await app.get(
          '/tel/watch?run=$run-keep&n=$i',
        );
        expect(keep.statusCode, 200);
        answered.add(keep.body);
        expect(
          (await app.get('/tel/watch?run=$run-drop&n=$i')).statusCode,
          200,
        );
        expect((await app.get('/tel/boom?run=$run-boom')).statusCode, 500);
      }
      expect(answered.length, greaterThan(1), reason: '$answered');
      // nothing is written before the shutdown
      expect(await _count('run=$run-'), 0);
      // a normal stop (SIGTERM): the provider writes what waits
      await app.stop();
      expect(await _count('run=$run-keep'), greaterThan(0));
      expect(await _count('run=$run-boom'), greaterThan(0));
      // the rows written at the shutdown come from more than one isolate,
      // so the isolates that got a drop request wrote too
      List<Map<String, dynamic>> written = await QueryBuilder.table(
        'telescope_entries',
      ).where('type', 'requests').where('content', 'like', '%run=$run-%').get();
      Set<Object?> isolates = <Object?>{
        for (Map<String, dynamic> r in written) _content(r)['isolate'],
      };
      expect(isolates.length, greaterThan(1), reason: '$isolates');
      expect(await _count('run=$run-drop'), 0);
    });
  });
}

/// the rows whose content has [text]
Future<int> _count(String text) async {
  return (await QueryBuilder.table(
    'telescope_entries',
  ).where('content', 'like', '%$text%').get()).length;
}

/// the HTML of the dashboard is saved here, to look at it
final String? _htmlDir = Platform.environment['TELESCOPE_HTML_DIR'];

class _TelescopeApp {
  _TelescopeApp(this.groups, {this.env = const <String, String>{}});

  final bool groups;

  /// more env keys of the server
  final Map<String, String> env;
  late PortApi child;
  int port = 0;
  Process? server;
  final StringBuffer log = StringBuffer();

  Future<void> start() async {
    ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
    int port = free.port;
    await free.close();
    this.port = port;
    child = PortApi(port);
    Process proc = await Process.start(
      'dart',
      <String>['run', 'bin/e2e_permission.dart'],
      environment: <String, String>{
        'APP_PORT': '$port',
        'APP_URL': 'http://127.0.0.1:$port',
        'APP_TOTAL_ISOLATE': '3',
        'APP_ISOLATE_GROUPS': '$groups',
        'TELESCOPE_ENABLED': 'true',
        ...env,
      },
    );
    server = proc;
    proc.stdout.transform(utf8.decoder).listen(log.write);
    proc.stderr.transform(utf8.decoder).listen(log.write);
    bool up = false;
    for (int i = 0; i < 2400 && !up; i++) {
      try {
        up = (await child.get('/ping')).statusCode == 200;
      } on Exception {
        await Future<void>.delayed(Duration(milliseconds: 100));
      }
    }
    expect(up, true, reason: '$log');
    for (int i = 0; i < 1200 && !'$log'.contains('Server started'); i++) {
      await Future<void>.delayed(Duration(milliseconds: 100));
    }
    expect('$log', contains('Server started'), reason: 'not all isolates up');
  }

  Future<void> stop() async {
    Process? p = server;
    if (p == null) return;
    p.kill();
    await p.exitCode.timeout(
      Duration(seconds: 10),
      onTimeout: () {
        p.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }

  Future<http.DoxHttpClientResponse> get(
    String path, [
    Map<String, String>? headers,
  ]) => child.send('GET', path, headers: headers ?? <String, String>{});
}

/// the rows of `telescope_entries` whose content has [text]. Waits up to
/// 10 s for [count] rows: each isolate writes them on its own timer.
Future<List<Map<String, dynamic>>> _entries(
  String type,
  String text, {
  int count = 1,
}) async {
  List<Map<String, dynamic>> rows = <Map<String, dynamic>>[];
  for (int i = 0; i < 100; i++) {
    rows = await QueryBuilder.table('telescope_entries')
        .where('type', type)
        .where('content', 'like', '%$text%')
        .orderBy('sequence')
        .get();
    if (rows.length >= count) break;
    await Future<void>.delayed(Duration(milliseconds: 100));
  }
  return rows;
}

Future<List<Map<String, dynamic>>> _batch(String batchId, String type) {
  return QueryBuilder.table('telescope_entries')
      .where('batch_id', batchId)
      .where('type', type)
      .orderBy('sequence')
      .get();
}

/// the newest sequence of the table, as text
Future<String> _lastSequence() async {
  List<Map<String, dynamic>> rows = await QueryBuilder.table(
    'telescope_entries',
  ).select('sequence').orderBy('sequence', 'desc').limit(1).get();
  return rows.isEmpty ? '0' : '${rows.first['sequence']}';
}

Map<String, dynamic> _content(Map<String, dynamic> row) =>
    jsonDecode('${row['content']}') as Map<String, dynamic>;

void _telescopeGroup(bool groups) {
  _TelescopeApp app = _TelescopeApp(groups);
  String run = '${groups ? 'g' : 'n'}${DateTime.now().microsecondsSinceEpoch}';

  group('telescope, isolateGroups $groups |', () {
    setUpAll(app.start);
    tearDownAll(app.stop);

    test('the server log has one line with the dashboard address', () async {
      // the line comes right after the "Server started" line
      for (int i = 0; i < 50 && !'${app.log}'.contains('Telescope: '); i++) {
        await Future<void>.delayed(Duration(milliseconds: 100));
      }
      List<String> lines = <String>[
        for (String l in '${app.log}'.split('\n'))
          if (l.contains('Telescope: http')) l,
      ];
      expect(lines, hasLength(1), reason: '${app.log}');
      expect(
        lines.single,
        contains('Telescope: http://127.0.0.1:${app.port}/telescope'),
      );
      expect(
        RegExp('Server started at').allMatches('${app.log}'),
        hasLength(1),
      );
    });

    test('a route with two queries and an error: one request, two queries '
        'and the exception, on every isolate', () async {
      // 9 requests on new connections: the isolates share them
      List<http.DoxHttpClientResponse> answers = await Future.wait(
        <Future<http.DoxHttpClientResponse>>[
          for (int i = 0; i < 9; i++)
            app.get('/tel/boom?run=$run-$i&token=SECRETQ$i'),
        ],
      );
      for (http.DoxHttpClientResponse res in answers) {
        expect(res.statusCode, 500, reason: res.body);
      }
      List<Map<String, dynamic>> requests = await _entries(
        'requests',
        'run=$run-',
        count: 9,
      );
      expect(requests, hasLength(9), reason: '$app.log');
      for (Map<String, dynamic> r in requests) {
        // the secret of the query string is hidden
        expect(_content(r)['uri'], contains('token=********'));
        expect('${r['content']}', isNot(contains('SECRETQ')));
      }
      for (Map<String, dynamic> req in requests) {
        Map<String, dynamic> c = _content(req);
        expect(c['method'], 'GET');
        expect(c['route'], '/tel/boom');
        expect(c['status'], 500);
        String batch = '${req['batch_id']}';
        List<Map<String, dynamic>> queries = await _batch(batch, 'queries');
        expect(queries, hasLength(2), reason: '${c['uri']}');
        expect(_content(queries[0])['sql'], contains(DbNames.quoted('users')));
        expect(_content(queries[1])['sql'], contains(DbNames.quoted('posts')));
        expect(_content(queries[0])['connection'], DbNames.connection);
        List<Map<String, dynamic>> errors = await _batch(batch, 'exceptions');
        expect(errors, hasLength(1));
        // the error of this request, not of another one
        String uri = '${c['uri']}';
        expect(
          _content(errors.single)['message'],
          'Bad state: telescope boom '
          '${Uri.parse(uri).queryParameters['run']}',
        );
      }

      // the dashboard shows it
      Map<String, dynamic> first = requests.first;
      http.DoxHttpClientResponse list = await app.get('/telescope/requests');
      expect(list.statusCode, 200);
      expect(list.body, contains('/tel/boom?run=$run-'));
      http.DoxHttpClientResponse detail = await app.get(
        '/telescope/requests/${first['uuid']}',
      );
      expect(detail.statusCode, 200);
      expect(detail.body, contains('Queries<b class="n">2</b>'));
      expect(detail.body, contains('Exceptions<b class="n">1</b>'));
      expect(detail.body, contains('telescope boom'));
      expect(detail.body, isNot(contains('<script')));
      String? dir = _htmlDir;
      if (dir != null) {
        Directory(dir).createSync(recursive: true);
        String mode = groups ? 'groups' : 'no-groups';
        File('$dir/requests-$mode.html').writeAsStringSync(list.body);
        File('$dir/request-detail-$mode.html').writeAsStringSync(detail.body);
      }
      http.DoxHttpClientResponse errorsPage = await app.get(
        '/telescope/exceptions',
      );
      // the same error at the same place: one family, counted
      expect(errorsPage.body, matches(RegExp(r'>([1-9][0-9]+|9) times<')));
    });

    test('the password and the Authorization header are hidden', () async {
      http.DoxHttpClientResponse res = await app.child.send(
        'POST',
        '/tel/login',
        headers: <String, String>{
          'Content-Type': 'application/json',
          'Authorization': 'Bearer tel-secret-$run',
          'Cookie': 'sid=tel-cookie-$run',
        },
        body: jsonEncode(<String, String>{
          'email': 'tel-$run@x.com',
          'password': 'tel-pass-$run',
        }),
      );
      expect(res.statusCode, 200);
      List<Map<String, dynamic>> rows = await _entries('requests', 'tel-$run@');
      expect(rows, hasLength(1));
      String raw = '${rows.single['content']}';
      expect(raw, isNot(contains('tel-pass-$run')));
      expect(raw, isNot(contains('tel-secret-$run')));
      expect(raw, isNot(contains('tel-cookie-$run')));
      Map<String, dynamic> c = _content(rows.single);
      expect(c['payload']['password'], '********');
      expect(c['response']['password'], '********');
      expect(c['headers']['authorization'], '********');
      expect(c['headers']['cookie'], '********');
      http.DoxHttpClientResponse page = await app.get(
        '/telescope/requests/${rows.single['uuid']}',
      );
      expect(page.statusCode, 200);
      expect(page.body, contains('tel-$run@x.com'));
      expect(page.body, isNot(contains('tel-pass-$run')));
    });

    test('a dispatched job shows up with its queries and its model', () async {
      http.DoxHttpClientResponse res = await app.get('/tel/dispatch?run=$run');
      expect(res.statusCode, 200, reason: res.body);
      // the worker is another process: it records into the same table
      ProcessResult worker = await Process.run(
        'dart',
        <String>[
          'run',
          'bin/queue.dart',
          'work',
          '--queue=telescope',
          '--stop-when-empty',
        ],
        environment: <String, String>{'TELESCOPE_ENABLED': 'true'},
      ).timeout(Duration(minutes: 3));
      expect(worker.exitCode, 0, reason: '${worker.stdout}${worker.stderr}');
      // a worker is no web server: no dashboard line
      expect('${worker.stdout}', isNot(contains('Telescope: http')));
      List<Map<String, dynamic>> jobs = await _entries(
        'jobs',
        'tel-$run',
        count: 2,
      );
      expect(
        jobs.map((Map<String, dynamic> j) => _content(j)['status']),
        <String>['pending', 'processed'],
        reason: '${worker.stdout}${worker.stderr}',
      );
      Map<String, dynamic> pending = _content(jobs.first);
      expect(pending['name'], 'RecordStep');
      expect(pending['queue'], 'telescope');
      expect(pending['data'], containsPair('step', 'tel-$run'));
      // pending: in the batch of the request that pushed it
      List<Map<String, dynamic>> request = await _batch(
        '${jobs.first['batch_id']}',
        'requests',
      );
      expect(_content(request.single)['uri'], '/tel/dispatch?run=$run');
      // processed: a batch of its own, with the queries of the job
      String batch = '${jobs.last['batch_id']}';
      List<Map<String, dynamic>> queries = await _batch(batch, 'queries');
      expect(
        queries.map((Map<String, dynamic> q) => _content(q)['sql']),
        contains(contains('INSERT INTO ${DbNames.quoted('tags')}')),
      );
      List<Map<String, dynamic>> models = await _batch(batch, 'models');
      expect(_content(models.single)['model'], 'Tag');
      expect(_content(models.single)['action'], 'created');
      http.DoxHttpClientResponse page = await app.get(
        '/telescope/jobs/${jobs.last['uuid']}',
      );
      expect(page.statusCode, 200);
      expect(page.body, contains('Queries<b class="n">'));
      expect(page.body, contains('Models<b class="n">1</b>'));
    });

    test('models, cache and mail of a request', () async {
      http.DoxHttpClientResponse res = await app.get('/tel/watch?run=$run');
      expect(res.statusCode, 200, reason: res.body);
      List<Map<String, dynamic>> req = await _entries(
        'requests',
        '/tel/watch?run=$run',
      );
      String batch = '${req.single['batch_id']}';
      List<Map<String, dynamic>> models = await _batch(batch, 'models');
      expect(
        _content(models.single)['changes'],
        containsPair('name', 'watch-$run-0'),
      );
      List<Map<String, dynamic>> cache = await _batch(batch, 'cache');
      expect(
        cache.map((Map<String, dynamic> e) => _content(e)['type']),
        containsAll(<String>['set', 'hit']),
      );
      List<Map<String, dynamic>> mail = await _batch(batch, 'mail');
      expect(_content(mail.single)['to'], 'tel-$run@x.com');
      http.DoxHttpClientResponse page = await app.get(
        '/telescope/mail/${mail.single['uuid']}',
      );
      expect(page.statusCode, 200);
      expect(page.body, contains('<iframe sandbox=""'));
      expect(page.body, contains('srcdoc="&lt;p&gt;Hello &lt;script&gt;'));
      expect(page.body, isNot(contains('<script')));
    });

    test('more than one isolate records, in the mode of this run', () async {
      // one request after the other, each on a new connection. Which
      // isolate accepts a connection is up to the kernel: 24 in a row can
      // all land on one (seen on macOS with isolateGroups off). So send
      // rounds of 24 until two isolates answered, at most 10 rounds.
      List<Map<String, dynamic>> rows = <Map<String, dynamic>>[];
      Set<Object?> isolates = <Object?>{};
      int sent = 0;
      for (int round = 0; round < 10 && isolates.length < 2; round++) {
        for (int i = 0; i < 24; i++, sent++) {
          expect(
            (await app.get('/tel/boom?run=$run-iso$sent')).statusCode,
            500,
          );
        }
        rows = await _entries('requests', 'run=$run-iso', count: sent);
        expect(rows, hasLength(sent));
        isolates = <Object?>{
          for (Map<String, dynamic> r in rows) _content(r)['isolate'],
        };
      }
      expect(isolates.length, greaterThan(1), reason: '$isolates after $sent');
      // an isolate of its own group knows its group identity; the
      // primary isolate has none
      bool anyGroup = rows.any(
        (Map<String, dynamic> r) => _content(r)['isolate_group'] == true,
      );
      expect(anyGroup, groups);
    });

    test('a session id and its data are never stored', () async {
      String since = await _lastSequence();
      // the cache session driver, on the redis store
      http.DoxHttpClientResponse first = await app.get(
        '/core/e32x/session-count',
      );
      String? cookie = first.headers['set-cookie']?.split(';').first;
      expect(cookie, isNotNull);
      await app.get('/core/e32x/session-count', <String, String>{
        'Cookie': cookie!,
      });
      List<Map<String, dynamic>> cache = <Map<String, dynamic>>[];
      for (int i = 0; i < 100 && cache.length < 2; i++) {
        cache = await QueryBuilder.table('telescope_entries')
            .where('sequence', '>', since)
            .where('type', 'cache')
            .where('content', 'like', '%session:%')
            .get();
        await Future<void>.delayed(Duration(milliseconds: 100));
      }
      expect(cache, isNotEmpty);
      for (Map<String, dynamic> row in cache) {
        expect(_content(row)['key'], 'session:********');
        expect(_content(row)['value'], isNull);
      }
      // every isolate flushes within its interval (1 s): wait two
      await Future<void>.delayed(Duration(milliseconds: 2500));
      // the real session ids, from Redis
      Redis redis = Redis(RedisOptions(port: 6459));
      List<String> ids = <String>[
        for (Object? key in await redis.keys('*session:*') as List<Object?>)
          '$key'.split('session:').last,
      ];
      await redis.disconnect();
      expect(ids, isNotEmpty);
      List<Map<String, dynamic>> all = await QueryBuilder.table(
        'telescope_entries',
      ).where('sequence', '>', since).get();
      String text = all
          .map((Map<String, dynamic> r) => '${r['content']}')
          .join();
      for (String id in ids) {
        expect(text, isNot(contains(id)));
      }
      expect(text, isNot(contains(cookie.substring(cookie.indexOf('=') + 1))));
      expect(RegExp(r'session:[^*]').hasMatch(text), isFalse);
      // the Redis commands on a session key: the key masked, no value
      List<Map<String, dynamic>> redisRows = <Map<String, dynamic>>[
        for (Map<String, dynamic> r in all)
          if (r['type'] == 'redis' && '${r['content']}'.contains('session:')) r,
      ];
      expect(redisRows, isNotEmpty);
      for (Map<String, dynamic> row in redisRows) {
        String command = '${_content(row)['command']}';
        // after the name: only masked keys and masked values
        for (String part in command.split(' ').skip(1)) {
          expect(part, endsWith('********'), reason: command);
        }
      }
      // the session data is in no cache and no Redis entry (the request
      // entry shows the session on purpose, with its hidden fields)
      for (Map<String, dynamic> r in all) {
        if (r['type'] == 'cache' || r['type'] == 'redis') {
          expect('${r['content']}', isNot(contains('e32x_count')));
        }
      }
    });

    test('the dashboard does not record itself', () async {
      String since = await _lastSequence();
      (await app.get('/telescope/requests')).statusCode;
      (await app.get('/telescope/queries')).statusCode;
      // a recorded request after it: when its row is there, the
      // dashboard's rows would be there too
      (await app.get('/tel/boom?run=$run-control')).statusCode;
      expect(await _entries('requests', 'run=$run-control'), hasLength(1));
      // the dashboard may have run on another isolate, with its own 1 s
      // flush timer: wait more than two intervals
      await Future<void>.delayed(Duration(milliseconds: 2500));
      List<Map<String, dynamic>> newer = await QueryBuilder.table(
        'telescope_entries',
      ).where('sequence', '>', since).get();
      expect(newer, isNotEmpty);
      expect(
        newer.where(
          (Map<String, dynamic> r) =>
              '${r['content']}'.contains('"/telescope') ||
              '${r['content']}'.contains('telescope_entries'),
        ),
        isEmpty,
      );
      List<Map<String, dynamic>> rows = await QueryBuilder.table(
        'telescope_entries',
      ).where('content', 'like', '%telescope_entries%').get();
      expect(rows, isEmpty);
      List<Map<String, dynamic>> own =
          await QueryBuilder.table('telescope_entries')
              .where('type', 'requests')
              .where('content', 'like', '%"/telescope%')
              .get();
      expect(own, isEmpty);
    });
  });
}
