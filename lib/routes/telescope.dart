import 'package:dox_core/dox_core.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_view/dox_view.dart';
import 'package:dox_test/config/env.dart';
import 'package:dox_mailer/dox_mailer.dart';
import 'package:dox_orm/dox_orm.dart' show QueryBuilder;
import 'package:dox_test/app/jobs/record_step.job.dart';
import 'package:dox_test/app/models/tag/tag.model.dart';

/// Routes for test/e2e_telescope.dart: what dox_telescope must record.
class TelescopeTestRouter extends Router {
  @override
  String get prefix => 'tel';

  @override
  void register() {
    Route.get('boom', boom);
    Route.post('login', login);
    Route.get('dispatch', dispatch);
    Route.get('watch', watch);
    Route.get('slow-fail', slowFail);
    Route.get('trace', trace);
    Route.get('headers', headers);
    Route.get('trace-long', traceLong);
  }

  /// pushes a job on the `telescope` queue; the test runs a worker for it
  Future<String> dispatch(DoxRequest req) {
    return RecordStep(step: 'tel-${req.input('run')}')
        .dispatch(queue: 'telescope');
  }

  /// a model write, cache calls and an email (log mailer), for the
  /// watchers of dox_telescope
  Future<String> watch(DoxRequest req) async {
    String run = '${req.input('run')}';
    Tag tag = Tag()..name = 'watch-$run-${req.input('n') ?? 0}';
    await tag.save();
    await Cache().put('tel-$run', <String, String>{'run': run});
    await Cache().get('tel-$run');
    await Mail.mailer('log').send(
      Message(
        to: <Address>[Address('tel-$run@x.com')],
        subject: 'Telescope $run',
        html: '<p>Hello <script>alert(1)</script></p>',
      ),
    );
    // the isolate: a test sends requests until two isolates answered
    return 'watched ${Dox().isolateId}';
  }

  /// two queries, then an error: one request with two queries and one
  /// exception on the dashboard
  Future<String> boom(DoxRequest req) async {
    await QueryBuilder.table('users').where('email', 'nobody@x.com').get();
    await QueryBuilder.table('posts').where('id', 0).count();
    throw StateError('telescope boom ${req.input('run')}');
  }

  /// a query, 300 ms, then an error: a long batch for the batch filter
  Future<String> slowFail(DoxRequest req) async {
    await QueryBuilder.table('users').where('email', 'slow@x.com').get();
    await Future<void>.delayed(Duration(milliseconds: 300));
    throw StateError('slow ${req.input('run')}');
  }

  /// a request that does a bit of everything, for the timeline of
  /// dox_telescope: queries with an N+1 loop, a cache miss and a put on
  /// Redis, an HTTP call, a log line, a view and a dispatched job
  Future<String> trace(DoxRequest req) async {
    String run = '${req.input('run')}';
    await QueryBuilder.table('users').limit(5).get();
    // N+1: one query for each id
    int runs = int.tryParse('${req.input('n') ?? ''}') ?? 6;
    for (int id = 1; id <= runs.clamp(1, 200); id++) {
      await QueryBuilder.table('posts').where('id', id).count();
    }
    Cache redis = Cache().store('redis');
    if (await redis.get('trace-$run') == null) {
      await redis.put('trace-$run', 'warm', duration: Duration(minutes: 5));
    }
    DoxHttpClient client = DoxHttpClient();
    try {
      await client.get(
        Uri.parse('http://127.0.0.1:${env.appPort}/core/plain-view'),
      );
    } finally {
      client.close();
    }
    // an HTTP call that fails: nothing listens on port 9
    DoxHttpClient broken = DoxHttpClient(timeout: Duration(seconds: 1));
    try {
      await broken.get(Uri.parse('http://127.0.0.1:9/down'));
    } catch (error) {
      Logger.danger('trace $run: the stock service is down', <String, String>{
        'error': '$error',
      });
    } finally {
      broken.close();
    }
    // a slow query (over the 100 ms of the query watcher)
    await QueryBuilder.table('users')
        .whereRaw('(SELECT 1 FROM pg_sleep(0.12)) = 1')
        .limit(1)
        .get();
    Logger.info('trace $run: rendered the summary');
    View.render('core/plain', <String, dynamic>{'who': run});
    await QueryBuilder.table('tags').where('name', 'trace-$run').get();
    await RecordStep(step: 'trace-$run').dispatch(queue: 'telescope');
    return 'traced';
  }

  /// an answer with many headers, for the HTTP call of [traceLong]
  DoxResponse headers(DoxRequest req) {
    DoxResponse res = response('ok');
    for (String h in <String>[
      'x-frame-options: SAMEORIGIN',
      'access-control-allow-origin: *',
      'access-control-allow-methods: GET,POST,PUT,PATCH,DELETE,OPTIONS',
      'access-control-allow-headers: content-type,authorization,x-requested-with,x-app-name',
      'access-control-expose-headers: content-type,x-app-name,x-request-id',
      'access-control-allow-credentials: true',
      'content-security-policy: default-src \'self\'; img-src \'self\' data: https://cdn.example.com; script-src \'self\' https://cdn.example.com',
      'strict-transport-security: max-age=63072000; includeSubDomains; preload',
      'x-request-id: 9f2c4f1e-3b7a-4b8e-9e61-2a0d7c1b5e44',
      'cache-control: no-store, no-cache, must-revalidate, proxy-revalidate',
    ]) {
      int i = h.indexOf(': ');
      res.header(h.substring(0, i), h.substring(i + 2));
    }
    return res;
  }

  /// spans with long details, for the trace panel: an HTTP call with
  /// many headers, a query with 30 bindings, a log with a big context, a
  /// long cache value, a reported error with its frames and a long URL
  Future<String> traceLong(DoxRequest req) async {
    String run = '${req.input('run')}';
    DoxHttpClient client = DoxHttpClient();
    try {
      await client.get(
        Uri.parse('http://127.0.0.1:${env.appPort}/tel/headers?run=$run'),
      );
      await client.get(
        Uri.parse(
          'http://127.0.0.1:${env.appPort}/core/plain-view?${List<String>.generate(30, (int i) => 'filter$i=value$i').join('&')}',
        ),
      );
    } finally {
      client.close();
    }
    await QueryBuilder.table('posts')
        .whereIn('id', <int>[for (int i = 1; i <= 30; i++) i])
        .get();
    Logger.info('trace-long $run: imported the orders', <String, Object>{
      for (int i = 0; i < 40; i++)
        'order_$i': <String, Object>{
          'id': 1000 + i,
          'lines': <String>['item a', 'item b', 'a long line of text $i'],
          'total': i * 12.5,
        },
    });
    await Cache().put('trace-long-$run', <String, Object>{
      for (int i = 0; i < 60; i++)
        'key_$i': 'value number $i of the cached map',
    });
    const ExceptionHandler().report(
      StateError('trace-long $run: a reported error with a deep stack'),
      StackTrace.current,
    );
    return 'traced long';
  }

  /// echoes the input: the password must be hidden on the dashboard
  Map<String, dynamic> login(DoxRequest req) => <String, dynamic>{
    'email': req.input('email'),
    'password': req.input('password'),
  };
}
