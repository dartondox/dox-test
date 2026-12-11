import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_test/config/telescope.dart';

/// Sets up dox_telescope in every isolate (and in the queue worker).
/// Dox finds every DoxProvider class in lib/.
class AppTelescopeProvider extends TelescopeProvider {
  AppTelescopeProvider() : super(telescopeConfig);
}
