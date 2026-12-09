// ignore_for_file: file_names
import 'package:dox_migration/dox_migration.dart';
import 'package:dox_permission/dox_permission.dart';

/// The roles and permissions tables of dox_permission.
class CreatePermissionTables extends Migration {
  @override
  Future<void> up(Schema schema) async {
    await PermissionTables.up(schema, usersTable: 'users');
  }

  @override
  Future<void> down(Schema schema) async {
    await PermissionTables.down(schema);
  }
}
