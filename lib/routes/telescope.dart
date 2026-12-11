import 'package:dox_core/dox_core.dart';
import 'package:dox_orm/dox_orm.dart' show QueryBuilder;

/// Routes for test/e2e_telescope.dart: what dox_telescope must record.
class TelescopeTestRouter extends Router {
  @override
  String get prefix => 'tel';

  @override
  void register() {
    Route.get('boom', boom);
    Route.post('login', login);
  }

  /// two queries, then an error: one request with two queries and one
  /// exception on the dashboard
  Future<String> boom(DoxRequest req) async {
    await QueryBuilder.table('users').where('email', 'nobody@x.com').get();
    await QueryBuilder.table('posts').where('id', 0).count();
    throw StateError('telescope boom ${req.input('run')}');
  }

  /// echoes the input: the password must be hidden on the dashboard
  Map<String, dynamic> login(DoxRequest req) => <String, dynamic>{
    'email': req.input('email'),
    'password': req.input('password'),
  };
}
