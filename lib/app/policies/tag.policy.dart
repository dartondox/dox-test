import 'package:dox_auth/dox_auth.dart' show Policy;
import 'package:dox_test/app/models/tag/tag.model.dart';
import 'package:dox_test/app/models/user/user.model.dart';

/// A policy with an ability that has the name of a permission
/// (`publish posts`). Test of dox_permission: the policy decides, the
/// permission is not asked (test/e2e_permission.dart).
class TagPolicy extends Policy<User, Tag> {
  /// allowed only for the tag `ok`
  bool publish(User user, Tag tag) => tag.name == 'ok';

  @override
  Map<String, Function> get abilities => <String, Function>{
    'publish posts': publish,
  };
}
