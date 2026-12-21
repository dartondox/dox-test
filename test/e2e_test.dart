import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_core/dox_core.dart';
import 'package:dox_orm/dox_orm.dart' show QueryBuilder;
import 'package:dox_queue/dox_queue.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:dox_test/app/jobs/welcome_user.job.dart';
import 'package:dox_test/app/models/profile/profile.model.dart';
import 'package:dox_test/app/models/user/user.model.dart';
import 'package:dox_test/bootstrap.dart';
import 'package:dox_test/config/app.dart';
import 'package:dox_test/config/cache.dart';
import 'package:dox_test/config/env.dart';
import 'package:dox_test/config/schedule.dart';
import 'package:dox_test/constants/app_constants.dart';
import 'package:dox_test/generated/jobs.g.dart';
import 'package:dox_http_client/functions.dart' as http;
import 'package:test/test.dart';

import '../db/migration/migrations.dart';
import 'e2e_310_packages.dart';
import 'e2e_310b_packages.dart';
import 'e2e_orm.dart';
import 'e2e_round2.dart';
import 'e2e_310_orm.dart';
import 'e2e_310b_orm.dart';
import 'jobs_e2e.dart';
import 'e2e_core.dart';
import 'e2e_310_core.dart';
import 'e2e_310b_core.dart';
import 'e2e_32_orm.dart';
import 'e2e_32_packages.dart';
import 'e2e_32x_patch.dart';
import 'e2e_32y_patch.dart';
import 'e2e_33_http2_grpc.dart';
import 'e2e_33_mcp.dart';
import 'e2e_33_graphql.dart';
import 'e2e_pdfme.dart';
import 'e2e_permission.dart';
import 'e2e_otel.dart';
import 'e2e_sentry.dart';
import 'e2e_telescope.dart';

