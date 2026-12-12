import 'package:dox_core/dox_core.dart';
import 'package:dox_telescope/dox_telescope.dart';
import 'package:dox_test/config/env.dart';

/// dox_telescope: on with TELESCOPE_ENABLED=true. The tables are on the
/// default connection. The dashboard at /telescope opens in development
/// with no check; [authorize] keeps it closed in other environments.
TelescopeConfig telescopeConfig = TelescopeConfig(
  enabled: env.telescopeEnabled,
  authorize: canSeeTelescope,
  filter: env.telescopeProblemsOnly ? TelescopeConfig.onlyProblems : null,
  tag: runTag,
  filterBatch: env.telescopeErrorBatches ? hasException : null,
  flushInterval: Duration(milliseconds: env.telescopeFlushMs),
);

/// the tag `run:<value>` for a request with a `run` query value, so a
/// test can monitor one request
List<String> runTag(IncomingEntry entry) {
  Object? uri = entry.content['uri'];
  if (uri is! String) return const <String>[];
  String? run = Uri.parse(uri).queryParameters['run'];
  return run == null ? const <String>[] : <String>['run:$run'];
}

/// only on the machine of the developer
bool canSeeTelescope(DoxRequest req) =>
    env.appEnv == 'development' && req.ip() == '127.0.0.1';

/// true when one entry of the batch is an exception
bool hasException(List<IncomingEntry> batch) =>
    batch.any((IncomingEntry e) => e.type == EntryType.exception);
