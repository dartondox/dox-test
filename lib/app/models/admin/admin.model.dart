import 'package:dox_orm/dox_orm.dart';
import 'package:dox_permission/dox_permission.dart';

part 'admin.model.g.dart';

/// One row in the `admins` table. The second user type of the
/// dox_permission checks (test/e2e_permission.dart): it has soft deletes
/// and its own role rows.
@DoxModel(table: 'admins')
class Admin extends AdminGenerator with SoftDeletes<Admin>, HasRoles<Admin> {
  @override
  List<String> get fillable => <String>['name'];

  @Column()
  String? name;
}