/// End to end checks. Starts the real server on a fresh database,
/// then calls every endpoint over HTTP and Socket.IO.
/// Tests run in order and share state (users, token, post ids).
void main() {
  Api api = Api();

  setUpAll(api.boot);
  tearDownAll(api.cleanUp);

  group('routing, middleware, cors', () {
    test('GET /ping works and global middleware adds a header', () async {
      http.DoxHttpClientResponse res = await api.get('/ping');
      expect(res.statusCode, 200);
      expect(res.body, 'pong');
      expect(res.headers[AppConstants.appHeader.toLowerCase()], 'dox-test');
    });

    test('CORS headers are sent', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/ping',
        headers: <String, String>{'Origin': 'x.com'},
      );
      expect(res.headers['access-control-allow-origin'], '*');
      expect(
        res.headers['access-control-allow-methods'],
        'GET,POST,PUT,PATCH,DELETE',
      );
    });

    test('Route.disabledCors removes CORS headers', () async {
      http.DoxHttpClientResponse res = await api.get('/no-cors');
      expect(res.body, 'no cors here');
      expect(res.headers['access-control-allow-origin'], isNull);
    });

    test('CORS preflight (OPTIONS) gets CORS headers', () async {
      http.DoxHttpClientResponse res = await api.send(
        'OPTIONS',
        '/api/posts',
        headers: <String, String>{
          'Origin': 'x.com',
          'Access-Control-Request-Method': 'POST',
        },
      );
      expect(res.statusCode, 204);
      expect(res.headers['access-control-allow-origin'], '*');
    });

    test('unknown route gives 404', () async {
      http.DoxHttpClientResponse res = await api.get('/api/nothing-here');
      expect(res.statusCode, 404);
    });

    test('route middleware blocks a missing api key (403)', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/api/system/env',
        withKey: false,
      );
      expect(res.statusCode, 403);
      expect(api.json(res)['message'], 'invalid api key');
    });
  });

  group('request handling', () {
    test('query string', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/api/system/query?a=1&b=two',
      );
      expect(res.statusCode, 200);
      Map<String, dynamic> body = api.json(res);
      expect(body['query'], <String, dynamic>{'a': '1', 'b': 'two'});
      expect(body['only'], <String, dynamic>{'a': '1'});
      expect(body['has_a'], true);
      expect(body['method'], 'GET');
    });

    test('JSON body', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/system/echo',
        <String, dynamic>{
          'name': 'dox',
          'list': <int>[1, 2],
        },
      );
      Map<String, dynamic> body = api.json(res);
      expect(body['is_json'], true);
      expect(body['body'], <String, dynamic>{
        'name': 'dox',
        'list': <int>[1, 2],
      });
    });

    test('form-data with file upload, then download it', () async {
      http.DoxHttpMultipartRequest req = http.DoxHttpMultipartRequest(
        'POST',
        api.uri('/api/files'),
      );
      req.fields['note'] = 'my note';
      req.files.add(
        http.DoxHttpMultipartFile.fromString(
          'file',
          'hello dox file',
          filename: 'hello.txt',
        ),
      );
      http.DoxHttpClientResponse res =
          await http.DoxHttpClientResponse.fromStream(await req.send());
      expect(res.statusCode, 201, reason: res.body);
      Map<String, dynamic> body = api.json(res);
      expect(body['note'], 'my note');
      expect(body['is_form_data'], true);
      expect(body['original_name'], 'hello.txt');
      expect(body['extension'], 'txt');
      expect(body['bytes'], 14);

      http.DoxHttpClientResponse file = await api.get(
        '/api/files/${body['name']}',
      );
      expect(file.statusCode, 200);
      expect(file.body, 'hello dox file');
      expect(file.headers['content-type'], startsWith('text/plain'));
    });

    test('uploaded file size_kb is the file size', () async {
      http.DoxHttpMultipartRequest req = http.DoxHttpMultipartRequest(
        'POST',
        api.uri('/api/files'),
      );
      req.fields['note'] = 'size';
      req.files.add(
        http.DoxHttpMultipartFile.fromBytes(
          'file',
          List<int>.filled(2048, 65),
          filename: 'a.txt',
        ),
      );
      http.DoxHttpClientResponse res =
          await http.DoxHttpClientResponse.fromStream(await req.send());
      expect(api.json(res)['size_kb'], 2);
    });

    test('missing file in form-data fails validation (422)', () async {
      http.DoxHttpMultipartRequest req = http.DoxHttpMultipartRequest(
        'POST',
        api.uri('/api/files'),
      );
      req.fields['note'] = 'no file';
      http.DoxHttpClientResponse res =
          await http.DoxHttpClientResponse.fromStream(await req.send());
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{'file': 'The file is required'});
    });

    test('DTO file: text instead of a file, missing note (422)', () async {
      http.DoxHttpMultipartRequest req = http.DoxHttpMultipartRequest(
        'POST',
        api.uri('/api/files'),
      );
      req.fields['file'] = 'just text';
      http.DoxHttpClientResponse res =
          await http.DoxHttpClientResponse.fromStream(await req.send());
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'file': 'The file must be a file',
        'note': 'The note is required',
      });
    });

    test('DTO @MaxSize: a file over 1MB gives 422', () async {
      http.DoxHttpClientResponse res = await api.uploadBytes(
        '/api/files',
        'file',
        List<int>.filled(1024 * 1024 + 1, 65),
        'big.txt',
        fields: <String, String>{'note': 'big'},
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'file': 'The file may not be larger than 1MB',
      });
    });

    test('DTO @Image: a png passes, a text file and a big png fail', () async {
      http.DoxHttpClientResponse ok = await api.uploadBytes(
        '/api/files/avatar',
        'avatar',
        Api.tinyPng,
        'me.png',
      );
      expect(ok.statusCode, 201, reason: ok.body);
      expect(api.json(ok)['extension'], 'png');

      http.DoxHttpClientResponse text = await api.uploadBytes(
        '/api/files/avatar',
        'avatar',
        utf8.encode('not an image'),
        'fake.png',
      );
      expect(text.statusCode, 422);
      expect(api.json(text), <String, dynamic>{
        'avatar': 'The avatar must be an image',
      });

      http.DoxHttpClientResponse big = await api.uploadBytes(
        '/api/files/avatar',
        'avatar',
        <int>[...Api.tinyPng, ...List<int>.filled(70 * 1024, 0)],
        'big.png',
      );
      expect(big.statusCode, 422);
      expect(api.json(big), <String, dynamic>{
        'avatar': 'The avatar may not be larger than 64KB',
      });
    });
  });

  group('auth + DTO validation', () {
    test('register: missing keys use the @Dto(messages:) text (422)', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/auth/register',
        <String, dynamic>{'email': 'ann@mail.com', 'name': '   '},
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'name': 'name is missing',
        'password': 'password is missing',
        'password_confirmation': 'password_confirmation is missing',
      });
    });

    test('register: @Length, @Email, @MinLength (422)', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/auth/register',
        <String, dynamic>{
          'name': 'A',
          'email': 'not-an-email',
          'password': '123',
          'password_confirmation': '123',
        },
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'name': 'The name must be between 2 and 100 characters',
        'email': 'The email is not a valid email',
        'password': 'The password must be at least 6 characters',
      });
    });

    test('register: JSON is strict, "name": 5 is not a string (422)', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/auth/register',
        <String, dynamic>{
          'name': 5,
          'email': 'a@mail.com',
          'password': 'secret123',
          'password_confirmation': 'secret123',
        },
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'name': 'The name must be a string',
      });
    });

    test('register: validate() checks password_confirmation (422)', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/auth/register',
        <String, dynamic>{
          'name': 'Ann',
          'email': 'ann@mail.com',
          'password': 'secret123',
          'password_confirmation': 'secret999',
        },
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'password_confirmation': 'The passwords do not match',
      });
    });

    test('a JSON body that is not an object gives _root (422)', () async {
      http.DoxHttpClientResponse res = await api.postRaw(
        '/api/auth/register',
        '[1, 2]',
      );
      expect(res.statusCode, 422);
      expect(api.json(res), contains('_root'));
    });

    test('register passes (201, serializer hides password)', () async {
      for (String name in <String>['Alice', 'Bob', 'Carol']) {
        http.DoxHttpClientResponse res = await api.post(
          '/api/auth/register',
          <String, dynamic>{
            'name': name,
            'email': '${name.toLowerCase()}@mail.com',
            'password': 'secret123',
            'password_confirmation': 'secret123',
          },
        );
        expect(res.statusCode, 201, reason: res.body);
        Map<String, dynamic> user = api.json(res);
        expect(user['name'], name);
        expect(user.containsKey('password'), false);
        api.userIds[name] = user['id'];
      }
    });

    test(
      'register with a used email fails: @Unique after @Lowercase',
      () async {
        for (String email in <String>['alice@mail.com', ' ALICE@Mail.com ']) {
          http.DoxHttpClientResponse res = await api.post(
            '/api/auth/register',
            <String, dynamic>{
              'name': 'Alice',
              'email': email,
              'password': 'secret123',
              'password_confirmation': 'secret123',
            },
          );
          expect(res.statusCode, 422, reason: email);
          expect(api.json(res), <String, dynamic>{
            'email': 'The email has already been taken',
          });
        }
      },
    );

    test('login with wrong password gives 401', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/auth/login',
        <String, dynamic>{'email': 'alice@mail.com', 'password': 'wrong'},
      );
      expect(res.statusCode, 401);
    });

    test('login works for Alice and Bob', () async {
      for (String name in <String>['Alice', 'Bob']) {
        http.DoxHttpClientResponse res = await api.post(
          '/api/auth/login',
          <String, dynamic>{
            'email': '${name.toLowerCase()}@mail.com',
            'password': 'secret123',
          },
        );
        expect(res.statusCode, 200, reason: res.body);
        Map<String, dynamic> body = api.json(res);
        expect(body['token'], isA<String>());
        expect(body['user']['email'], '${name.toLowerCase()}@mail.com');
        expect(
          (body['user'] as Map<String, dynamic>).containsKey('password'),
          false,
        );
        api.tokens[name] = body['token'];
      }
    });

    test('protected route without token gives 401', () async {
      http.DoxHttpClientResponse res = await api.get('/api/auth/me');
      expect(res.statusCode, 401);
    });

    test('protected route gives the current user', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/api/auth/me',
        token: 'Alice',
      );
      expect(res.statusCode, 200, reason: res.body);
      expect(api.json(res)['name'], 'Alice');
    });

    test('update user: @Unique ignoreParam skips your own row', () async {
      int alice = api.userIds['Alice']!;
      http.DoxHttpClientResponse same = await api.put(
        '/api/users/$alice',
        <String, dynamic>{'name': 'Alice', 'email': 'ALICE@mail.com'},
        token: 'Alice',
      );
      expect(same.statusCode, 200, reason: same.body);
      expect(api.json(same)['email'], 'alice@mail.com');

      http.DoxHttpClientResponse taken = await api.put(
        '/api/users/$alice',
        <String, dynamic>{'name': 'Alice', 'email': 'bob@mail.com'},
        token: 'Alice',
      );
      expect(taken.statusCode, 422);
      expect(api.json(taken), <String, dynamic>{
        'email': 'The email has already been taken',
      });
    });

    test('update user: another user gives 403, bad id gives 404', () async {
      int alice = api.userIds['Alice']!;
      Map<String, dynamic> body = <String, dynamic>{
        'name': 'Bob',
        'email': 'free@mail.com',
      };
      http.DoxHttpClientResponse other = await api.put(
        '/api/users/$alice',
        body,
        token: 'Bob',
      );
      expect(other.statusCode, 403);
      http.DoxHttpClientResponse bad = await api.put(
        '/api/users/abc',
        body,
        token: 'Bob',
      );
      expect(bad.statusCode, 404);
    });
  });

  group('ORM: CRUD, relations, soft delete', () {
    test('create posts with tags (DTO + manyToMany pivot)', () async {
      List<List<dynamic>> rows = <List<dynamic>>[
        <dynamic>[
          'Alice',
          'Dart tips',
          'published',
          <String>['dart', 'tips'],
        ],
        <dynamic>[
          'Alice',
          'Draft post',
          'draft',
          <String>['dart'],
        ],
        <dynamic>[
          'Bob',
          'Bob first',
          'published',
          <String>['life'],
        ],
      ];
      for (List<dynamic> row in rows) {
        http.DoxHttpClientResponse res = await api.post(
          '/api/posts',
          <String, dynamic>{
            'title': row[1],
            'body': 'body of ${row[1]}',
            'status': row[2],
            'tags': row[3],
          },
          token: row[0],
        );
        expect(res.statusCode, 201, reason: res.body);
        Map<String, dynamic> post = api.json(res);
        expect(post['title'], row[1]);
        expect(post['author']['name'], row[0]);
        expect(api.names(post['tags']), unorderedEquals(row[3]));
        api.postIds[row[1]] = post['id'];
      }
    });

    test('create post fails validation (422)', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/posts',
        <String, dynamic>{'status': 'unknown'},
        token: 'Alice',
      );
      expect(res.statusCode, 422);
      Map<String, dynamic> errors = api.json(res);
      expect(errors.keys, unorderedEquals(<String>['title', 'body', 'status']));
      expect(errors['title'], 'The title is required');
      expect(errors['status'], startsWith('The selected status is invalid'));
    });

    test(
      'post tags: custom @Slug rule, @MaxItems, @Trim + @Lowercase',
      () async {
        Map<String, dynamic> post = <String, dynamic>{
          'title': 't',
          'body': 'b',
        };
        http.DoxHttpClientResponse slug = await api.post(
          '/api/posts',
          <String, dynamic>{
            ...post,
            'tags': <String>['ok', 'not a slug'],
          },
          token: 'Alice',
        );
        expect(slug.statusCode, 422);
        expect(api.json(slug), <String, dynamic>{
          'tags.1': 'The tags must be a slug, like dart-tips',
        });

        http.DoxHttpClientResponse many = await api.post(
          '/api/posts',
          <String, dynamic>{
            ...post,
            'tags': <String>['a', 'b', 'c', 'd', 'e', 'f'],
          },
          token: 'Alice',
        );
        expect(many.statusCode, 422);
        expect(api.json(many), <String, dynamic>{
          'tags': 'The tags may not have more than 5 items',
        });
      },
    );

    test('optional field (status) can be left out', () async {
      int id = api.postIds['Draft post']!;
      http.DoxHttpClientResponse res = await api.put(
        '/api/posts/$id',
        <String, dynamic>{'title': 'Draft post', 'body': 'b'},
        token: 'Alice',
      );
      expect(res.statusCode, 200, reason: res.body);
      expect(api.json(res)['status'], 'draft');
    });

    test('create post without token gives 401', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/posts',
        <String, dynamic>{'title': 't', 'body': 'b'},
      );
      expect(res.statusCode, 401);
    });

    test('show post: belongsTo, hasMany, manyToMany', () async {
      int id = api.postIds['Dart tips']!;
      http.DoxHttpClientResponse res = await api.get('/api/posts/$id');
      expect(res.statusCode, 200, reason: res.body);
      Map<String, dynamic> post = api.json(res);
      expect(post['author']['name'], 'Alice');
      expect(post['comments'], isEmpty);
      expect(
        api.names(post['tags']),
        unorderedEquals(<String>['dart', 'tips']),
      );
    });

    test('serializer response', () async {
      int id = api.postIds['Dart tips']!;
      http.DoxHttpClientResponse res = await api.get('/api/posts/$id/summary');
      expect(api.json(res), <String, dynamic>{
        'id': id,
        'title': 'Dart tips',
        'status': 'published',
        'author': 'Alice',
        'tags': unorderedEquals(<String>['dart', 'tips']),
      });
    });

    test('views: post.increment() changes the row and the field', () async {
      int id = api.postIds['Dart tips']!;
      expect(api.json(await api.get('/api/posts/$id'))['views'], 0);

      /// the response is the model after increment(), not read again
      for (int views = 1; views <= 2; views++) {
        http.DoxHttpClientResponse res = await api.post(
          '/api/posts/$id/views',
          <String, dynamic>{},
        );
        expect(res.statusCode, 200, reason: res.body);
        expect(api.json(res)['views'], views);
      }
      expect(api.json(await api.get('/api/posts/$id'))['views'], 2);

      http.DoxHttpClientResponse missing = await api.post(
        '/api/posts/99999/views',
        <String, dynamic>{},
      );
      expect(missing.statusCode, 404);
    });

    test('missing post gives 404', () async {
      http.DoxHttpClientResponse res = await api.get('/api/posts/99999');
      expect(res.statusCode, 404);
      expect(jsonDecode(res.body), <String, dynamic>{
        'code': 'not_found',
        'message': 'post not found',
      });
    });

    test('update post (owner) and replace tags', () async {
      int id = api.postIds['Draft post']!;
      http.DoxHttpClientResponse res = await api.put(
        '/api/posts/$id',
        <String, dynamic>{
          'title': '  Draft post v2  ',
          'body': 'new body',
          'status': 'draft',
          'tags': <String>[' NEWS '],
        },
        token: 'Alice',
      );
      expect(res.statusCode, 200, reason: res.body);
      Map<String, dynamic> post = api.json(res);
      expect(post['title'], 'Draft post v2');
      expect(post['body'], 'new body');
      expect(api.names(post['tags']), <String>['news']);
    });

    test('update post of another user gives 403', () async {
      int id = api.postIds['Dart tips']!;
      http.DoxHttpClientResponse res = await api.put(
        '/api/posts/$id',
        <String, dynamic>{'title': 'x', 'body': 'y', 'status': 'draft'},
        token: 'Bob',
      );
      expect(res.statusCode, 403);
    });

    test('comments: create, eager user, two route params', () async {
      int id = api.postIds['Dart tips']!;
      http.DoxHttpClientResponse res = await api.post(
        '/api/posts/$id/comments',
        <String, dynamic>{'body': 'Nice post'},
        token: 'Bob',
      );
      expect(res.statusCode, 201, reason: res.body);
      Map<String, dynamic> comment = api.json(res);
      expect(comment['body'], 'Nice post');
      expect(comment['user']['name'], 'Bob');

      http.DoxHttpClientResponse one = await api.get(
        '/api/posts/$id/comments/${comment['id']}',
      );
      expect(one.statusCode, 200, reason: one.body);
      expect(api.json(one)['id'], comment['id']);

      http.DoxHttpClientResponse post = await api.get('/api/posts/$id');
      List<dynamic> comments = api.json(post)['comments'];
      expect(comments.length, 1);
      expect(comments.first['body'], 'Nice post');
    });

    test('comment with an empty body gives 422', () async {
      int id = api.postIds['Dart tips']!;
      http.DoxHttpClientResponse res = await api.post(
        '/api/posts/$id/comments',
        <String, dynamic>{'body': '   '},
        token: 'Bob',
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{'body': 'The body is required'});
    });

    test('typed path params: /posts/abc gives 404', () async {
      expect((await api.get('/api/posts/abc')).statusCode, 404);
      expect((await api.get('/api/posts/4.5')).statusCode, 404);
      expect((await api.get('/api/posts/1/comments/x')).statusCode, 404);
    });

    test('comment on a missing post gives 404', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/posts/99999/comments',
        <String, dynamic>{'body': 'x'},
        token: 'Bob',
      );
      expect(res.statusCode, 404);
    });

    test('list posts: pagination, orderBy desc, whereIn', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/api/posts?page=1&per_page=2',
      );
      expect(res.statusCode, 200, reason: res.body);
      Map<String, dynamic> page = api.json(res);
      expect(page['total'], 3);
      expect(page['per_page'], 2);
      expect(page['last_page'], 2);
      expect(page['current_page'], 1);
      List<dynamic> data = page['data'];
      expect(data.length, 2);
      expect(data.first['title'], 'Bob first');
      expect(data.first['author']['name'], 'Bob');

      http.DoxHttpClientResponse page2 = await api.get(
        '/api/posts?page=2&per_page=2',
      );
      expect((api.json(page2)['data'] as List<dynamic>).length, 1);

      http.DoxHttpClientResponse published = await api.get(
        '/api/posts?status=published',
      );
      expect(api.json(published)['total'], 2);
    });

    test('list posts: query DTO with enum list and @Exists', () async {
      http.DoxHttpClientResponse both = await api.get(
        '/api/posts?status=draft&status=published',
      );
      expect(api.json(both)['total'], 3);

      http.DoxHttpClientResponse bob = await api.get(
        '/api/posts?author_id=${api.userIds['Bob']}',
      );
      expect(bob.statusCode, 200, reason: bob.body);
      expect(api.titles(api.json(bob)['data']), <String>['Bob first']);

      http.DoxHttpClientResponse nobody = await api.get(
        '/api/posts?author_id=99999',
      );
      expect(nobody.statusCode, 422);
      expect(api.json(nobody), <String, dynamic>{
        'author_id': 'The selected author_id is invalid',
      });

      http.DoxHttpClientResponse bad = await api.get(
        '/api/posts?status=nope&per_page=abc',
      );
      expect(bad.statusCode, 422);
      Map<String, dynamic> errors = api.json(bad);
      expect(errors['per_page'], 'The per_page must be an integer');
      expect(errors['status.0'], startsWith('The selected status is invalid'));
    });

    test('tag side of manyToMany', () async {
      http.DoxHttpClientResponse res = await api.get('/api/tags/dart/posts');
      expect(res.statusCode, 200, reason: res.body);
      expect(api.titles(api.json(res)['posts']), <String>['Dart tips']);
    });

    test('users: where/orWhere search, pagination, count', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/api/users?search=%20bo%20&page=1&per_page=10',
      );
      expect(res.statusCode, 200, reason: res.body);
      Map<String, dynamic> page = api.json(res);
      expect(page['total'], 1);
      expect(page['data'].first['name'], 'Bob');

      http.DoxHttpClientResponse all = await api.get('/api/users?per_page=2');
      expect(api.json(all)['total'], 3);
      expect((api.json(all)['data'] as List<dynamic>).length, 2);
    });

    test('users list: defaults, @Min, @Max, integer (422)', () async {
      http.DoxHttpClientResponse plain = await api.get('/api/users');
      expect(plain.statusCode, 200, reason: plain.body);
      expect(api.json(plain)['per_page'], AppConstants.defaultPerPage);

      http.DoxHttpClientResponse bad = await api.get(
        '/api/users?page=0&per_page=101',
      );
      expect(bad.statusCode, 422);
      expect(api.json(bad), <String, dynamic>{
        'page': 'The page must be greater than or equal 1',
        'per_page': 'The per_page must be less than or equal 100',
      });

      http.DoxHttpClientResponse text = await api.get('/api/users?page=abc');
      expect(api.json(text), <String, dynamic>{
        'page': 'The page must be an integer',
      });
    });

    test('hasOne profile: create, then show user with relations', () async {
      http.DoxHttpClientResponse res = await api.put(
        '/api/auth/me/profile',
        <String, dynamic>{'bio': 'I write Dart', 'website': 'https://a.dev'},
        token: 'Alice',
      );
      expect(res.statusCode, 200, reason: res.body);
      Map<String, dynamic> profile = api.json(res);
      expect(profile['bio'], 'I write Dart');
      expect(profile['user']['name'], 'Alice');

      http.DoxHttpClientResponse user = await api.get(
        '/api/users/${api.userIds['Alice']}',
      );
      Map<String, dynamic> body = api.json(user);
      expect(body['profile']['website'], 'https://a.dev');
      expect(
        api.titles(body['posts']),
        unorderedEquals(<String>['Dart tips', 'Draft post v2']),
      );
      expect(body.containsKey('password'), false);
    });

    test('profile: @Url fails (422)', () async {
      http.DoxHttpClientResponse res = await api.put(
        '/api/auth/me/profile',
        <String, dynamic>{'website': 'a.dev'},
        token: 'Alice',
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'website': 'The website must be a url',
      });
    });

    test('profile PATCH: Maybe<T> knows missing from null', () async {
      http.DoxHttpClientResponse clear = await api.patch(
        '/api/auth/me/profile',
        <String, dynamic>{'bio': null},
        token: 'Alice',
      );
      expect(clear.statusCode, 200, reason: clear.body);
      expect(api.json(clear)['bio'], isNull);
      expect(api.json(clear)['website'], 'https://a.dev');

      http.DoxHttpClientResponse set = await api.patch(
        '/api/auth/me/profile',
        <String, dynamic>{'bio': 'Back again'},
        token: 'Alice',
      );
      expect(api.json(set)['bio'], 'Back again');
      expect(api.json(set)['website'], 'https://a.dev');

      http.DoxHttpClientResponse bad = await api.patch(
        '/api/auth/me/profile',
        <String, dynamic>{'website': 'nope'},
        token: 'Alice',
      );
      expect(bad.statusCode, 422);
      expect(api.json(bad), <String, dynamic>{
        'website': 'The website must be a url',
      });
    });

    test('missing user gives 404, /users/abc gives 404', () async {
      http.DoxHttpClientResponse res = await api.get('/api/users/99999');
      expect(res.statusCode, 404);
      expect((await api.get('/api/users/abc')).statusCode, 404);
    });

    test('stats: count, join + groupBy, cached', () async {
      http.DoxHttpClientResponse res = await api.get('/api/posts/stats');
      expect(res.statusCode, 200, reason: res.body);
      Map<String, dynamic> stats = api.json(res);
      expect(stats['cached'], false);
      expect(stats['total'], 3);
      expect(stats['published'], 2);
      expect(api.authorTotals(stats['per_author']), <String, int>{
        'Alice': 2,
        'Bob': 1,
      });

      http.DoxHttpClientResponse again = await api.get('/api/posts/stats');
      expect(api.json(again)['cached'], true);
    });

    test('soft delete: hidden from list, shown in trashed', () async {
      int id = api.postIds['Bob first']!;
      http.DoxHttpClientResponse del = await api.delete(
        '/api/posts/$id',
        token: 'Bob',
      );
      expect(del.statusCode, 200, reason: del.body);

      expect((await api.get('/api/posts/$id')).statusCode, 404);
      expect(api.json(await api.get('/api/posts?page=1&limit=10'))['total'], 2);

      http.DoxHttpClientResponse trashed = await api.get('/api/posts/trashed');
      List<dynamic> rows = api.json(trashed);
      expect(api.titles(rows), <String>['Bob first']);
      expect(rows.first['deleted_at'], isNotNull);

      http.DoxHttpClientResponse stats = await api.get('/api/posts/stats');
      expect(api.json(stats)['cached'], false);
      expect(api.json(stats)['total'], 2);
    });
  });

  group('responses and core tools', () {
    test('custom status code and header', () async {
      http.DoxHttpClientResponse res = await api.get('/api/system/teapot');
      expect(res.statusCode, 418);
      expect(res.headers['x-custom'], 'yes');
      expect(api.json(res)['message'], 'I am a teapot');
    });

    test('unhandled error gives 500', () async {
      http.DoxHttpClientResponse res = await api.get('/api/system/crash');
      expect(res.statusCode, 500);
      expect(res.body, contains('boom'));
    });

    test('cookie is set (encrypted) and read back (decrypted)', () async {
      http.DoxHttpClientResponse res = await api.get('/api/system/cookie');
      String setCookie = res.headers['set-cookie'] ?? '';
      expect(setCookie, startsWith('${AppConstants.themeCookie}='));
      String value = setCookie.split(';').first.split('=').sublist(1).join('=');
      expect(value, isNot('dark'), reason: 'cookie should be encrypted');

      http.DoxHttpClientResponse read = await api.get(
        '/api/system/cookie/read',
        headers: <String, String>{
          'Cookie': '${AppConstants.themeCookie}=$value',
        },
      );
      expect(api.json(read)['theme'], 'dark');
    });

    test('env', () async {
      http.DoxHttpClientResponse res = await api.get('/api/system/env');
      expect(api.json(res), <String, dynamic>{
        'app_name': 'dox-test',
        'app_port': env.appPort,
        'missing_with_default': 'fallback',
      });
    });

    test('hashing', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/system/hash',
        <String, dynamic>{'password': 'pw123'},
      );
      Map<String, dynamic> body = api.json(res);
      expect(body['hash'], startsWith(r'$2'));
      expect(body['verified'], true);
      expect(body['wrong_verified'], false);

      http.DoxHttpClientResponse missing = await api.post(
        '/api/system/hash',
        <String, dynamic>{},
      );
      expect(missing.statusCode, 422);
      expect(api.json(missing), <String, dynamic>{
        'password': 'The password is required',
      });
    });

    test('IoC container keeps one service instance', () async {
      int first = api.json(await api.get('/api/system/container'))['calls'];
      int second = api.json(await api.get('/api/system/container'))['calls'];
      expect(second, first + 1);
    });

    test('cache: put, get, has, forget', () async {
      Cache cache = Cache();
      await cache.put('greeting', 'hello');
      expect(await cache.get('greeting'), 'hello');
      expect(await cache.has('greeting'), true);
      await cache.forget('greeting');
      expect(await cache.has('greeting'), false);
    });
  });

  group('ORM: computed values, observers, transactions, whereNotIn', () {
    test('@Computed full_name and observer lowercases the email', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/auth/register',
        <String, dynamic>{
          'name': 'Dave',
          'first_name': 'Dave',
          'last_name': 'Grohl',
          'email': 'Dave@Mail.COM',
          'password': 'secret123',
          'password_confirmation': 'secret123',
        },
      );
      expect(res.statusCode, 201, reason: res.body);
      Map<String, dynamic> user = api.json(res);
      expect(user['email'], 'dave@mail.com');
      expect(user['full_name'], 'Dave Grohl');

      http.DoxHttpClientResponse show = await api.get(
        '/api/users/${user['id']}',
      );
      Map<String, dynamic> body = api.json(show);
      expect(body['first_name'], 'Dave');
      expect(body['full_name'], 'Dave Grohl');
      expect(body.containsKey('password'), false);
    });

    test('login works with the lower case email', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/auth/login',
        <String, dynamic>{'email': 'dave@mail.com', 'password': 'secret123'},
      );
      expect(res.statusCode, 200, reason: res.body);
      expect(api.json(res)['user']['full_name'], 'Dave Grohl');
    });

    test('transaction rolls back when it throws', () async {
      int before = api.json(await api.get('/api/tags?limit=100')).length;
      http.DoxHttpClientResponse res = await api.post(
        '/api/tags',
        <String, dynamic>{
          'names': <String>['alpha', 'beta'],
          'fail': true,
        },
      );
      expect(res.statusCode, 200, reason: res.body);
      expect(api.json(res), <String, dynamic>{'saved': false, 'total': before});
    });

    test('transaction commits; DTO trims and lowercases', () async {
      int before = api.json(await api.get('/api/tags?limit=100')).length;
      http.DoxHttpClientResponse res = await api.post(
        '/api/tags',
        <String, dynamic>{
          'names': <String>[' Alpha ', 'BETA'],
        },
      );
      expect(api.json(res), <String, dynamic>{
        'saved': true,
        'total': before + 2,
      });
      http.DoxHttpClientResponse list = await api.get('/api/tags?limit=100');
      expect(api.names(api.json(list)), containsAll(<String>['alpha', 'beta']));
    });

    test('whereNotIn and limit from a coerced query', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/api/tags?limit=100&except=alpha,dart',
      );
      List<String> names = api.names(api.json(res));
      expect(names, isNot(contains('alpha')));
      expect(names, isNot(contains('dart')));
      expect(names, contains('beta'));

      http.DoxHttpClientResponse two = await api.get('/api/tags?limit=2');
      expect((api.json(two) as List<dynamic>).length, 2);
    });
  });

  group('DTO validation', () {
    test('tags: @MinItems, @Length on items, @Range on a query', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/tags',
        <String, dynamic>{'names': <String>[]},
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'names': 'The names must have at least 1 items',
      });

      http.DoxHttpClientResponse short = await api.post(
        '/api/tags',
        <String, dynamic>{
          'names': <String>['ok', ' x '],
        },
      );
      expect(api.json(short), <String, dynamic>{
        'names.1': 'The names must be between 2 and 100 characters',
      });

      http.DoxHttpClientResponse query = await api.get('/api/tags?limit=abc');
      expect(query.statusCode, 422);
      expect(api.json(query), <String, dynamic>{
        'limit': 'The limit must be an integer',
      });

      http.DoxHttpClientResponse range = await api.get('/api/tags?limit=0');
      expect(api.json(range), <String, dynamic>{
        'limit': 'The limit must be between 1 and 100',
      });
    });

    test('typed path param: int n, and abc gives 404', () async {
      http.DoxHttpClientResponse ok = await api.get('/api/system/twice/21');
      expect(api.json(ok), <String, dynamic>{'result': 42});
      http.DoxHttpClientResponse bad = await api.get('/api/system/twice/abc');
      expect(bad.statusCode, 404);
    });

    test('nested DTO and List<Dto> pass', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/system/orders',
        <String, dynamic>{
          'address': <String, dynamic>{
            'city': ' Bangkok ',
            'post_code': '10110',
          },
          'items': <dynamic>[
            <String, dynamic>{'name': 'Shoes', 'quantity': 2},
            <String, dynamic>{'name': 'Socks', 'quantity': 3},
          ],
        },
      );
      expect(res.statusCode, 200, reason: res.body);
      expect(api.json(res), <String, dynamic>{
        'city': 'Bangkok',
        'post_code': '10110',
        'items': <dynamic>[
          <String, dynamic>{'name': 'Shoes', 'quantity': 2},
          <String, dynamic>{'name': 'Socks', 'quantity': 3},
        ],
        'total_quantity': 5,
      });
    });

    test('nested DTO and List<Dto> fail with dotted keys', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/system/orders',
        <String, dynamic>{
          'address': <String, dynamic>{'city': 'Bangkok', 'post_code': '1011a'},
          'items': <dynamic>[
            <String, dynamic>{'name': 'Shoes', 'quantity': 2},
            <String, dynamic>{'name': 'Socks', 'quantity': 0},
            <String, dynamic>{'quantity': 100},
          ],
        },
      );
      expect(res.statusCode, 422);
      expect(api.json(res), <String, dynamic>{
        'address.post_code': 'The post_code format is invalid',
        'items.1.quantity': 'The quantity must be greater than or equal 1',
        'items.2.name': 'The name is required',
      });
    });

    test(
      '@Dto(strict: true) refuses unknown keys, @MinItems on a list',
      () async {
        http.DoxHttpClientResponse res = await api.post(
          '/api/system/orders',
          <String, dynamic>{
            'address': <String, dynamic>{
              'city': 'Bangkok',
              'post_code': '10110',
            },
            'items': <dynamic>[],
            'coupon': 'FREE',
          },
        );
        expect(res.statusCode, 422);
        expect(api.json(res), <String, dynamic>{
          'coupon': 'The coupon field is not allowed',
        });
      },
    );

    test('cache: @Positive ttl, required owner (422)', () async {
      http.DoxHttpClientResponse ttl = await api.put(
        '/api/cache/memory/items/x',
        <String, dynamic>{'value': 1, 'ttl': -5},
      );
      expect(ttl.statusCode, 422);
      expect(api.json(ttl), <String, dynamic>{
        'ttl': 'The ttl must be greater than 0',
      });

      http.DoxHttpClientResponse owner = await api.delete(
        '/api/cache/memory/locks/x',
      );
      expect(owner.statusCode, 422);
      expect(api.json(owner), <String, dynamic>{
        'owner': 'The owner is required',
      });
    });
  });

  group('dox_openapi', () {
    test(
      '/docs (Scalar), /openapi.json and /openapi.yaml are served',
      () async {
        http.DoxHttpClientResponse docs = await api.get('/docs');
        expect(docs.statusCode, 200);
        expect(docs.headers['content-type'], startsWith('text/html'));
        expect(docs.body.toLowerCase(), contains('scalar'));

        http.DoxHttpClientResponse yaml = await api.get('/openapi.yaml');
        expect(yaml.statusCode, 200);
        expect(yaml.body, contains('openapi: "3.1.0"'));
      },
    );

    test('annotations and doc comments are in the document', () async {
      Map<String, dynamic> doc = api.json(await api.get('/openapi.json'));
      Map<String, dynamic> paths = doc['paths'];

      Map<String, dynamic> login = paths['/api/auth/login']['post'];
      expect(login['summary'], 'Log in');
      expect(login['description'], contains('Bearer'));
      expect(login['responses'], contains('401'));

      Map<String, dynamic> lock = paths['/api/cache/{store}/locks/{name}'];
      expect(lock['post']['tags'], <String>['Cache']);
      expect(lock['post']['responses'], contains('422'));

      expect(paths['/api/tags']['post']['tags'], <String>['Tag', 'ORM']);
      expect(paths['/api/auth/me']['get']['security'], isNotEmpty);
      expect(paths['/api/system/env']['get']['security'], <dynamic>[
        <String, dynamic>{'apiKey': <dynamic>[]},
      ]);

      Map<String, dynamic> user = doc['components']['schemas']['User'];
      expect(user['properties'], contains('first_name'));
      expect(user['properties'], isNot(contains('password')));

      // index routes inside a group have their own docs
      expect(paths['/api/users']['get']['summary'], 'List users');
      expect(paths['/api/posts']['get']['summary'], 'List posts');
    });

    test('request bodies and query params come from the DTOs', () async {
      Map<String, dynamic> doc = api.json(await api.get('/openapi.json'));
      Map<String, dynamic> paths = doc['paths'];

      Map<String, dynamic> register = paths['/api/auth/register']['post'];
      expect(register['responses'], contains('422'));
      Map<String, dynamic> schema = api.resolve(
        doc,
        register['requestBody']['content']['application/json']['schema'],
      );
      expect(
        schema['properties'].keys,
        containsAll(<String>['password_confirmation', 'first_name']),
      );
      expect(
        schema['required'],
        containsAll(<String>['name', 'email', 'password']),
      );

      List<dynamic> params = paths['/api/users']['get']['parameters'];
      expect(
        api.names(params),
        containsAll(<String>['page', 'per_page', 'search']),
      );
    });
  });

  group('dox_cache', () {
    for (String store in AppConstants.cacheStores) {
      test('$store: put, get, forget', () async {
        String path = '/api/cache/$store/items/user';
        http.DoxHttpClientResponse put = await api.put(path, <String, dynamic>{
          'value': <String, dynamic>{'name': 'Ann'},
          'ttl': 60,
        });
        expect(put.statusCode, 200, reason: put.body);
        expect(api.json(await api.get(path)), <String, dynamic>{
          'key': 'user',
          'value': <String, dynamic>{'name': 'Ann'},
          'has': true,
        });
        expect(api.json(await api.delete(path))['forgot'], true);
        expect(api.json(await api.get(path))['has'], false);
      });

      test('$store: remember computes once', () async {
        String path = '/api/cache/$store/remember/now';
        Map<String, dynamic> first = api.json(
          await api.post(path, <String, dynamic>{}),
        );
        Map<String, dynamic> second = api.json(
          await api.post(path, <String, dynamic>{}),
        );
        expect(first['computed'], true);
        expect(second['computed'], false);
        expect(second['value'], first['value']);
      });

      test('$store: increment', () async {
        String path = '/api/cache/$store/increment/hits';
        expect(api.json(await api.post(path, <String, dynamic>{}))['value'], 1);
        expect(
          api.json(await api.post(path, <String, dynamic>{'by': 5}))['value'],
          6,
        );
      });

      test('$store: tags flush only their items', () async {
        String base = '/api/cache/$store/tags';
        await api.put('$base/users/a', <String, dynamic>{'value': 'Ann'});
        await api.put('$base/posts/a', <String, dynamic>{'value': 'Post'});
        await api.delete('$base/users');
        expect(api.json(await api.get('$base/users/a'))['value'], isNull);
        expect(api.json(await api.get('$base/posts/a'))['value'], 'Post');
      });
    }

    for (String store in <String>['memory', 'file', 'redis', 'database']) {
      test('$store: lock is held until its owner releases it', () async {
        String path = '/api/cache/$store/locks/report';
        Map<String, dynamic> first = api.json(
          await api.post(path, <String, dynamic>{}),
        );
        expect(first['got'], true);
        expect(
          api.json(await api.post(path, <String, dynamic>{}))['got'],
          false,
        );

        http.DoxHttpClientResponse wrong = await api.delete(
          '$path?owner=nobody',
        );
        expect(api.json(wrong)['released'], false);
        http.DoxHttpClientResponse right = await api.delete(
          '$path?owner=${first['owner']}',
        );
        expect(api.json(right)['released'], true);
        Map<String, dynamic> again = api.json(
          await api.post(path, <String, dynamic>{}),
        );
        expect(again['got'], true);
        // a file or redis lock outlives the server: free it for the next run
        await api.delete('$path?owner=${again['owner']}');
      });
    }

    test('unknown store (404)', () async {
      http.DoxHttpClientResponse unknown = await api.get(
        '/api/cache/nope/items/x',
      );
      expect(unknown.statusCode, 404);
    });
  });

  group('dox_storage', () {
    for (String disk in AppConstants.storageDisks) {
      test('$disk: upload, stream, download, signed URL, delete', () async {
        http.DoxHttpClientResponse up = await api.upload(
          '/api/storage/$disk',
          'hello $disk',
          'note.txt',
        );
        expect(up.statusCode, 201, reason: up.body);
        String key = api.json(up)['key'];
        expect(key, startsWith('uploads/'));
        expect(key, endsWith('.txt'));

        http.DoxHttpClientResponse stream = await api.get(
          '/api/storage/$disk/stream/$key',
        );
        expect(stream.statusCode, 200);
        expect(stream.body, 'hello $disk');

        http.DoxHttpClientResponse down = await api.get(
          '/api/storage/$disk/download/$key',
        );
        expect(down.body, 'hello $disk');
        expect(down.headers['content-disposition'], startsWith('attachment'));

        String url = api.json(
          await api.get('/api/storage/$disk/signed/$key'),
        )['url'];
        if (disk != 'memory') {
          http.DoxHttpClientResponse signed = await http.get(Uri.parse(url));
          expect(signed.statusCode, 200, reason: url);
          expect(signed.body, 'hello $disk');
        }

        http.DoxHttpClientResponse del = await api.delete(
          '/api/storage/$disk/files/$key',
        );
        expect(api.json(del)['deleted'], true);
        http.DoxHttpClientResponse gone = await api.get(
          '/api/storage/$disk/stream/$key',
        );
        expect(gone.statusCode, 404);
      });
    }

    test('Storage.route: a changed signature gives 403', () async {
      http.DoxHttpClientResponse up = await api.upload(
        '/api/storage/local',
        'x',
        'a.txt',
      );
      String key = api.json(up)['key'];
      String url = api.json(
        await api.get('/api/storage/local/signed/$key'),
      )['url'];
      expect((await http.get(Uri.parse('${url}0'))).statusCode, 403);
      expect((await api.get('/files/$key')).statusCode, 403);
    });
  });

  group('core: limits, ranges, proxies, playground', () {
    test('a JSON body over maxBodySize gives 413', () async {
      String big = 'a' * (1024 * 1024 + 10);
      http.DoxHttpClientResponse res = await api.post(
        '/api/system/echo',
        <String, dynamic>{'text': big},
      );
      expect(res.statusCode, 413);
    });

    test('an upload over maxMultipartSize gives 413', () async {
      http.DoxHttpClientResponse res = await api.upload(
        '/api/storage/memory',
        'a' * (5 * 1024 * 1024 + 10),
        'big.txt',
      );
      expect(res.statusCode, 413);
    });

    test('a File response answers Range with 206', () async {
      http.DoxHttpClientResponse up = await api.upload(
        '/api/files',
        'hello range',
        'r.txt',
      );
      String name = api.json(up)['name'];
      http.DoxHttpClientResponse res = await api.get(
        '/api/files/$name/raw',
        headers: <String, String>{'Range': 'bytes=0-4'},
      );
      expect(res.statusCode, 206);
      expect(res.body, 'hello');
      expect(res.headers['content-range'], 'bytes 0-4/11');
      expect(res.headers['accept-ranges'], 'bytes');
    });

    test('trusted proxy: X-Forwarded-For and -Proto are used', () async {
      http.DoxHttpClientResponse plain = await api.get('/api/system/ip');
      // dox_core gives the IPv4-mapped form here: ::ffff:127.0.0.1
      expect(api.json(plain)['ip'], endsWith('127.0.0.1'));
      expect(api.json(plain)['scheme'], 'http');

      http.DoxHttpClientResponse proxied = await api.get(
        '/api/system/ip',
        headers: <String, String>{
          'X-Forwarded-For': '203.0.113.9',
          'X-Forwarded-Proto': 'https',
        },
      );
      expect(api.json(proxied), <String, dynamic>{
        'ip': '203.0.113.9',
        'scheme': 'https',
        'secure': true,
      });
    });

    test('GET /playground serves the test page', () async {
      http.DoxHttpClientResponse res = await api.get('/playground');
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], startsWith('text/html'));
      expect(res.body, contains('socket.io'));
    });
  });

  group('dox_socketio', () {
    test('connect to /chat gets welcome; ping is acked', () async {
      SioClient a = await SioClient.connect(api.sioUri);
      expect(await a.next('welcome'), contains('id'));
      expect(await a.emitWithAck('ping', null), 'pong');
      await a.close();
    });

    test('rooms: message reaches the room, not the sender', () async {
      SioClient a = await SioClient.connect(api.sioUri);
      SioClient b = await SioClient.connect(api.sioUri);
      SioClient outsider = await SioClient.connect(api.sioUri);
      expect(await a.emitWithAck('join', 'lobby'), <String, dynamic>{
        'joined': 'lobby',
      });
      await b.emitWithAck('join', 'lobby');
      Object? ack = await a.emitWithAck('message', <String, String>{
        'room': 'lobby',
        'text': 'hi',
      });
      expect(ack, 'sent');
      expect((await b.next('message'))['text'], 'hi');
      expect(await a.nothing('message'), true);
      expect(await outsider.nothing('message'), true);
      await a.close();
      await b.close();
      await outsider.close();
    });

    test('namespace middleware refuses an empty name', () async {
      SioClient c = await SioClient.connect(
        api.sioUri,
        auth: <String, String>{'name': ' '},
        expectError: true,
      );
      expect(c.connectError, 'name is empty');
      await c.close();
    });
  });

  group('dox_queue', () {
    test('register puts WelcomeUser on the queue, a worker runs it', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/auth/register',
        <String, dynamic>{
          'name': 'Queue',
          'email': 'queue@x.com',
          'password': 'secret123',
          'password_confirmation': 'secret123',
        },
      );
      expect(res.statusCode, 201, reason: res.body);
      int id = api.json(res)['id'];
      expect(await profileOf(id), isNull);
      expect(await QueryBuilder.table('jobs').count(), greaterThan(0));

      await Worker(
        driver: Queue.driver,
        jobs: jobRegistry,
        options: WorkerOptions(stopWhenEmpty: true),
      ).run();

      expect((await profileOf(id))?.bio, WelcomeUser.bio);
      expect(await QueryBuilder.table('jobs').count(), 0);
      expect(await QueryBuilder.table('failed_jobs').count(), 0);
    });

    test('dispatchSync runs the job at once, with no worker', () async {
      User user = User();
      user.name = 'Sync';
      user.email = 'sync@x.com';
      user.password = 'not-a-real-hash';
      await user.save();
      expect(await profileOf(user.id!), isNull);
      await WelcomeUser(userId: user.id!).dispatchSync();
      expect((await profileOf(user.id!))?.bio, WelcomeUser.bio);
    });
  });

  group('dox_scheduler', () {
    test('user-stats runs at minute 0 and saves the user count', () async {
      Schedule s = Schedule();
      schedule(s);
      Scheduler scheduler = Scheduler(
        tasks: s.tasks,
        store: Scheduler.lockStore(Dox().cache, scheduleConfig.store),
        clock: FakeClock(DateTime.utc(2026, 10, 25, 2)),
      );
      Map<String, TaskOutcome> outcomes = await scheduler.runDue();
      expect(outcomes['user-stats'], TaskOutcome.ran);
      expect(await Cache().get('stats:user_count'), await User().count());
    });

    test('user-stats is not due at minute 30', () {
      Schedule s = Schedule();
      schedule(s);
      ScheduledTask task = s.find('user-stats')!;
      expect(task.isDue(DateTime.utc(2026, 10, 25, 2, 30)), false);
    });
  });

  group('dox_inertia', () {
    /// The Vite dev server url in public/hot: the page gets dev script
    /// tags, so the tests need no `npm run build`.
    File hot = File('public/hot');
    bool madeHot = false;
    String version = '';

    /// keeps the session and XSRF-TOKEN cookies, like a browser
    Browser browser = Browser(api);

    setUpAll(() async {
      if (!await hot.exists()) {
        await hot.writeAsString('http://localhost:5173');
        madeHot = true;
      }
    });

    tearDownAll(() async {
      if (madeHot) await hot.delete();
    });

    /// headers of a request from the Inertia client
    Map<String, String> inertiaHeaders([Map<String, String>? extra]) {
      return <String, String>{
        'X-Inertia': 'true',
        'X-Inertia-Version': version,
        'Content-Type': 'application/json',
        ...?extra,
      };
    }

    test('first visit gets HTML with the page and the script tags', () async {
      http.DoxHttpClientResponse res = await api.get('/inertia');
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], startsWith('text/html'));
      expect(res.headers['vary'], 'X-Inertia');
      expect(
        res.body,
        contains(
          '<script type="module" src="http://localhost:5173/@vite/client">',
        ),
      );
      expect(
        res.body,
        contains('src="http://localhost:5173/resources/js/app.jsx"'),
      );
      expect(res.body, contains('@react-refresh'));

      Match? data = RegExp(
        r'<script data-page="app" type="application/json">(.*?)</script>'
        r'<div id="app"></div>',
      ).firstMatch(res.body);
      expect(data, isNotNull, reason: res.body);
      Map<String, dynamic> page = jsonDecode(data![1]!);
      expect(page['component'], 'Home');
      expect(page['url'], '/inertia');
      expect(page['props']['appName'], env.appName); // shared prop
      expect(page['props']['greeting'], 'Hello from Dox');
      version = page['version'] ?? '';
    });

    test('X-Inertia request gets the page as JSON', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/inertia',
        headers: inertiaHeaders(),
      );
      expect(res.statusCode, 200);
      expect(res.headers['x-inertia'], 'true');
      Map<String, dynamic> page = api.json(res);
      expect(page['component'], 'Home');
      Map<String, dynamic> props = page['props'];
      expect(props.keys, containsAll(<String>['appName', 'greeting', 'time']));
      // deferred and optional props are not sent on a full visit
      expect(props.containsKey('stats'), false);
      expect(props.containsKey('tip'), false);
      expect(page['deferredProps'], <String, dynamic>{
        'default': <String>['stats'],
      });
    });

    test('stale X-Inertia-Version gets 409 with X-Inertia-Location', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/inertia',
        headers: inertiaHeaders(<String, String>{'X-Inertia-Version': 'old'}),
      );
      expect(res.statusCode, 409);
      expect(res.headers['x-inertia-location'], api.uri('/inertia').toString());
    });

    test('partial reload sends only the asked props', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/inertia',
        headers: inertiaHeaders(<String, String>{
          'X-Inertia-Partial-Component': 'Home',
          'X-Inertia-Partial-Data': 'stats,tip',
        }),
      );
      Map<String, dynamic> props = api.json(res)['props'];
      // errors is always sent, also on a partial reload
      expect(props.keys.toSet(), <String>{'errors', 'stats', 'tip'});
      expect(props['tip'], 'Props can load later.');
    });

    test('POST without the CSRF token gets 419', () async {
      http.DoxHttpClientResponse res = await api.send(
        'POST',
        '/inertia/notes',
        headers: inertiaHeaders(),
        body: jsonEncode(<String, String>{'text': 'no token'}),
      );
      expect(res.statusCode, 419);
      expect(api.json(res)['code'], 'csrf_token_mismatch');
    });

    test('bad form redirects back, the next page has the errors', () async {
      await browser.send('GET', '/inertia/notes', inertiaHeaders());
      expect(browser.cookies.keys, contains('XSRF-TOKEN'));

      http.DoxHttpClientResponse res = await browser.send(
        'POST',
        '/inertia/notes',
        inertiaHeaders(<String, String>{
          'Referer': api.uri('/inertia/notes').toString(),
        }),
        jsonEncode(<String, String>{'text': 'x'}),
      );
      expect(res.statusCode, 302, reason: res.body);
      expect(res.headers['location'], endsWith('/inertia/notes'));

      res = await browser.send('GET', '/inertia/notes', inertiaHeaders());
      Map<String, dynamic> page = api.json(res);
      expect(page['component'], 'Notes');
      expect(page['props']['errors']['text'], contains('between 2 and 100'));

      // the errors are gone on the page after
      res = await browser.send('GET', '/inertia/notes', inertiaHeaders());
      expect(api.json(res)['props']['errors'], <String, dynamic>{});
    });

    test('good form: 302, the flash message shows once', () async {
      http.DoxHttpClientResponse res = await browser.send(
        'POST',
        '/inertia/notes',
        inertiaHeaders(),
        jsonEncode(<String, String>{'text': 'first note'}),
      );
      // the browser follows a 302 after POST with GET. 303 is only needed
      // after PUT, PATCH and DELETE (Inertia protocol).
      expect(res.statusCode, 302, reason: res.body);
      expect(res.headers['location'], '/inertia/notes');

      res = await browser.send('GET', '/inertia/notes', inertiaHeaders());
      Map<String, dynamic> page = api.json(res);
      expect(page['flash'], <String, dynamic>{'message': 'Note saved'});
      expect(page['props']['notes'].last['text'], 'first note');

      res = await browser.send('GET', '/inertia/notes', inertiaHeaders());
      expect(api.json(res)['flash'], isNull);
    });

    test('DELETE redirects with 303', () async {
      http.DoxHttpClientResponse res = await browser.send(
        'GET',
        '/inertia/notes',
        inertiaHeaders(),
      );
      List<dynamic> notes = api.json(res)['props']['notes'];
      res = await browser.send(
        'DELETE',
        '/inertia/notes/${notes.last['id']}',
        inertiaHeaders(),
      );
      expect(res.statusCode, 303, reason: res.body);
      expect(res.headers['location'], '/inertia/notes');
    });

    group('session login (web guard)', () {
      /// a new browser with no cookies
      Browser guest = Browser(api);
      Map<String, String> json = <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };
      String login = jsonEncode(<String, String>{
        'email': 'sess@mail.com',
        'password': 'secret123',
      });

      test('a user to log in with', () async {
        http.DoxHttpClientResponse res = await api.post(
          '/api/auth/register',
          <String, dynamic>{
            'name': 'Sess',
            'email': 'sess@mail.com',
            'password': 'secret123',
            'password_confirmation': 'secret123',
          },
        );
        expect(res.statusCode, 201, reason: res.body);
      });

      test('POST /web-auth/login without the CSRF token gets 419', () async {
        http.DoxHttpClientResponse res = await api.send(
          'POST',
          '/web-auth/login',
          headers: json,
          body: login,
        );
        expect(res.statusCode, 419);
      });

      test('wrong password gives 401, /web-auth/me stays 401', () async {
        http.DoxHttpClientResponse res = await guest.send(
          'GET',
          '/web-auth/me',
          json,
        );
        expect(res.statusCode, 401);
        expect(guest.cookies.keys, contains('XSRF-TOKEN'));

        res = await guest.send(
          'POST',
          '/web-auth/login',
          json,
          jsonEncode(<String, String>{
            'email': 'sess@mail.com',
            'password': 'wrong',
          }),
        );
        expect(res.statusCode, 401, reason: res.body);
        expect(api.json(res)['message'], 'Wrong email or password');

        res = await guest.send('GET', '/web-auth/me', json);
        expect(res.statusCode, 401);
      });

      test('login gives a new session id, then /web-auth/me works', () async {
        Map<String, String> before = <String, String>{...guest.cookies};
        http.DoxHttpClientResponse res = await guest.send(
          'POST',
          '/web-auth/login',
          json,
          login,
        );
        expect(res.statusCode, 200, reason: res.body);
        expect(api.json(res)['email'], 'sess@mail.com');
        expect(api.json(res).containsKey('password'), false);
        // the session cookie and the CSRF token are new (session fixation)
        expect(guest.cookies, isNot(before));
        expect(guest.cookies['XSRF-TOKEN'], isNot(before['XSRF-TOKEN']));

        res = await guest.send('GET', '/web-auth/me', json);
        expect(res.statusCode, 200, reason: res.body);
        expect(api.json(res)['name'], 'Sess');
      });

      test('the session login does not work as a JWT on /api', () async {
        http.DoxHttpClientResponse res = await guest.send(
          'GET',
          '/api/auth/me',
          json,
        );
        expect(res.statusCode, 401);
      });

      test('logout ends the login, the old cookie is no use', () async {
        Map<String, String> loggedIn = <String, String>{...guest.cookies};
        http.DoxHttpClientResponse res = await guest.send(
          'POST',
          '/web-auth/logout',
          json,
        );
        expect(res.statusCode, 200, reason: res.body);
        expect(guest.cookies, isNot(loggedIn));

        res = await guest.send('GET', '/web-auth/me', json);
        expect(res.statusCode, 401);

        // a copy of the cookie from before the logout
        Browser old = Browser(api)..cookies.addAll(loggedIn);
        res = await old.send('GET', '/web-auth/me', json);
        expect(res.statusCode, 401, reason: 'old session cookie still works');
      });

      test('the JWT API still works', () async {
        http.DoxHttpClientResponse res = await api.post(
          '/api/auth/login',
          <String, dynamic>{'email': 'sess@mail.com', 'password': 'secret123'},
        );
        expect(res.statusCode, 200, reason: res.body);
        api.tokens['Sess'] = api.json(res)['token'];
        res = await api.get('/api/auth/me', token: 'Sess');
        expect(res.statusCode, 200, reason: res.body);
        expect(api.json(res)['name'], 'Sess');
      });

      test('Inertia: dashboard redirects a guest to the login', () async {
        Browser page = Browser(api);
        http.DoxHttpClientResponse res = await page.send(
          'GET',
          '/inertia/dashboard',
          inertiaHeaders(),
        );
        expect(res.statusCode, 302, reason: res.body);
        expect(res.headers['location'], '/inertia/login');

        res = await page.send('GET', '/inertia/login', inertiaHeaders());
        expect(res.statusCode, 200, reason: res.body);
        Map<String, dynamic> body = api.json(res);
        expect(body['component'], 'Login');
        expect(body['props']['auth'], <String, dynamic>{'user': null});
      });

      test('Inertia: bad login goes back with errors', () async {
        Browser page = Browser(api);
        await page.send('GET', '/inertia/login', inertiaHeaders());
        Map<String, String> headers = inertiaHeaders(<String, String>{
          'Referer': api.uri('/inertia/login').toString(),
        });

        http.DoxHttpClientResponse res = await page.send(
          'POST',
          '/inertia/login',
          headers,
          jsonEncode(<String, String>{'email': 'nope', 'password': 'x'}),
        );
        expect(res.statusCode, 302, reason: res.body);
        res = await page.send('GET', '/inertia/login', inertiaHeaders());
        expect(
          api.json(res)['props']['errors']['email'],
          'The email is not a valid email',
        );

        res = await page.send(
          'POST',
          '/inertia/login',
          headers,
          jsonEncode(<String, String>{
            'email': 'sess@mail.com',
            'password': 'wrong',
          }),
        );
        expect(res.statusCode, 302, reason: res.body);
        expect(res.headers['location'], endsWith('/inertia/login'));
        res = await page.send('GET', '/inertia/login', inertiaHeaders());
        Map<String, dynamic> props = api.json(res)['props'];
        expect(props['errors']['email'], 'Wrong email or password');
        expect(props['auth']['user'], isNull);
      });

      test('Inertia: login -> dashboard -> logout -> login again', () async {
        Browser page = Browser(api);
        await page.send('GET', '/inertia/login', inertiaHeaders());
        http.DoxHttpClientResponse res = await page.send(
          'POST',
          '/inertia/login',
          inertiaHeaders(),
          login,
        );
        expect(res.statusCode, 302, reason: res.body);
        expect(res.headers['location'], '/inertia/dashboard');

        res = await page.send('GET', '/inertia/dashboard', inertiaHeaders());
        expect(res.statusCode, 200, reason: res.body);
        Map<String, dynamic> body = api.json(res);
        expect(body['component'], 'Dashboard');
        Map<String, dynamic> user = body['props']['auth']['user'];
        expect(user['name'], 'Sess');
        expect(user['email'], 'sess@mail.com');
        expect(user.containsKey('password'), false);

        res = await page.send('POST', '/inertia/logout', inertiaHeaders());
        expect(res.statusCode, 302, reason: res.body);
        expect(res.headers['location'], '/inertia/login');

        res = await page.send('GET', '/inertia/dashboard', inertiaHeaders());
        expect(res.statusCode, 302);
        expect(res.headers['location'], '/inertia/login');
      });
    });

    test('/build serves no file outside public/build', () async {
      http.DoxHttpClientResponse res = await api.get(
        '/build/%2e%2e/%2e%2e/pubspec.yaml',
      );
      expect(res.statusCode, 404);
      res = await api.get('/build/assets/missing.js');
      expect(res.statusCode, 404);
    });
  });

  group('dox_view', () {
    /// keeps the session cookie, like a browser
    Browser browser = Browser(api);
    String token = '';

    /// POST the note form like a browser does: the `_token` field from
    /// csrfField(), no X-XSRF-TOKEN header
    Future<http.DoxHttpClientResponse> postNote(String text) async {
      List<String> pairs = <String>[];
      for (MapEntry<String, String> c in browser.cookies.entries) {
        pairs.add('${c.key}=${c.value}');
      }
      http.DoxHttpClientResponse res = await api.send(
        'POST',
        '/views/notes',
        headers: <String, String>{
          'Content-Type': 'application/x-www-form-urlencoded',
          'Cookie': pairs.join('; '),
          'Referer': api.uri('/views').toString(),
        },
        body: Uri(
          queryParameters: <String, String>{'_token': token, 'text': text},
        ).query,
      );
      browser._keep(res.headers['set-cookie']);
      return res;
    }

    Future<String> page() async {
      http.DoxHttpClientResponse res = await browser.send(
        'GET',
        '/views',
        <String, String>{},
      );
      expect(res.statusCode, 200);
      return res.body;
    }

    test('GET /views renders the layout, nav, component and form', () async {
      http.DoxHttpClientResponse res = await browser.send(
        'GET',
        '/views',
        <String, String>{},
      );
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], startsWith('text/html'));
      String html = res.body;
      expect(html, contains('<title>Notes - ${env.appName}</title>'));
      expect(html, contains('<a href="/views" class="active">Notes</a>'));
      Match? field = RegExp(
        r'<input type="hidden" name="_token" value="([^"]+)">',
      ).firstMatch(html);
      expect(field, isNotNull, reason: html);
      token = field![1]!;
      // a tag alone on its line leaves no line of spaces
      expect(html, isNot(contains('\n  \n')));
    });

    test('POST without the CSRF token gets 419', () async {
      http.DoxHttpClientResponse res = await api.send(
        'POST',
        '/views/notes',
        headers: <String, String>{
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: 'text=hello',
      );
      expect(res.statusCode, 419);
    });

    test('bad form redirects back with errors and old input', () async {
      http.DoxHttpClientResponse res = await postNote('x');
      expect(res.statusCode, 302, reason: res.body);
      expect(res.headers['location'], endsWith('/views'));

      String html = await page();
      expect(html, contains('between 2 and 100'));
      expect(html, contains('value="x"'));
      expect(html, contains('color: red'));

      // the errors are gone on the page after
      html = await page();
      expect(html, isNot(contains('between 2 and 100')));
    });

    test('a good form saves, shows the flash once, escapes the note', () async {
      http.DoxHttpClientResponse res = await postNote('<b>view note</b>');
      expect(res.statusCode, 302, reason: res.body);

      String html = await page();
      expect(html, contains('Note saved'));
      expect(html, contains('&lt;b&gt;view note&lt;/b&gt;</li>'));
      expect(html, isNot(contains('<b>view note</b>')));

      html = await page();
      expect(html, isNot(contains('Note saved')));
    });
  });

  // dox_mailer, dox_queue, dox_scheduler and ioredis (3.1)
  jobsE2e(api);

  // The 3.1 ORM, validation, driver and storage checks (test/e2e_orm.dart).
  ormTests(api);

  /// The features of the 3.1.0 release (test/e2e_core.dart).
  coreTests(api);

  /// Round 2: 3.1 features the first round did not check
  /// (test/e2e_round2.dart).
  round2Tests(api);

  /// 3.1.0: more ORM, migration, validation and driver checks
  /// (test/e2e_310_orm.dart).
  orm310Tests(api);

  /// More 3.1.0 checks for dox_core, dox_auth and dox_socketio: edge
  /// input and 3.0.2 behavior (test/e2e_310_core.dart).
  core310Tests(api);
  core310bTests(api);

  /// The 3.1 package checks: storage, queue, scheduler, mailer, view,
  /// inertia, openapi, cache, ioredis and the CLI
  /// (test/e2e_310_packages.dart).
  packages310Tests(api);

  /// 3.1.0 round 3: ORM, validation and driver checks (test/e2e_310b_orm.dart).
  orm310bTests(api);

  /// 3.1.0 round 3: queue, CLI, mail, storage, scheduler, Inertia and
  /// view checks (test/e2e_310b_packages.dart).
  packages310bTests(api);

  /// 3.2: dirty tracking of models (test/e2e_32_orm.dart).
  orm32Tests(api);

  /// 3.2: batches and chains, the database cache store, Socket.IO
  /// broadcasting and `Dox().isWebServer` (test/e2e_32_packages.dart).
  packages32Tests(api);

  /// 3.2.x: the changes merged after the 3.2 release, seen from the app
  /// (test/e2e_32x_patch.dart).
  patch32xTests(api);

  /// 3.2.y: the patch fixes merged after 3.2.3, seen from the app
  /// (test/e2e_32y_patch.dart).
  patch32yTests(api);

  /// HTTP/2 (h2c) on the app port, its limits, and gRPC with dox_grpc
  /// (test/e2e_33_http2_grpc.dart).
  http2GrpcTests(api);

  /// The MCP server of dox_mcp: legacy and stateless 2026-07-28 calls,
  /// MRTR input and OAuth with client ID metadata documents
  /// (test/e2e_33_mcp.dart).
  mcpTests(api);

  /// GraphQL with dox_graphql: HTTP rules, auth, policies and limits
  /// (test/e2e_33_graphql.dart).
  graphqlTests(api);

  /// The pdfme playground route: dox_pdf_me (test/e2e_pdfme.dart).
  pdfmeTests(api);

  /// dox_permission in a real app: roles, permissions, the JWT user
  /// cache, 3 isolates with isolateGroups off and on
  /// (test/e2e_permission.dart).
  permissionTests(api);

  /// dox_telescope in a real app: requests, queries, exceptions and
  /// jobs, 3 isolates with isolateGroups off and on
  /// (test/e2e_telescope.dart).
  telescopeTests(api);

  /// dox_otel in a real app: traces of requests, queries, a call between
  /// two instances and a job of a real worker, sent to an OpenTelemetry
  /// Collector in Docker, 3 isolates with isolateGroups off and on
  /// (test/e2e_otel.dart).
  otelTests(api);

  /// dox_sentry in a real app: errors, logs and traces of requests, queries,
  /// a call between two instances and a job of a real worker, sent to a fake
  /// Sentry ingest, 3 isolates with isolateGroups off and on
  /// (test/e2e_sentry.dart).
  sentryTests(api);
}

