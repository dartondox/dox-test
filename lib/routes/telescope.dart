import 'package:dox_core/dox_core.dart';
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
    return 'watched';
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

  /// echoes the input: the password must be hidden on the dashboard
  Map<String, dynamic> login(DoxRequest req) => <String, dynamic>{
    'email': req.input('email'),
    'password': req.input('password'),
  };
}
