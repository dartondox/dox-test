import 'package:dox_sentry/dox_sentry.dart';

/// dox_sentry reads SENTRY_DSN, SENTRY_ENABLED, SENTRY_TRACES_SAMPLE_RATE
/// and the other SENTRY_* keys. It is off without SENTRY_DSN. The health
/// check makes no transaction.
SentryConfig sentryConfig = SentryConfig.fromEnv(
  ignorePaths: <String>['/ping'],
);
