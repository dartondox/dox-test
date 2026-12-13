import 'package:dox_sentry/dox_sentry.dart';
import 'package:dox_test/config/sentry.dart';

/// Sets up dox_sentry in every isolate (and in the queue worker).
/// Dox finds every DoxProvider class in lib/.
class AppSentryProvider extends SentryProvider {
  AppSentryProvider() : super(sentryConfig);
}
