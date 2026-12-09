import 'package:dox_auth/dox_auth.dart';
import 'package:dox_core/dox_core.dart';
import 'package:dox_orm/dox_orm.dart' show QueryBuilder;
import 'package:dox_permission/dox_permission.dart';
import 'package:dox_test/app/models/admin/admin.model.dart';
import 'package:dox_test/app/models/tag/tag.model.dart';
import 'package:dox_test/app/models/user/user.model.dart';

/// Routes for test/e2e_permission.dart (dox_permission). CoreRouter adds
/// them in the group `/perm`, so they all start with /core/perm. Plain
/// methods, so they need no container entry.
///
/// The set-up routes have no login: they are for the test only. The
/// routes under `/{guard}/...` are the ones that a real app has: a guard,
/// then `HasRole`, `Can` or a check in the handler.
class PermissionRoutes {
  /// every guard of the checks: JWT (`api`, `permjwt`, `permjwtnr`),
  /// session (`web`) and access tokens (`tokens`)
  static const List<String> guards = <String>[
    'api',
    'web',
    'tokens',
    'permjwt',
    'permjwtnr',
  ];

  void register() {
    Route.post('/seed', seed);
    Route.post('/roles/{name}', createRole);
    Route.delete('/roles/{name}', deleteRole);
    Route.post('/perms/{name}', createPermission);
    Route.delete('/perms/{name}', deletePermission);
    Route.put('/roles/{name}/perms', syncRolePermissions);
    Route.post('/roles/{name}/perms/{perm}', giveRolePermission);
    Route.delete('/roles/{name}/perms/{perm}', revokeRolePermission);
    Route.post('/forget/{name}', forgetRole);

    Route.post('/u/{type}/{id}/make', makeUser);
    Route.get('/u/{type}/{id}', info);
    Route.get('/u/{type}/{id}/rows', rows);
    Route.delete('/u/{type}/{id}', deleteUser);
    Route.post('/u/{type}/{id}/restore', restoreUser);
    Route.post('/u/{type}/{id}/roles/{role}', assignRole);
    Route.delete('/u/{type}/{id}/roles/{role}', removeRole);
    Route.put('/u/{type}/{id}/roles', syncRoles);
    Route.post('/u/{type}/{id}/perms/{perm}', givePermission);
    Route.delete('/u/{type}/{id}/perms/{perm}', revokePermission);
    Route.put('/u/{type}/{id}/perms', syncPermissions);
    Route.post('/u/{type}/{id}/rollback/{role}', rollback);
    Route.post('/u/{type}/{id}/sql-unassign/{role}', sqlUnassign);
    Route.post('/u/{type}/{id}/sql-assign/{role}', sqlAssign);

    Route.middleware(<dynamic>[const SessionMiddleware()], registerGuarded);
  }

  void registerGuarded() {
    /// the session of the `web` guard needs the session middleware
    Route.post('/login/{guard}', login);
    for (String guard in guards) {
      Route.group('/$guard', () => registerGuard(guard));
    }
  }

  void registerGuard(String guard) {
    List<dynamic> auth() => <dynamic>[AuthMiddleware(guard: guard)];
    Route.get('/admin', <dynamic>[...auth(), HasRole('admin'), ok]);
    Route.get('/staff', <dynamic>[
      ...auth(),
      HasRole.any(<String>['admin', 'editor']),
      ok,
    ]);
    Route.get('/edit', <dynamic>[...auth(), Can('edit posts'), ok]);
    Route.get('/checks', <dynamic>[...auth(), checks]);
    Route.get('/authorize', <dynamic>[...auth(), authorizeDelete]);
    Route.get('/publish', <dynamic>[...auth(), publish]);
    Route.get('/role/{name}', <dynamic>[...auth(), roleCheck]);
    Route.get('/ability/{name}', <dynamic>[...auth(), abilityCheck]);
  }

  // ---- the checks of a logged-in user -------------------------------