Future<Profile?> profileOf(int userId) async {
  return await Profile().where('user_id', userId).getFirst();
}

/// A clock that gives a fixed time, so a schedule runs with no waiting.
class FakeClock extends ScheduleClock {
  FakeClock(this.time);

  DateTime time;

  @override
  DateTime now() {
    return time;
  }
}

/// Small HTTP helper for the tests.
class Api {
  final Map<String, int> userIds = <String, int>{};
  final Map<String, int> postIds = <String, int>{};
  final Map<String, String> tokens = <String, String>{};

  String get base => 'http://127.0.0.1:${appConfig.serverPort}';
  Uri get sioUri => Uri.parse(
    'ws://127.0.0.1:${appConfig.serverPort}/socket.io/?EIO=4&transport=websocket',
  );

  Future<void> boot() async {
    // The boot flushes the redis store. On a local run, give it a prefix
    // of its own, so two suites at the same time do not flush each
    // other's keys. CI runs one suite per Redis, so it keeps `dox_test:`.
    if (!Platform.environment.containsKey('CI')) {
      cache.stores['redis']!['prefix'] = 'dox_test:$pid:';
    }
    await Bootstrap(migrations).start(freshDatabase: true);
    for (String store in AppConstants.cacheStores) {
      await Cache().store(store).flush();
    }
  }

