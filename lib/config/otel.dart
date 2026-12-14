import 'package:dox_otel/dox_otel.dart';
import 'package:dox_test/config/env.dart';

/// dox_otel: on with OTEL_ENABLED=true. It sends the traces to
/// OTEL_EXPORTER_OTLP_ENDPOINT (an OpenTelemetry Collector). The health check makes
/// no trace.
OtelConfig otelConfig = OtelConfig(
  enabled: env.otelEnabled,
  endpoint: env.otelExporterOtlpEndpoint,
  serviceName: env.appName,
  sampleRatio: env.otelSampleRatio,
  ignorePaths: <String>['/ping'],
  exportInterval: Duration(milliseconds: env.otelExportMs),
  protocol: OtelConfig.protocolFrom(env.otelExporterOtlpProtocol),
  // the e2e checks the Datadog log fields too
  datadogLogIds: true,
);
