import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_http_client/functions.dart' as http;
import 'package:test/test.dart';

import 'e2e_310_core.dart' show PortApi;
import 'e2e_test.dart' show Api, Browser;

/// dox_permission in a real app: roles and permissions in the database,
/// `HasRoles` on the User and Admin models, `HasRole`, `Can`, `req.can`,
/// `req.authorize`, `req.hasRole`, a policy, and the JWT user cache.
///
/// Each mode starts its own server (bin/e2e_permission.dart) with 3
/// isolates, with `CoreFlags.isolateGroups` off and on. The server runs
/// with the server of the matrix (`DOX_SERVER`). It shares the database of
/// e2e_test.dart. e2e_test.dart calls it.
void permissionTests(Api api) {
  for (bool groups in <bool>[false, true]) {
    _permissionGroup(api, groups);
  }
}

/// the guards of lib/routes/e_permission.dart that keep no user cache
const List<String> _plainGuards = <String>['api', 'web', 'tokens', 'permjwt'];

/// A user (or admin) that is logged in on one guard.
class _Actor {
  _Actor(this.app, this.guard, this.id);

  final _PermApp app;
  final String guard;
  final int id;
  String? token;
  Browser? browser;

  /// GET /core/perm/{guard}{path}
  Future<http.DoxHttpClientResponse> get(String path) => app.send(this, path);

  /// the status of GET {path}
  Future<int> status(String path) async => (await get(path)).statusCode;

  /// [count] requests, each on a new connection: (status, body)
  Future<List<http.DoxHttpClientResponse>> hammer(
    String path, {
    int count = 15,
  }) async {
    List<http.DoxHttpClientResponse> out = <http.DoxHttpClientResponse>[];
    for (int i = 0; i < count; i++) {
      out.add(await get(path));
    }
    return out;
  }
}

class _PermApp {
  _PermApp(this.groups);

  final bool groups;
  late PortApi child;
  Process? server;
  final StringBuffer log = StringBuffer();
  late int _next = groups ? 700000 : 600000;