  Map<String, dynamic> ok(DoxRequest req) {
    return <String, dynamic>{
      'ok': true,
      'user': req.auth?.id(),
      'isolate': Dox().isolateId,
    };
  }

  /// req.can, req.cannot, req.hasRole, req.hasAnyRole, req.hasAllRoles
  Future<Map<String, dynamic>> checks(DoxRequest req) async {
    return <String, dynamic>{
      'can_edit': await req.can('edit posts'),
      'cannot_edit': await req.cannot('edit posts'),
      'can_unknown': await req.can('no such permission'),
      'admin': await req.hasRole('admin'),
      'any': await req.hasAnyRole(<String>['admin', 'editor']),
      'all': await req.hasAllRoles(<String>['admin', 'editor']),
      'isolate': Dox().isolateId,
    };
  }

  /// req.authorize: 401 for a guest, 403 without the permission
  Future<Map<String, dynamic>> authorizeDelete(DoxRequest req) async {
    await req.authorize('delete posts');
    return <String, dynamic>{'ok': true, 'isolate': Dox().isolateId};
  }

  /// The policy of Tag has the ability `publish posts`, the same name as
  /// a permission. The policy decides: `?tag=ok` is allowed for everyone,
  /// any other tag is denied, also for a user with the permission.
  Future<Map<String, dynamic>> publish(DoxRequest req) async {
    Tag tag = Tag()..name = '${req.input('tag')}';
    await req.authorize('publish posts', tag);
    return <String, dynamic>{'ok': true, 'isolate': Dox().isolateId};
  }

  Future<Map<String, dynamic>> roleCheck(DoxRequest req) async {
    return <String, dynamic>{
      'has': await req.hasRole(req.param['name']),
      'isolate': Dox().isolateId,
    };
  }

  Future<Map<String, dynamic>> abilityCheck(DoxRequest req) async {
    return <String, dynamic>{
      'can': await req.can(req.param['name']),
      'isolate': Dox().isolateId,
    };
  }

  // ---- set-up --------------------------------------------------------

  /// roles admin, editor, writer. editor has `edit posts`, writer has
  /// `delete posts`.
  Future<Map<String, dynamic>> seed(DoxRequest req) async {
    for (String name in <String>[
      'edit posts',
      'delete posts',
      'publish posts',
      'view reports',
    ]) {
      await Permission.findOrCreate(name);
    }
    for (String name in <String>['admin', 'editor', 'writer']) {
      await Role.findOrCreate(name);
    }
    await (await Role.findByName('editor'))
        .syncPermissions(<String>['edit posts']);
    await (await Role.findByName('writer'))
        .syncPermissions(<String>['delete posts']);
    return <String, dynamic>{'seeded': true};
  }

  /// A login for the guard: a token for JWT and access tokens, a session
  /// for `web`.
  Future<DoxResponse> login(DoxRequest req) async {
    String guard = req.param['guard'];
    Auth auth = Auth(guard: guard, ip: req.ip());
    Map<String, dynamic> credentials = <String, dynamic>{
      'email': req.input('email'),
      'password': req.input('password'),
    };
    if (guard == 'web') {
      bool done = await auth.attemptSession(req, credentials);
      return response(<String, dynamic>{'ok': done})
          .statusCode(done ? 200 : 401);
    }
    String? token = await auth.attempt(credentials);
    if (token == null) {
      return response(<String, dynamic>{'ok': false}).statusCode(401);
    }
    return response(<String, dynamic>{'ok': true, 'token': token});
  }

  Future<Map<String, dynamic>> createRole(DoxRequest req) async {
    Role role = await Role.findOrCreate(req.param['name']);
    return <String, dynamic>{'id': role.id};
  }

  Future<Map<String, dynamic>> deleteRole(DoxRequest req) async {
    Role role = await Role.findByName(req.param['name']);
    return <String, dynamic>{'deleted': await role.delete()};
  }

  Future<Map<String, dynamic>> createPermission(DoxRequest req) async {
    Permission permission = await Permission.findOrCreate(req.param['name']);
    return <String, dynamic>{'id': permission.id};
  }

