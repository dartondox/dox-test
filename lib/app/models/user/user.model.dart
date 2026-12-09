import 'package:dox_mailer/dox_mailer.dart' show Address, Notifiable;
import 'package:dox_graphql/dox_graphql.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_permission/dox_permission.dart';
import 'package:dox_test/app/models/post/post.model.dart';
import 'package:dox_test/app/models/profile/profile.model.dart';

part 'user.model.g.dart';

/// One row in the `users` table.
/// Notifiable: `user.notify(AccountReady())` emails the user.
/// GraphQL: every field that gives a User needs a login. `password` is
/// in `hidden`, so it is not in the schema.
@DoxModel(table: 'users')
@GraphQL(guard: true)
@GraphQLAll()
@GraphQLFind()
class User extends UserGenerator with Notifiable, HasRoles<User> {
  /// Never send the password hash in a response.
  @override
  List<String> get hidden => <String>['password'];

  @Column()
  String? name;

  @Column()
  String? email;

  @Column()
  String? password;

  @Column(name: 'first_name')
  String? firstName;

  @Column(name: 'last_name')
  String? lastName;

  /// Not a column. Added to the JSON as `full_name`.
  @Computed()
  String? get fullName {
    if (firstName == null && lastName == null) {
      return null;
    }
    return <String?>[firstName, lastName].whereType<String>().join(' ');
  }

  /// Notifications by email go to the user's own address.
  @override
  Object? routeNotificationFor(String channel) {
    return channel == 'mail' ? Address(email!, name) : null;
  }

  @HasOne(Profile, foreignKey: 'user_id', localKey: 'id')
  Profile? profile;

  @HasMany(Post, foreignKey: 'user_id', localKey: 'id')
  List<Post> posts = <Post>[];
}