  /// Starts the app with 3 isolates and seeds the roles.
  Future<void> start() async {
    ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
    int port = free.port;
    await free.close();
    child = PortApi(port);
    Process proc = await Process.start(
      'dart',
      <String>['run', 'bin/e2e_permission.dart'],
      environment: <String, String>{
        'APP_PORT': '$port',
        'APP_URL': 'http://127.0.0.1:$port',
        'APP_TOTAL_ISOLATE': '3',
        'APP_ISOLATE_GROUPS': '$groups',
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
    // With isolateGroups the isolates start one after another, and the
    // first one answers at once. The primary isolate opens its port last,
    // and then logs this line: wait for it, so all 3 isolates serve.
    for (int i = 0; i < 1200 && !'$log'.contains('Server started'); i++) {
      await Future<void>.delayed(Duration(milliseconds: 100));
    }
    expect('$log', contains('Server started'), reason: 'not all isolates up');
    http.DoxHttpClientResponse seed = await call('POST', '/seed');
    expect(seed.statusCode, 200, reason: '${seed.body}\n$log');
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

  /// a request to /core/perm{path} with no login
  Future<http.DoxHttpClientResponse> call(
    String method,
    String path, [
    Object? body,
  ]) {
    return child.send(
      method,
      '/core/perm$path',
      headers: <String, String>{'Content-Type': 'application/json'},
      body: body == null ? null : jsonEncode(body),
    );
  }

  Future<http.DoxHttpClientResponse> send(_Actor actor, String path) {
    String url = '/core/perm/${actor.guard}$path';
    Map<String, String> headers = <String, String>{
      'Content-Type': 'application/json',
    };
    Browser? browser = actor.browser;
    if (browser != null) return browser.send('GET', url, headers);
    String? token = actor.token;
    if (token != null) headers['Authorization'] = 'Bearer $token';
    return child.send('GET', url, headers: headers);
  }

  dynamic json(http.DoxHttpClientResponse res) => jsonDecode(res.body);

  int newId() => _next++;

  /// A new user row (with SQL), the roles and direct permissions, then a
  /// login on [guard].
  Future<_Actor> user(
    String guard, {
    List<String> roles = const <String>[],
    List<String> perms = const <String>[],
  }) async {
    int id = newId();
    await make('user', id);
    for (String role in roles) {
      await write('POST', '/u/user/$id/roles/$role');
    }
    for (String perm in perms) {
      await write('POST', '/u/user/$id/perms/$perm');
    }
    return login(guard, id);
  }

  Future<_Actor> login(String guard, int id) async {
    _Actor actor = _Actor(this, guard, id);
    Map<String, dynamic> body = <String, dynamic>{
      'email': 'perm$id@mail.com',
      'password': 'secret123',
    };
    if (guard == 'web') {
      Browser browser = Browser(child);
      http.DoxHttpClientResponse res = await browser.send(
        'POST',
        '/core/perm/login/web',
        <String, String>{'Content-Type': 'application/json'},
        jsonEncode(body),
      );
      expect(res.statusCode, 200, reason: res.body);
      actor.browser = browser;
    } else {
      http.DoxHttpClientResponse res = await call(
        'POST',
        '/login/$guard',
        body,
      );
      expect(res.statusCode, 200, reason: res.body);
      actor.token = json(res)['token'] as String;
    }
    return actor;
  }

  Future<void> make(String type, int id) async {
    http.DoxHttpClientResponse res = await call('POST', '/u/$type/$id/make');
    expect(res.statusCode, 200, reason: res.body);
  }

  /// A write that must work. Gives the body.
  Future<Map<String, dynamic>> write(
    String method,
    String path, [
    Object? body,
  ]) async {
    http.DoxHttpClientResponse res = await call(method, path, body);
    expect(res.statusCode, 200, reason: '$method $path ${res.body}');
    return json(res) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> info(String type, int id) {
    return write('GET', '/u/$type/$id');
  }

  /// a unique name, so a test does not touch the roles of another
  int _names = 0;
  String name(String prefix) => '$prefix-${groups ? 'g' : 'n'}${_names++}';
}

void _permissionGroup(Api api, bool groups) {
  group('dox_permission, isolateGroups: $groups', () {
    _PermApp app = _PermApp(groups);

    setUpAll(app.start);
    tearDownAll(app.stop);

    test('the app starts with 3 isolates and the provider', () async {
      expect('${app.log}', contains('3 isolate'));
      // no warning that isolateGroups could not run
      expect('${app.log}', isNot(contains('isolateGroups is on, but')));
      // the gate fallback is there: a role with a permission lets a user in
      _Actor user = await app.user('api', roles: <String>['editor']);
      expect(await user.status('/edit'), 200);
    });

    test('requests reach more than one isolate (Linux)', () async {
      _Actor user = await app.user('api', roles: <String>['admin']);
      Set<int> isolates = <int>{};
      for (http.DoxHttpClientResponse res in await user.hammer(
        '/admin',
        count: 20,
      )) {
        expect(res.statusCode, 200);
        isolates.add(app.json(res)['isolate'] as int);
      }
      // ponytail: macOS gives all new connections to one isolate, Linux
      // (CI) spreads them. Only Linux shows the other isolates.
      if (Platform.isLinux) {
        expect(isolates.length, greaterThan(1), reason: '$isolates');
      }
    });

    for (String guard in <String>[..._plainGuards, 'permjwtnr']) {
      _guardTests(app, guard);
    }

    _userTypeTests(app);
    _deleteTests(app);
    _cacheTests(app);
    _errorTests(app);
    _policyTests(app);
  }, timeout: Timeout(Duration(minutes: 6)));
}

/// the same checks on each login: a guard of one driver
void _guardTests(_PermApp app, String guard) {
  group('guard $guard', () {
    test('a guest gets 401 on every protected route', () async {
      for (String path in <String>[
        '/admin',
        '/staff',
        '/edit',
        '/checks',
        '/authorize',
      ]) {
        http.DoxHttpClientResponse res = await app.child.get(
          '/core/perm/$guard$path',
        );
        expect(res.statusCode, 401, reason: path);
      }
    });

    test('a user with no role gets 403, the checks say no', () async {
      _Actor user = await app.user(guard);
      expect(await user.status('/admin'), 403);
      expect(await user.status('/staff'), 403);
      expect(await user.status('/edit'), 403);
      expect(await user.status('/authorize'), 403);
      http.DoxHttpClientResponse res = await user.get('/checks');
      expect(res.statusCode, 200);
      Map<String, dynamic> body = app.json(res);
      expect(body['can_edit'], false);
      expect(body['cannot_edit'], true);
      expect(body['can_unknown'], false);
      expect(body['admin'], false);
      expect(body['any'], false);
      expect(body['all'], false);
    });

    test('HasRole and HasRole.any: the role gives 200', () async {
      _Actor admin = await app.user(guard, roles: <String>['admin']);
      expect(await admin.status('/admin'), 200);
      expect(await admin.status('/staff'), 200);
      expect(await admin.status('/edit'), 403);
      Map<String, dynamic> checks = app.json(await admin.get('/checks'));
      expect(checks['admin'], true);
      expect(checks['any'], true);
      expect(checks['all'], false);

      _Actor editor = await app.user(guard, roles: <String>['editor']);
      expect(await editor.status('/admin'), 403);
      expect(await editor.status('/staff'), 200);
    });

    test('a permission through a role and a direct permission', () async {
      // editor has `edit posts`
      _Actor viaRole = await app.user(guard, roles: <String>['editor']);
      expect(await viaRole.status('/edit'), 200);
      Map<String, dynamic> info = await app.info('user', viaRole.id);
      expect(info['direct_edit'], false);
      expect(info['permissions'], contains('edit posts'));

      _Actor direct = await app.user(guard, perms: <String>['edit posts']);
      expect(await direct.status('/edit'), 200);
      expect(await direct.status('/staff'), 403, reason: 'no role');
      expect((await app.info('user', direct.id))['direct_edit'], true);
      Map<String, dynamic> checks = app.json(await direct.get('/checks'));
      expect(checks['can_edit'], true);
      expect(checks['cannot_edit'], false);

      // req.authorize: `delete posts` is the permission of writer
      _Actor writer = await app.user(guard, roles: <String>['writer']);
      expect(await writer.status('/authorize'), 200);
      expect(await viaRole.status('/authorize'), 403);
    });

    test('a role taken away is seen on the next request', () async {
      _Actor user = await app.user(guard, roles: <String>['admin']);
      expect(await user.status('/admin'), 200);
      await app.write('DELETE', '/u/user/${user.id}/roles/admin');
      for (http.DoxHttpClientResponse res in await user.hammer('/admin')) {
        expect(res.statusCode, 403);
      }
      await app.write('POST', '/u/user/${user.id}/roles/admin');
      for (http.DoxHttpClientResponse res in await user.hammer('/admin')) {
        expect(res.statusCode, 200);
      }
    }, skip: guard == 'permjwtnr' ? 'pinned in the cache group' : null);

    test('a direct permission taken away is seen at once', () async {
      _Actor user = await app.user(guard, perms: <String>['edit posts']);
      expect(await user.status('/edit'), 200);
      await app.write('DELETE', '/u/user/${user.id}/perms/edit%20posts');
      for (http.DoxHttpClientResponse res in await user.hammer('/edit')) {
        expect(res.statusCode, 403);
      }
    }, skip: guard == 'permjwtnr' ? 'pinned in the cache group' : null);

    test('syncRoles and syncPermissions replace the lists', () async {
      _Actor user = await app.user(guard, roles: <String>['admin']);
      await app.write('PUT', '/u/user/${user.id}/roles', <String, dynamic>{
        'names': <String>['editor', 'writer'],
      });
      Map<String, dynamic> info = await app.info('user', user.id);
      expect((info['roles'] as List<dynamic>)..sort(), <String>[
        'editor',
        'writer',
      ]);
      await app.write('PUT', '/u/user/${user.id}/perms', <String, dynamic>{
        'names': <String>['view reports'],
      });
      info = await app.info('user', user.id);
      expect(info['permissions'], contains('view reports'));
      expect(info['permissions'], contains('edit posts'), reason: 'by editor');
    });

    test('the permissions of a role change: seen by its users', () async {
      String role = app.name('perm-role');
      String perm = app.name('perm-x');
      await app.write('POST', '/roles/$role');
      await app.write('POST', '/perms/$perm');
      _Actor user = await app.user(guard, roles: <String>[role]);
      http.DoxHttpClientResponse res = await user.get('/ability/$perm');
      expect(app.json(res)['can'], false);
      await app.write('POST', '/roles/$role/perms/$perm');
      for (http.DoxHttpClientResponse r in await user.hammer(
        '/ability/$perm',
      )) {
        expect(app.json(r)['can'], guard == 'permjwtnr' ? anything : true);
      }
      await app.write('PUT', '/roles/$role/perms', <String, dynamic>{
        'names': <String>[],
      });
      if (guard != 'permjwtnr') {
        for (http.DoxHttpClientResponse r in await user.hammer(
          '/ability/$perm',
        )) {
          expect(app.json(r)['can'], false);
        }
      }
    });
  });
}

/// two user types, soft delete, and ids
void _userTypeTests(_PermApp app) {
  group('two user types', () {
    test('a user and an admin with the same id do not share roles', () async {
      // the foreign key of the install (--users-table=users) needs a user
      // row with the id of the admin
      int id = app.newId();
      await app.make('user', id);
      await app.make('admin', id);
      await app.write('POST', '/u/admin/$id/roles/admin');
      await app.write('POST', '/u/user/$id/roles/writer');
      await app.write('POST', '/u/user/$id/perms/view%20reports');
      Map<String, dynamic> admin = await app.info('admin', id);
      Map<String, dynamic> user = await app.info('user', id);
      expect(admin['roles'], <String>['admin']);
      expect(user['roles'], <String>['writer']);
      expect(admin['permissions'], isNot(contains('view reports')));
      expect(user['permissions'], contains('view reports'));

      await app.write('DELETE', '/u/admin/$id/roles/admin');
      expect((await app.info('user', id))['roles'], <String>['writer']);
    });

    test('a soft delete keeps the rows, a restore gives them back', () async {
      int id = app.newId();
      await app.make('user', id);
      await app.make('admin', id);
      await app.write('POST', '/u/admin/$id/roles/editor');
      await app.write('DELETE', '/u/admin/$id');
      expect((await app.write('GET', '/u/admin/$id/rows'))['roles'], 1);
      http.DoxHttpClientResponse gone = await app.call('GET', '/u/admin/$id');
      expect(gone.statusCode, 404);
      await app.write('POST', '/u/admin/$id/restore');
      expect((await app.info('admin', id))['roles'], <String>['editor']);
    });

    test('forceDelete of an admin removes the rows', () async {
      int id = app.newId();
      await app.make('user', id);
      await app.make('admin', id);
      await app.write('POST', '/u/admin/$id/roles/editor');
      await app.write('POST', '/u/admin/$id/perms/view%20reports');
      await app.write('DELETE', '/u/admin/$id?mode=force');
      Map<String, dynamic> rows = await app.write('GET', '/u/admin/$id/rows');
      expect(rows['roles'], 0);
      expect(rows['permissions'], 0);
      // a new admin with this id has no role
      await app.make('admin', id);
      expect((await app.info('admin', id))['roles'], isEmpty);
    });

    test(
      'an admin with no user row of the same id (the foreign key)',
      () async {
        // The migration of `dox permission:table --users-table=users` has a
        // foreign key to users.id for every user type. This pins what the
        // README says: use it only when all users are in that one table.
        int id = app.newId();
        await app.make('admin', id);
        http.DoxHttpClientResponse res = await app.call(
          'POST',
          '/u/admin/$id/roles/admin',
        );
        expect(res.statusCode, 500, reason: res.body);
      },
    );
  });
}

/// delete a user, the same id again, the transaction
void _deleteTests(_PermApp app) {
  group('delete and transactions', () {
    test('a deleted user then a new user with the same id: no roles', () async {
      int id = app.newId();
      await app.make('user', id);
      await app.write('POST', '/u/user/$id/roles/admin');
      await app.write('POST', '/u/user/$id/perms/edit%20posts');
      await app.write('DELETE', '/u/user/$id');
      Map<String, dynamic> rows = await app.write('GET', '/u/user/$id/rows');
      expect(rows['roles'], 0);
      expect(rows['permissions'], 0);
      await app.make('user', id);
      Map<String, dynamic> info = await app.info('user', id);
      expect(info['roles'], isEmpty);
      expect(info['permissions'], isEmpty);
      _Actor again = await app.login('api', id);
      expect(await again.status('/admin'), 403);
      expect(await again.status('/edit'), 403);
    });

    test('a query delete: the foreign key removes the rows', () async {
      int id = app.newId();
      await app.make('user', id);
      await app.write('POST', '/u/user/$id/roles/admin');
      await app.write('DELETE', '/u/user/$id?mode=query');
      expect((await app.write('GET', '/u/user/$id/rows'))['roles'], 0);
      await app.make('user', id);
      expect((await app.info('user', id))['roles'], isEmpty);
    });

    test('a JWT of a deleted user does not work (permjwt, cache)', () async {
      _Actor user = await app.user('permjwt', roles: <String>['admin']);
      for (http.DoxHttpClientResponse res in await user.hammer('/admin')) {
        expect(res.statusCode, 200);
      }
      await app.write('DELETE', '/u/user/${user.id}');
      for (http.DoxHttpClientResponse res in await user.hammer('/admin')) {
        expect(res.statusCode, 401, reason: res.body);
      }
    });

    for (String guard in <String>['api', 'permjwt', 'web', 'tokens']) {
      test('a rollback leaves nothing ($guard)', () async {
        _Actor user = await app.user(guard);
        expect(await user.status('/admin'), 403);
        Map<String, dynamic> res = await app.write(
          'POST',
          '/u/user/${user.id}/rollback/admin',
        );
        expect(res['before'], false);
        expect(res['inside'], true, reason: 'the transaction sees it');
        expect(res['after'], false, reason: 'the same model after rollback');
        expect((await app.info('user', user.id))['roles'], isEmpty);
        for (http.DoxHttpClientResponse r in await user.hammer('/admin')) {
          expect(r.statusCode, 403);
        }
      });
    }
  });
}

/// the JWT user cache
void _cacheTests(_PermApp app) {
  /// 15 requests, each on a new connection, for the cache of each isolate
  Future<Set<int>> warm(_Actor user, String path) async {
    Set<int> isolates = <int>{};
    for (http.DoxHttpClientResponse res in await user.hammer(path, count: 20)) {
      expect(res.statusCode, 200, reason: 'warm up: ${res.body}');
      isolates.add(app.json(res)['isolate'] as int);
    }
    return isolates;
  }

  group('JWT userCacheTtl with revocation: true (permjwt)', () {
    test('the cache is warm on more than one isolate (Linux)', () async {
      _Actor user = await app.user('permjwt', roles: <String>['admin']);
      Set<int> isolates = await warm(user, '/admin');
      if (Platform.isLinux) {
        expect(isolates.length, greaterThan(1), reason: '$isolates');
      }
    });

    test('a role taken from the user: 403 on every isolate', () async {
      _Actor user = await app.user('permjwt', roles: <String>['admin']);
      await warm(user, '/admin');
      await app.write('DELETE', '/u/user/${user.id}/roles/admin');
      for (http.DoxHttpClientResponse res in await user.hammer(
        '/admin',
        count: 20,
      )) {
        expect(res.statusCode, 403);
      }
    });

    test('a direct permission revoked: 403 on every isolate', () async {
      _Actor user = await app.user('permjwt', perms: <String>['edit posts']);
      await warm(user, '/edit');
      await app.write('DELETE', '/u/user/${user.id}/perms/edit%20posts');
      for (http.DoxHttpClientResponse res in await user.hammer(
        '/edit',
        count: 20,
      )) {
        expect(res.statusCode, 403);
      }
    });

    test(
      'syncRoles and a permission change of a role: every isolate',
      () async {
        String role = app.name('cache-role');
        String perm = app.name('cache-perm');
        await app.write('POST', '/roles/$role');
        await app.write('POST', '/perms/$perm');
        await app.write('POST', '/roles/$role/perms/$perm');
        _Actor user = await app.user('permjwt', roles: <String>[role]);
        await warm(user, '/ability/$perm');
        // the permission is taken from the role: the user is not changed
        await app.write('DELETE', '/roles/$role/perms/$perm');
        for (http.DoxHttpClientResponse res in await user.hammer(
          '/ability/$perm',
        )) {
          expect(app.json(res)['can'], false);
        }
        // and given back
        await app.write('POST', '/roles/$role/perms/$perm');
        for (http.DoxHttpClientResponse res in await user.hammer(
          '/ability/$perm',
        )) {
          expect(app.json(res)['can'], true);
        }
        // sync with nothing
        await app.write('PUT', '/roles/$role/perms', <String, dynamic>{
          'names': <String>[],
        });
        for (http.DoxHttpClientResponse res in await user.hammer(
          '/ability/$perm',
        )) {
          expect(app.json(res)['can'], false);
        }
      },
    );

    test('a role deleted: every isolate sees it', () async {
      String role = app.name('cache-gone');
      await app.write('POST', '/roles/$role');
      _Actor user = await app.user('permjwt', roles: <String>[role]);
      for (http.DoxHttpClientResponse res in await user.hammer('/role/$role')) {
        expect(app.json(res)['has'], true);
      }
      await app.write('DELETE', '/roles/$role');
      for (http.DoxHttpClientResponse res in await user.hammer(
        '/role/$role',
        count: 20,
      )) {
        expect(app.json(res)['has'], false);
      }
      expect((await app.info('user', user.id))['roles'], isEmpty);
    });

    test('a permission deleted (direct and through a role)', () async {
      String perm = app.name('cache-perm-gone');
      String viaRole = app.name('cache-perm-role');
      String role = app.name('cache-role-of-perm');
      await app.write('POST', '/perms/$perm');
      await app.write('POST', '/perms/$viaRole');
      await app.write('POST', '/roles/$role');
      await app.write('POST', '/roles/$role/perms/$viaRole');
      _Actor direct = await app.user('permjwt', perms: <String>[perm]);
      _Actor through = await app.user('permjwt', roles: <String>[role]);
      for (http.DoxHttpClientResponse res in await direct.hammer(
        '/ability/$perm',
      )) {
        expect(app.json(res)['can'], true);
      }
      for (http.DoxHttpClientResponse res in await through.hammer(
        '/ability/$viaRole',
      )) {
        expect(app.json(res)['can'], true);
      }
      await app.write('DELETE', '/perms/$perm');
      await app.write('DELETE', '/perms/$viaRole');
      for (http.DoxHttpClientResponse res in await direct.hammer(
        '/ability/$perm',
        count: 20,
      )) {
        expect(app.json(res)['can'], false);
      }
      for (http.DoxHttpClientResponse res in await through.hammer(
        '/ability/$viaRole',
        count: 20,
      )) {
        expect(app.json(res)['can'], false);
      }
    });

    test('a role given by SQL: forgetCachedUsers drops the user', () async {
      String role = app.name('cache-sql-add');
      await app.write('POST', '/roles/$role');
      _Actor user = await app.user('permjwt');
      await warm(user, '/ability/anything');
      for (http.DoxHttpClientResponse res in await user.hammer('/role/$role')) {
        expect(app.json(res)['has'], false);
      }
      await app.write('POST', '/u/user/${user.id}/sql-assign/$role');
      await app.write('POST', '/forget/$role');
      for (http.DoxHttpClientResponse res in await user.hammer(
        '/role/$role',
        count: 20,
      )) {
        expect(app.json(res)['has'], true);
      }
    });

    test('KNOWN GAP: a role taken away by SQL: forgetCachedUsers does '
        'not find the user', () async {
      // README: "await role.forgetCachedUsers() drops every user of the
      // role from the cache. Call it after you change the tables by hand".
      // It finds the users with a query on user_roles. The row is gone, so
      // the user is not found and stays in the cache until the ttl.
      String role = app.name('cache-sql');
      await app.write('POST', '/roles/$role');
      _Actor user = await app.user('permjwt', roles: <String>[role]);
      await warm(user, '/ability/anything');
      for (http.DoxHttpClientResponse res in await user.hammer('/role/$role')) {
        expect(app.json(res)['has'], true);
      }
      await app.write('POST', '/u/user/${user.id}/sql-unassign/$role');
      expect((await app.info('user', user.id))['roles'], isEmpty);
      await app.write('POST', '/forget/$role');
      List<http.DoxHttpClientResponse> after = await user.hammer(
        '/role/$role',
        count: 10,
      );
      expect(
        after.any((http.DoxHttpClientResponse r) => app.json(r)['has'] == true),
        true,
        reason: 'the user is still cached: forgetCachedUsers found no row',
      );
    });
  });

  group('JWT userCacheTtl with revocation off (permjwtnr)', () {
    test('the isolate of the change sees it, the others the ttl', () async {
      _Actor user = await app.user('permjwtnr', roles: <String>['admin']);
      Set<int> warmed = <int>{};
      for (http.DoxHttpClientResponse res in await user.hammer(
        '/role/admin',
        count: 30,
      )) {
        expect(app.json(res)['has'], true);
        warmed.add(app.json(res)['isolate'] as int);
      }
      Map<String, dynamic> done = await app.write(
        'DELETE',
        '/u/user/${user.id}/roles/admin',
      );
      int writer = done['isolate'] as int;
      if (Platform.isLinux) {
        expect(warmed.length, greaterThan(1), reason: '$warmed');
      }
      Set<int> fresh = <int>{};
      Set<int> stale = <int>{};
      for (http.DoxHttpClientResponse res in await user.hammer(
        '/role/admin',
        count: 30,
      )) {
        Map<String, dynamic> body = app.json(res);
        (body['has'] == true ? stale : fresh).add(body['isolate'] as int);
      }
      // README: with revocation off, only the isolate of the change loads
      // the user again. Every other isolate keeps the old user.
      expect(stale, isNot(contains(writer)), reason: 'the writer is fresh');
      expect(
        fresh.intersection(warmed).difference(<int>{writer}),
        isEmpty,
        reason: 'a warm isolate that did not write keeps the old user',
      );
      // a fresh model (login again does not help: the cache has the user)
      expect((await app.info('user', user.id))['roles'], isEmpty);
    });
  });
}

/// names that are not in the database, bad names
void _errorTests(_PermApp app) {
  group('errors', () {
    test('an unknown role or permission name is not a success', () async {
      _Actor user = await app.user('api');
      http.DoxHttpClientResponse role = await app.call(
        'POST',
        '/u/user/${user.id}/roles/no-such-role',
      );
      expect(role.statusCode, greaterThanOrEqualTo(400), reason: role.body);
      http.DoxHttpClientResponse perm = await app.call(
        'POST',
        '/u/user/${user.id}/perms/no-such-perm',
      );
      expect(perm.statusCode, greaterThanOrEqualTo(400), reason: perm.body);
      expect((await app.info('user', user.id))['roles'], isEmpty);
      // a check with an unknown name gives false
      expect((await user.get('/role/no-such-role')).statusCode, 200);
      expect(app.json(await user.get('/role/no-such-role'))['has'], false);
    });

    test('a sync with an unknown name changes nothing', () async {
      _Actor user = await app.user('api', roles: <String>['admin']);
      http.DoxHttpClientResponse res = await app.call(
        'PUT',
        '/u/user/${user.id}/roles',
        <String, dynamic>{
          'names': <String>['editor', 'no-such-role'],
        },
      );
      expect(res.statusCode, greaterThanOrEqualTo(400), reason: res.body);
      expect((await app.info('user', user.id))['roles'], <String>['admin']);
    });

    test('a name with a space at the start is refused', () async {
      http.DoxHttpClientResponse res = await app.call('POST', '/roles/%20bad');
      expect(res.statusCode, greaterThanOrEqualTo(400), reason: res.body);
    });

    test('a role name is exact: Admin and admin are two names', () async {
      await app.write('POST', '/roles/Admin');
      _Actor user = await app.user('api', roles: <String>['Admin']);
      expect(await user.status('/admin'), 403);
      expect(app.json(await user.get('/role/Admin'))['has'], true);
    });
  });
}

/// a policy with the name of a permission
void _policyTests(_PermApp app) {
  group('a policy ability with the name of a permission', () {
    test('the policy decides: the permission is not asked', () async {
      // `publish posts` is a permission and an ability of TagPolicy
      _Actor withPermission = await app.user(
        'api',
        perms: <String>['publish posts'],
      );
      _Actor without = await app.user('api');
      // the policy allows only the tag `ok`
      expect(await withPermission.status('/publish?tag=ok'), 200);
      expect(await without.status('/publish?tag=ok'), 200);
      // the policy denies: the permission does not help
      expect(await withPermission.status('/publish?tag=bad'), 403);
      expect(await without.status('/publish?tag=bad'), 403);
      http.DoxHttpClientResponse guest = await app.child.get(
        '/core/perm/api/publish?tag=ok',
      );
      expect(guest.statusCode, 401);
    });
  });
}
