import 'package:dox_auth/dox_auth.dart' show Gate;
import 'package:dox_core/dox_core.dart';
import 'package:dox_test/app/models/tag/tag.model.dart';
import 'package:dox_test/app/policies/tag.policy.dart';

/// The policy of the dox_permission checks (test/e2e_permission.dart).
class PermissionPolicyProvider extends DoxProvider {
  @override
  void setup() {
    Gate.policy<Tag>(TagPolicy());
  }
}
