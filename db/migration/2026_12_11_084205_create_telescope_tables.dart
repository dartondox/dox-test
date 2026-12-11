// ignore_for_file: file_names
import 'package:dox_migration/dox_migration.dart';
import 'package:dox_telescope/dox_telescope.dart';

/// The tables of dox_telescope.
class CreateTelescopeTables extends Migration {
  @override
  Future<void> up(Schema schema) async {
    await TelescopeTables.up(schema);
  }

  @override
  Future<void> down(Schema schema) async {
    await TelescopeTables.down(schema);
  }
}
