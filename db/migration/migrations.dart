// Made by `dox make:migration` and the `dox migration:*` commands.
// Do not edit, it is made again from the files in this folder.
import 'package:dox_migration/dox_migration.dart';

import '2024_01_01_000001_create_users_table.dart' as m1;
import '2024_01_01_000002_create_profiles_table.dart' as m2;
import '2024_01_01_000003_create_posts_table.dart' as m3;
import '2024_01_01_000004_create_comments_table.dart' as m4;
import '2024_01_01_000005_create_tags_table.dart' as m5;
import '2024_01_01_000006_add_names_to_users_table.dart' as m6;
import '2024_01_01_000007_create_queue_tables.dart' as m7;
import '2024_01_01_000008_add_views_to_posts_table.dart' as m8;
import '2024_01_02_000001_create_badges_tables.dart' as m9;
import '2026_11_03_112722_create_access_tokens_table.dart' as m10;
import '2026_11_13_000001_create_batches_and_cache_tables.dart' as m11;
import '2026_11_21_000001_create_e32y_items_table.dart' as m12;
import '2026_11_21_100000_create_gql_secrets_table.dart' as m13;
import '2026_12_10_064429_create_permission_tables.dart' as m14;
import '2026_12_10_064455_create_admins_table.dart' as m15;
import '2026_12_11_084205_create_telescope_tables.dart' as m16;

/// all Dart migrations of db/migration, sorted by name
final List<MigrationEntry> migrations = <MigrationEntry>[
  MigrationEntry('2024_01_01_000001_create_users_table', m1.CreateUsersTable()),
  MigrationEntry(
    '2024_01_01_000002_create_profiles_table',
    m2.CreateProfilesTable(),
  ),
  MigrationEntry('2024_01_01_000003_create_posts_table', m3.CreatePostsTable()),
  MigrationEntry(
    '2024_01_01_000004_create_comments_table',
    m4.CreateCommentsTable(),
  ),
  MigrationEntry('2024_01_01_000005_create_tags_table', m5.CreateTagsTable()),
  MigrationEntry(
    '2024_01_01_000006_add_names_to_users_table',
    m6.AddNamesToUsersTable(),
  ),
  MigrationEntry(
    '2024_01_01_000007_create_queue_tables',
    m7.CreateQueueTables(),
  ),
  MigrationEntry(
    '2024_01_01_000008_add_views_to_posts_table',
    m8.AddViewsToPostsTable(),
  ),
  MigrationEntry(
    '2024_01_02_000001_create_badges_tables',
    m9.CreateBadgesTables(),
  ),
  MigrationEntry(
    '2026_11_03_112722_create_access_tokens_table',
    m10.CreateAccessTokensTable(),
  ),
  MigrationEntry(
    '2026_11_13_000001_create_batches_and_cache_tables',
    m11.CreateBatchesAndCacheTables(),
  ),
  MigrationEntry(
    '2026_11_21_000001_create_e32y_items_table',
    m12.CreateE32yItemsTable(),
  ),
  MigrationEntry(
    '2026_11_21_100000_create_gql_secrets_table',
    m13.CreateGqlSecretsTable(),
  ),
  MigrationEntry(
    '2026_12_10_064429_create_permission_tables',
    m14.CreatePermissionTables(),
  ),
  MigrationEntry(
    '2026_12_10_064455_create_admins_table',
    m15.CreateAdminsTable(),
  ),
  MigrationEntry(
    '2026_12_11_084205_create_telescope_tables',
    m16.CreateTelescopeTables(),
  ),
];
