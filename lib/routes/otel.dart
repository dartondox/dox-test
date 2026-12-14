import 'package:dox_core/dox_core.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_mailer/dox_mailer.dart';
import 'package:dox_orm/dox_orm.dart' show QueryBuilder;
import 'package:dox_test/app/jobs/record_step.job.dart';

/// Routes for test/e2e_otel.dart: what dox_otel must trace.
class OtelTestRouter extends Router {
  @override
  String get prefix => 'otel';

  static final DoxHttpClient _client = DoxHttpClient();

  @override
  void register() {
    Route.get('work', work);
    Route.get('call', call);
    Route.get('leaf', leaf);
    Route.get('dispatch', dispatch);
    Route.get('sources', sources);
  }

  /// two queries and one outgoing call to `target`
  Future<String> work(DoxRequest req) async {
    String run = '${req.input('run')}';
    // test/e2e_otel.dart finds this line by its trace_id and span_id
    Logger.info('otel work $run');
    await QueryBuilder.table('users').where('email', 'otel-$run@x.com').get();
    await QueryBuilder.table('posts').where('id', 424242).count();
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
    await QueryBuilder.table('tags').where('name', 'otel-leaf').count();
    return 'leaf';
  }

  /// pushes a job on the `otel` queue; the test runs a worker for it
  Future<String> dispatch(DoxRequest req) {
    return RecordStep(step: 'otel-${req.input('run')}').dispatch(queue: 'otel');
  }

  /// a Redis cache call and an email (log mailer)
  Future<String> sources(DoxRequest req) async {
    String run = '${req.input('run')}';
    await Cache().store('redis').put('otel-$run', 'secret-$run');
    await Mail.mailer('log').send(
      Message(
        to: <Address>[Address('otel-$run@x.com')],
        subject: 'Otel $run',
        text: 'hello',
      ),
    );
    return 'sources';
  }
}