  /// On a local run, remove the redis keys of this run's own prefix.
  Future<void> cleanUp() async {
    if (!Platform.environment.containsKey('CI')) {
      await Cache().store('redis').flush();
    }
  }

  Uri uri(String path) {
    return Uri.parse('$base$path');
  }

  Map<String, String> _headers(
    String? token,
    bool withKey, [
    Map<String, String>? extra,
  ]) {
    Map<String, String> headers = <String, String>{
      'Content-Type': 'application/json',
      ...?extra,
    };
    if (withKey) {
      headers[AppConstants.apiKeyHeader] = env.apiKey;
    }
    if (token != null) {
      headers['Authorization'] = 'Bearer ${tokens[token]}';
    }
    return headers;
  }

  Future<http.DoxHttpClientResponse> get(
    String path, {
    String? token,
    bool withKey = true,
    Map<String, String>? headers,
  }) {
    return http.get(uri(path), headers: _headers(token, withKey, headers));
  }

  Future<http.DoxHttpClientResponse> post(
    String path,
    Map<String, dynamic> body, {
    String? token,
  }) {
    return http.post(
      uri(path),
      headers: _headers(token, true),
      body: jsonEncode(body),
    );
  }

  Future<http.DoxHttpClientResponse> put(
    String path,
    Map<String, dynamic> body, {
    String? token,
  }) {
    return http.put(
      uri(path),
      headers: _headers(token, true),
      body: jsonEncode(body),
    );
  }

