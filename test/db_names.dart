import 'package:dox_test/config/env.dart';

/// What the database of this run (`DB_CONNECTION`) writes in SQL, in
/// telescope entries and in spans.
class DbNames {
  /// the name of the connection in lib/config/database.dart
  static String get connection => env.dbConnection.name;

  /// `db.system.name` of OpenTelemetry
  static String get otelSystem => switch (env.dbConnection) {
    DbConnection.postgres => 'postgresql',
    DbConnection.mysql => 'mysql',
    DbConnection.sqlite => 'sqlite',
  };

  /// [table] as the query builder quotes it
  static String quoted(String table) =>
      env.dbConnection == DbConnection.mysql ? '`$table`' : '"$table"';
}
