import 'package:dox_core/dox_core.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_orm/dox_orm.dart' show QueryBuilder;
import 'package:dox_test/app/jobs/record_step.job.dart';

/// Routes for test/e2e_sentry.dart: what dox_sentry must send.
class SentryTestRouter extends Router {
  @override
  String get prefix => 'sentry';

  static final DoxHttpClient _client = DoxHttpClient();

  @override
  void register() {
    Route.post('boom/{id}', boom);
    Route.get('log', log);
    Route.get('missing', missing);
    Route.get('work', work);
    Route.get('call', call);
    Route.get('leaf', leaf);
    Route.get('dispatch', dispatch);
  }

  /// a query, then an error in the controller (500). The request has a
  /// body, a cookie and a query value that must not reach Sentry.
  Future<String> boom(DoxRequest req) async {
    String run = '${req.input('run')}';
    await QueryBuilder.table('users').where('email', 'sentry-$run@x.com').get();
    throw StateError('sentry-boom-$run');
  }

  /// a 404 from the controller: no error, the transaction has status 404
  String missing(DoxRequest req) => throw NotFoundHttpException();

  /// two log lines, one with data that must not reach Sentry
  String log(DoxRequest req) {
    String run = '${req.input('run')}';
    Logger.info('sentry-log-$run');
    Logger.warn('sentry-warn-$run', <String, String>{'secret': 'data-$run'});
    return 'log';
  }

  /// two queries, a cache call, a Redis call and one outgoing call
  Future<String> work(DoxRequest req) async {
    String run = '${req.input('run')}';
    await QueryBuilder.table('users').where('email', 'sentry-$run@x.com').get();
    await QueryBuilder.table('posts').where('id', 424242).count();
    await Cache().store('redis').put('sentry-$run', 'secret-$run');
    DoxHttpClientResponse res = await _client.get(
      Uri.parse('${req.input('target')}'),
    );
    return 'work ${res.statusCode}';
  }

  /// a call to `url`, a route of another app instance
  Future<String> call(DoxRequest req) async {
    DoxHttpClientResponse res = await _client.get(
      Uri.parse('${req.input('url')}'),
    );
    return 'called ${res.statusCode} ${res.body}';
  }

  /// the route that the other instance calls: one query
  Future<String> leaf(DoxRequest req) async {
    await QueryBuilder.table('tags').where('name', 'sentry-leaf').count();
    return 'leaf';
  }

  /// pushes a job on the `sentry` queue; the test runs a worker for it
  Future<String> dispatch(DoxRequest req) {
    return RecordStep(step: 'sentry-${req.input('run')}')
        .dispatch(queue: 'sentry');
  }
}