  Future<http.DoxHttpClientResponse> delete(String path, {String? token}) {
    return http.delete(uri(path), headers: _headers(token, true));
  }

  Future<http.DoxHttpClientResponse> send(
    String method,
    String path, {
    Map<String, String>? headers,
    String? body,
  }) async {
    http.DoxHttpRequest req = http.DoxHttpRequest(method, uri(path));
    req.followRedirects = false;
    req.headers.addAll(headers ?? <String, String>{});
    if (body != null) req.body = body;
    return http.DoxHttpClientResponse.fromStream(await req.send());
  }

  /// A 1x1 png, to pass `@Image()`.
  static final List<int> tinyPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
  );

  Future<http.DoxHttpClientResponse> patch(
    String path,
    Map<String, dynamic> body, {
    String? token,
  }) {
    return http.patch(
      uri(path),
      headers: _headers(token, true),
      body: jsonEncode(body),
    );
  }

  /// POST a raw JSON text, like `[1, 2]`.
  Future<http.DoxHttpClientResponse> postRaw(String path, String body) {
    return http.post(uri(path), headers: _headers(null, true), body: body);
  }

  /// multipart/form-data with one file field and some text fields
  Future<http.DoxHttpClientResponse> uploadBytes(
    String path,
    String field,
    List<int> bytes,
    String filename, {
    Map<String, String> fields = const <String, String>{},
  }) async {
    http.DoxHttpMultipartRequest req = http.DoxHttpMultipartRequest(
      'POST',
      uri(path),
    );
    req.fields.addAll(fields);
    req.files.add(
      http.DoxHttpMultipartFile.fromBytes(field, bytes, filename: filename),
    );
    return http.DoxHttpClientResponse.fromStream(await req.send());
  }

  /// Follows a `$ref` to `#/components/schemas/...`.
  Map<String, dynamic> resolve(
    Map<String, dynamic> doc,
    Map<String, dynamic> schema,
  ) {
    String? ref = schema[r'$ref'];
    if (ref == null) {
      return schema;
    }
    return doc['components']['schemas'][ref.split('/').last];
  }

  /// multipart/form-data with one `file` field
  Future<http.DoxHttpClientResponse> upload(
    String path,
    String text,
    String filename,
  ) async {
    http.DoxHttpMultipartRequest req = http.DoxHttpMultipartRequest(
      'POST',
      uri(path),
    );
    req.fields['note'] = 'upload';
    req.files.add(
      http.DoxHttpMultipartFile.fromString('file', text, filename: filename),
    );
    return http.DoxHttpClientResponse.fromStream(await req.send());
  }

  dynamic json(http.DoxHttpClientResponse res) {
    return jsonDecode(res.body);
  }

  List<String> names(List<dynamic> rows) {
    List<String> ret = <String>[];
    for (dynamic row in rows) {
      ret.add(row['name'].toString());
    }
    return ret;
  }

  List<String> titles(List<dynamic> rows) {
    List<String> ret = <String>[];
    for (dynamic row in rows) {
      ret.add(row['title'].toString());
    }
    return ret;
  }

  Map<String, int> authorTotals(List<dynamic> rows) {
    Map<String, int> ret = <String, int>{};
    for (dynamic row in rows) {
      ret[row['author'].toString()] = int.parse(row['total'].toString());
    }
    return ret;
  }
}

