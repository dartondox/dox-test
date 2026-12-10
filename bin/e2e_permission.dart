import 'dart:io';

import 'package:dox_core/dox_core.dart';
import 'package:dox_test/bootstrap.dart';
import 'package:dox_test/config/app.dart';

/// The app server for the dox_permission checks of test/e2e_permission.dart.
/// The test starts it with `APP_PORT` and `APP_TOTAL_ISOLATE`, and
/// `APP_ISOLATE_GROUPS=true` for `CoreFlags.isolateGroups`. It uses the
/// database of the main test run, with no migrations. With
/// `isolateGroups`, each isolate runs this `main()` again.
void main() async {
  AppConfig old = appConfig;
  Dox().initialize(
    AppConfig(
      appKey: old.appKey,
      previousKeys: old.previousKeys,
      serverPort: old.serverPort,
      host: old.host,
      totalIsolate: old.totalIsolate,
      providers: old.providers,
      dtos: old.dtos,
      validationMessages: old.validationMessages,
      globalMiddleware: old.globalMiddleware,
      routers: old.routers,
      container: old.container,
      cors: old.cors,
      logger: old.logger,
      cache: old.cache,
      session: old.session,
      openApi: old.openApi,
      exceptionHandler: old.exceptionHandler,
      responseHandler: old.responseHandler,
      maxBodySize: old.maxBodySize,
      maxMultipartSize: old.maxMultipartSize,
      http2: old.http2,
      trustedProxies: old.trustedProxies,
      compress: old.compress,
      shutdownTimeout: old.shutdownTimeout,
      flags: CoreFlags(
        isolateGroups: Platform.environment['APP_ISOLATE_GROUPS'] == 'true',
      ),
      computeWorkers: old.computeWorkers,
      strict: old.strict,
    ),
  );
  await Dox().startServer(server: appServer);
}
