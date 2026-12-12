import 'package:dox_otel/dox_otel.dart';
import 'package:dox_test/config/otel.dart';

/// Sets up dox_otel in every isolate (and in the queue worker).
/// Dox finds every DoxProvider class in lib/.
class AppOtelProvider extends OtelProvider {
  AppOtelProvider() : super(otelConfig);
}