  Future<Map<String, dynamic>> deletePermission(DoxRequest req) async {
    Permission permission = await Permission.findByName(req.param['name']);
    return <String, dynamic>{'deleted': await permission.delete()};
  }

  Future<Map<String, dynamic>> syncRolePermissions(DoxRequest req) async {
    Role role = await Role.findByName(req.param['name']);
    await role.syncPermissions(_names(req));
    return <String, dynamic>{'permissions': await role.permissionNames()};
  }

  Future<Map<String, dynamic>> giveRolePermission(DoxRequest req) async {
    Role role = await Role.findByName(req.param['name']);
    await role.givePermissionTo(req.param['perm']);
    return <String, dynamic>{'permissions': await role.permissionNames()};
  }

  Future<Map<String, dynamic>> revokeRolePermission(DoxRequest req) async {
    Role role = await Role.findByName(req.param['name']);
    await role.revokePermissionTo(req.param['perm']);
    return <String, dynamic>{'permissions': await role.permissionNames()};
  }

  Future<Map<String, dynamic>> forgetRole(DoxRequest req) async {
    Role role = await Role.findByName(req.param['name']);
    await role.forgetCachedUsers();
    return <String, dynamic>{'forgot': true};
  }

  // ---- users ---------------------------------------------------------

  /// the answer of a write: the isolate that did it
  Map<String, dynamic> _done() {
    return <String, dynamic>{'ok': true, 'isolate': Dox().isolateId};
  }

  List<String> _names(DoxRequest req) {
    return (req.input('names') as List<dynamic>).cast<String>();
  }

  int _id(DoxRequest req) => int.parse('${req.param['id']}');

  /// Loads the model of the type (`user` or `admin`). The model is a
  /// fresh one: it has no names kept.
  Future<HasRoles<dynamic>?> _subject(
    DoxRequest req, {
    bool trashed = false,
  }) async {
    int id = _id(req);
    if (req.param['type'] == 'admin') {
      return trashed
          ? await Admin().withTrash().find(id)
          : await Admin().find(id);
    }
    return await User().find(id);
  }

  Future<HasRoles<dynamic>> _need(DoxRequest req) async {
    HasRoles<dynamic>? subject = await _subject(req);
    if (subject == null) throw NotFoundHttpException();
    return subject;
  }

  /// A row with the id, made with SQL. A user gets the password
  /// `secret123`. An admin has soft deletes.
  Future<Map<String, dynamic>> makeUser(DoxRequest req) async {
    int id = _id(req);
    if (req.param['type'] == 'admin') {
      await QueryBuilder.table('admins')
          .create(<String, dynamic>{'id': id, 'name': 'Admin $id'});
    } else {
      await QueryBuilder.table('users').create(<String, dynamic>{
        'id': id,
        'name': 'Perm $id',
        'email': 'perm$id@mail.com',
        'password': Hash.make('secret123'),
      });
    }
    return <String, dynamic>{'id': id};
  }

  /// the names of a user, read from a fresh model
  Future<Map<String, dynamic>> info(DoxRequest req) async {
    HasRoles<dynamic>? subject = await _subject(req);
    if (subject == null) throw NotFoundHttpException();
    return <String, dynamic>{
      'roles': await subject.roleNames(),
      'permissions': await subject.permissionNames(),
      'direct_edit': await subject.hasDirectPermission('edit posts'),
      'isolate': Dox().isolateId,
    };
  }

  /// the raw rows of the user in the role and permission tables
  Future<Map<String, dynamic>> rows(DoxRequest req) async {
    String table = req.param['type'] == 'admin' ? 'admins' : 'users';
    int id = _id(req);
    List<Map<String, dynamic>> roles = await QueryBuilder.table('user_roles')
        .where('user_type', table)
        .where('user_id', id)
        .get();
    List<Map<String, dynamic>> permissions = await QueryBuilder.table(
      'user_permissions',
    ).where('user_type', table).where('user_id', id).get();
    return <String, dynamic>{
      'roles': roles.length,
      'permissions': permissions.length,
    };
  }

