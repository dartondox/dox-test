import 'package:dox_core/dox_core.dart';

part 'env.g.dart';

/// postgres, mysql or sqlite
enum DbConnection { postgres, mysql, sqlite }

/// The env of the app, typed.
///
/// Each getter reads one key: `appPort` reads `APP_PORT`.
/// A getter body is the default. A nullable getter with no body is optional.
/// Any other getter with no body is required: the app stops when it is missing.
/// A shell variable wins over the `.env` file,
/// so `DB_CONNECTION=mysql dart test` works without editing `.env`.
/// Check it with `dox env:check`.
@DoxEnv()
abstract class AppEnv {
  /// Reads and checks every key once.
  static AppEnv load([EnvReader? reader]) {
    return _$AppEnv.load(reader);
  }

  String get appName => 'dox-test';

  /// development, local or production
  String get appEnv => 'development';

  /// Encrypts cookies and signs the JWT.
  String get appKey;

  int get appPort => 3100;

  /// One isolate: Socket.IO rooms work without a Redis adapter.
  int get appTotalIsolate => 1;

  String get appUrl => 'http://127.0.0.1:3100';

  /// The header value the /api/system routes need.
  String get apiKey;

  bool get logRequests => false;

  /// dox_telescope records the requests, queries, exceptions and jobs,
  /// and shows them at /telescope. Off by default: the main e2e run
  /// checks the app without it.
  bool get telescopeEnabled => false;

  /// keep only problems and monitored tags, like in production
  bool get telescopeProblemsOnly => false;

  /// how long entries wait in memory before they are written
  int get telescopeFlushMs => 1000;

  /// keep only the requests, jobs and tasks that had an exception
  bool get telescopeErrorBatches => false;

  /// dox_otel sends OpenTelemetry traces to [otelExporterOtlpEndpoint]. Off by
  /// default: the main e2e run checks the app without it.
  bool get otelEnabled => false;

  /// the base URL of the OTLP/HTTP receiver (`/v1/traces` is added),
  /// the key of dox_otel and of the OpenTelemetry SDKs
  String get otelExporterOtlpEndpoint => 'http://127.0.0.1:4318';

  /// the part of the new traces that is sampled, 0 to 1
  double get otelSampleRatio => 1.0;

  /// how long finished spans wait in memory before they are sent
  int get otelExportMs => 5000;

  /// http/protobuf (default) or http/json
  String? get otelExporterOtlpProtocol;

  /// dox_sentry sends errors, logs and traces to Sentry. Off until a DSN is set
  /// (or with SENTRY_ENABLED=false). The main e2e run checks the app without it.
  String? get sentryDsn;

  /// false turns dox_sentry off, also with a DSN
  bool get sentryEnabled => true;

  /// the part of the requests, jobs and tasks that make a transaction, 0 to 1
  double get sentryTracesSampleRate => 0;

  String get logLevel => 'info';

  /// Bigger JSON bodies get 413. Small on purpose, so it is easy to try.
  int get maxBodySize => 1024 * 1024;

  /// Bigger uploads get 413.
  int get maxMultipartSize => 5 * 1024 * 1024;

  /// Only these clients may set X-Forwarded-For and X-Forwarded-Proto.
  List<String> get trustedProxies => <String>['127.0.0.1', '::1'];

  DbConnection get dbConnection => DbConnection.postgres;

  /// Empty means the default of the driver.
  String? get dbHost;

  /// Empty means 5452 (postgres) or 3326 (mysql), the docker compose ports.
  int? get dbPort;
  String? get dbUsername;
  String? get dbPassword;
  String get dbName => 'dox_test';

  /// sqlite file. Empty means a file in the system temp folder.
  String? get dbDatabase;
  bool get dbDebug => false;

  /// memory, file or redis
  String get cacheStore => 'file';
  String get redisHost => '127.0.0.1';
  int get redisPort => 6459;

  /// local, memory or s3
  String get storageDisk => 'local';
  String get awsBucket => 'dox-test';
  String get awsDefaultRegion => 'us-east-1';
  String get awsAccessKeyId => 'minioadmin';
  String get awsSecretAccessKey => 'minioadmin';
  String get awsEndpoint => 'http://127.0.0.1:9110';

  bool get socketioEnabled => true;

  /// true: Socket.IO does not check the Origin header (a warning prints).
  bool get socketioOpenOrigin => false;

  /// The mailer of `Mail.send()`: smtp, failover or log.
  String get mailMailer => 'smtp';

  /// The SMTP server. The default is MailHog of docker compose.
  String get mailHost => '127.0.0.1';
  int get mailPort => 1125;

  /// the from address of every email
  String get mailFrom => 'hello@dox-test.dev';

  /// The Vite dev server for the Inertia pages, like http://localhost:5173.
  /// Empty means the built files in public/build.
  String? get viteDevServer;

  /// The cache store of the sessions. Only the multi isolate check of
  /// test/e2e_32x_patch.dart sets `memory`.
  String get sessionStore => 'redis';

  /// true: strict mode warnings of dox_core (see `StrictConfig`).
  bool get appStrict => false;

  /// true: the port also speaks HTTP/2 (h2c), for gRPC and
  /// test/e2e_33_http2_grpc.dart. HTTP/1.1 keeps working.
  bool get appHttp2 => true;
}

/// The env of the app. Read and checked once, on first use.
final AppEnv env = AppEnv.load();
