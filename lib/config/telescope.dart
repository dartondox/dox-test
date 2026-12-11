import 'package:dox_core/dox_core.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_test/config/env.dart';

/// dox_telescope: on with TELESCOPE_ENABLED=true. The tables are on the
/// default connection. The dashboard at /telescope opens in development
/// with no check; [authorize] keeps it closed in other environments.
TelescopeConfig telescopeConfig = TelescopeConfig(
  enabled: env.telescopeEnabled,
  authorize: canSeeTelescope,
);

/// only on the machine of the developer
bool canSeeTelescope(DoxRequest req) =>
    env.appEnv == 'development' && req.ip() == '127.0.0.1';