  /// `?mode=` model (default), `force` (forceDelete) or `query`
  /// (a query delete)
  Future<Map<String, dynamic>> deleteUser(DoxRequest req) async {
    String mode = '${req.input('mode') ?? 'model'}';
    int id = _id(req);
    bool admin = req.param['type'] == 'admin';
    if (mode == 'query') {
      int count = admin
          ? await Admin().where('id', id).forceDelete()
          : await User().where('id', id).delete();
      return <String, dynamic>{'deleted': count};
    }
    HasRoles<dynamic> subject = await _need(req);
    int count = mode == 'force'
        ? await subject.forceDelete()
        : await subject.delete();
    return <String, dynamic>{'deleted': count};
  }

  Future<Map<String, dynamic>> restoreUser(DoxRequest req) async {
    Admin? admin = await Admin().withTrash().find(_id(req));
    if (admin == null) throw NotFoundHttpException();
    return <String, dynamic>{'restored': await admin.restore()};
  }

  Future<Map<String, dynamic>> assignRole(DoxRequest req) async {
    await (await _need(req)).assignRole(req.param['role']);
    return _done();
  }

  Future<Map<String, dynamic>> removeRole(DoxRequest req) async {
    await (await _need(req)).removeRole(req.param['role']);
    return _done();
  }

  Future<Map<String, dynamic>> syncRoles(DoxRequest req) async {
    await (await _need(req)).syncRoles(_names(req));
    return _done();
  }

  Future<Map<String, dynamic>> givePermission(DoxRequest req) async {
    await (await _need(req)).givePermissionTo(req.param['perm']);
    return _done();
  }

  Future<Map<String, dynamic>> revokePermission(DoxRequest req) async {
    await (await _need(req)).revokePermissionTo(req.param['perm']);
    return _done();
  }

  Future<Map<String, dynamic>> syncPermissions(DoxRequest req) async {
    await (await _need(req)).syncPermissions(_names(req));
    return _done();
  }

  /// Takes the role from the user with SQL, not through the model. The
  /// ORM and the package do not see it: only `forgetCachedUsers` can.
  Future<Map<String, dynamic>> sqlUnassign(DoxRequest req) async {
    Role role = await Role.findByName(req.param['role']);
    String table = req.param['type'] == 'admin' ? 'admins' : 'users';
    int count = await QueryBuilder.table('user_roles')
        .where('user_type', table)
        .where('user_id', _id(req))
        .where('role_id', role.id)
        .delete();
    return <String, dynamic>{'deleted': count, 'isolate': Dox().isolateId};
  }

  /// Gives the role to the user with SQL, not through the model.
  Future<Map<String, dynamic>> sqlAssign(DoxRequest req) async {
    Role role = await Role.findByName(req.param['role']);
    String table = req.param['type'] == 'admin' ? 'admins' : 'users';
    await QueryBuilder.table('user_roles').create(<String, dynamic>{
      'user_type': table,
      'user_id': _id(req),
      'role_id': role.id,
    });
    return <String, dynamic>{'ok': true, 'isolate': Dox().isolateId};
  }

  /// Assigns the role in a transaction, reads it on the same model, then
  /// rolls back. `inside` is what the model said in the transaction,
  /// `after` is what the same model says after the rollback.
  Future<Map<String, dynamic>> rollback(DoxRequest req) async {
    HasRoles<dynamic> subject = await _need(req);
    String role = req.param['role'];
    bool before = await subject.hasRole(role);
    bool inside = false;
    try {
      await QueryBuilder.transaction<void>(() async {
        await subject.assignRole(role);
        inside = await subject.hasRole(role);
        throw StateError('rollback on purpose');
      });
    } on StateError {
      // the rollback
    }
    return <String, dynamic>{
      'before': before,
      'inside': inside,
      'after': await subject.hasRole(role),
    };
  }
}
