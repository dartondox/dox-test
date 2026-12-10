// ignore_for_file: file_names
import 'package:dox_migration/dox_migration.dart';

class CreateAdminsTable extends Migration {
  @override
  Future<void> up(Schema schema) async {
    await schema.create('admins', (Table table) {
      table.id();
      table.string('name');
      table.softDeletes();
      table.timestamps();
    });
  }

  @override
  Future<void> down(Schema schema) async {
    await schema.dropIfExists('admins');
  }
}