/// Keeps cookies between requests, like a browser, and sends the
/// XSRF-TOKEN cookie back in the X-XSRF-TOKEN header.
class Browser {
  Browser(this.api);

  final Api api;
  final Map<String, String> cookies = <String, String>{};

  Future<http.DoxHttpClientResponse> send(
    String method,
    String path,
    Map<String, String> headers, [
    String? body,
  ]) async {
    Map<String, String> all = <String, String>{...headers};
    if (cookies.isNotEmpty) {
      List<String> pairs = <String>[];
      for (MapEntry<String, String> c in cookies.entries) {
        pairs.add('${c.key}=${c.value}');
      }
      all['Cookie'] = pairs.join('; ');
    }
    String? token = cookies['XSRF-TOKEN'];
    if (token != null) all['X-XSRF-TOKEN'] = Uri.decodeComponent(token);
    http.DoxHttpClientResponse res = await api.send(
      method,
      path,
      headers: all,
      body: body,
    );
    _keep(res.headers['set-cookie']);
    return res;
  }

  /// package:http joins many Set-Cookie headers with a comma.
  void _keep(String? header) {
    if (header == null) return;
    for (String one in header.split(RegExp(r',(?=\s*[\w-]+=)'))) {
      Cookie c = Cookie.fromSetCookieValue(one.trim());
      if (c.value.isEmpty || c.maxAge == 0) {
        cookies.remove(c.name);
      } else {
        cookies[c.name] = c.value;
      }
    }
  }
}

