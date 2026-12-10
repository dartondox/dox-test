import 'package:dox_permission/dox_permission.dart';

/// Sets up dox_permission in every isolate: the gate fallback that lets
/// `Can`, `req.can()` and `req.authorize()` check a permission name.
/// Dox finds every DoxProvider class in lib/.
class AppPermissionProvider extends PermissionProvider {}