/// Tiny Socket.IO client on a raw websocket (Engine.IO v4, Socket.IO v5),
/// for the /chat namespace. The browser playground uses the real JS client.
class SioClient {
  final String nsp;
  final WebSocket socket;
  final List<List<dynamic>> _events = <List<dynamic>>[];
  final Map<int, Object?> _acks = <int, Object?>{};
  final Completer<void> _ready = Completer<void>();
  String? connectError;

  /// the socket id the server gave on connect
  String? sid;
  int _nextAck = 0;

  SioClient(this.socket, [this.nsp = AppConstants.chatNamespace]) {
    socket.listen(_onData);
  }

  /// [headers] go on the websocket upgrade, like `Cookie` or `Origin`.
  static Future<SioClient> connect(
    Uri uri, {
    Map<String, String>? auth,
    bool expectError = false,
    String nsp = AppConstants.chatNamespace,
    Map<String, String>? headers,
  }) async {
    SioClient client = SioClient(
      await WebSocket.connect(uri.toString(), headers: headers),
      nsp,
    );
    client.socket.add('40$nsp,${jsonEncode(auth ?? <String, String>{})}');
    await client._ready.future.timeout(Duration(seconds: 2));
    if (!expectError && client.connectError != null) {
      throw StateError('connect_error: ${client.connectError}');
    }
    return client;
  }

  void _onData(dynamic data) {
    String text = data.toString();
    if (text == '2') {
      socket.add('3'); // Engine.IO ping -> pong
      return;
    }
    if (!text.startsWith('4')) {
      return; // Engine.IO open packet
    }
    String packet = text.substring(1);
    String type = packet[0];
    String rest = packet.substring(1);
    if (rest.startsWith('$nsp,')) {
      rest = rest.substring(nsp.length + 1);
    }
    if (type == '0') {
      sid = rest.isEmpty ? null : jsonDecode(rest)['sid'];
      _ready.complete();
    } else if (type == '4') {
      connectError = jsonDecode(rest)['message'];
      _ready.complete();
    } else if (type == '2') {
      _events.add(jsonDecode(rest));
    } else if (type == '3') {
      int start = rest.indexOf('[');
      List<dynamic> args = jsonDecode(rest.substring(start));
      _acks[int.parse(rest.substring(0, start))] = args.isEmpty
          ? null
          : args.first;
    }
  }

  /// Emit an event and wait up to 2 seconds for the server ack.
  Future<Object?> emitWithAck(String event, Object? data) async {
    int id = _nextAck++;
    List<Object?> args = data == null
        ? <Object?>[event]
        : <Object?>[event, data];
    socket.add('42$nsp,$id${jsonEncode(args)}');
    for (int i = 0; i < 40; i++) {
      if (_acks.containsKey(id)) {
        return _acks.remove(id);
      }
      await Future<void>.delayed(Duration(milliseconds: 50));
    }
    throw TimeoutException('no ack for "$event"');
  }

  /// Wait up to 2 seconds for an event, return its first argument.
  Future<dynamic> next(String event) async {
    List<dynamic> args = await nextArgs(event);
    return args.isEmpty ? null : args.first;
  }

  /// Wait up to 2 seconds for an event, return all its arguments.
  Future<List<dynamic>> nextArgs(String event) async {
    for (int i = 0; i < 40; i++) {
      for (List<dynamic> e in _events) {
        if (e.first == event) {
          _events.remove(e);
          return e.sublist(1);
        }
      }
      await Future<void>.delayed(Duration(milliseconds: 50));
    }
    throw TimeoutException('no "$event" event');
  }

  /// True when the event does not come within 300 ms.
  Future<bool> nothing(String event) async {
    await Future<void>.delayed(Duration(milliseconds: 300));
    for (List<dynamic> e in _events) {
      if (e.first == event) {
        return false;
      }
    }
    return true;
  }

  Future<void> close() async {
    await socket.close();
  }
}
