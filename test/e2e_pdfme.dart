import 'dart:convert';

import 'package:dox_http_client/functions.dart' as http;
import 'package:test/test.dart';

import 'e2e_test.dart' show Api;

/// POST /api/pdfme/generate: a pdfme template to a PDF with dox_pdf_me.
/// e2e_test.dart calls it, so it shares the server of that file.
void pdfmeTests(Api api) {
  group('dox_pdf_me: pdfme playground', () {
    test('a template gives a PDF and the time header', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/pdfme/generate',
        <String, dynamic>{
          'template': <String, dynamic>{
            'basePdf': <String, dynamic>{
              'width': 210,
              'height': 297,
              'padding': <int>[0, 0, 0, 0],
            },
            'schemas': <dynamic>[
              <dynamic>[
                <String, dynamic>{
                  'name': 'title',
                  'type': 'text',
                  'position': <String, num>{'x': 20, 'y': 20},
                  'width': 170,
                  'height': 15,
                },
                <String, dynamic>{
                  'name': 'link',
                  'type': 'qrcode',
                  'position': <String, num>{'x': 20, 'y': 40},
                  'width': 30,
                  'height': 30,
                },
              ],
            ],
          },
          'inputs': <dynamic>[
            <String, dynamic>{'title': 'Hello', 'link': 'https://pdfme.com'},
          ],
        },
      );
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], 'application/pdf');
      expect(res.headers['x-generate-ms'], isNotNull);
      expect(ascii.decode(res.bodyBytes.sublist(0, 5)), '%PDF-');
    });

    test('a font of the server is used by its name (Myanmar)', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/pdfme/generate',
        <String, dynamic>{
          'template': <String, dynamic>{
            'basePdf': <String, dynamic>{
              'width': 210,
              'height': 297,
              'padding': <int>[0, 0, 0, 0],
            },
            'schemas': <dynamic>[
              <dynamic>[
                <String, dynamic>{
                  'name': 'my',
                  'type': 'text',
                  'fontName': 'NotoSansMyanmar',
                  'position': <String, num>{'x': 20, 'y': 20},
                  'width': 60,
                  'height': 30,
                },
              ],
            ],
          },
          'inputs': <dynamic>[
            <String, dynamic>{'my': 'မင်္ဂလာပါ။ ဒီစာသားက မြန်မာစာ'},
          ],
        },
      );
      expect(res.statusCode, 200);
      expect(latin1.decode(res.bodyBytes), contains('NotoSansMyanmar'));
    });

    test('a table input as a JSON array still gives a PDF', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/pdfme/generate',
        <String, dynamic>{
          'template': <String, dynamic>{
            'basePdf': <String, dynamic>{
              'width': 210,
              'height': 297,
              'padding': <int>[0, 0, 0, 0],
            },
            'schemas': <dynamic>[
              <dynamic>[
                <String, dynamic>{
                  'name': 'rows',
                  'type': 'table',
                  'position': <String, num>{'x': 20, 'y': 20},
                  'width': 170,
                  'height': 30,
                  'head': <String>['Name', 'City'],
                  'headWidthPercentages': <num>[50, 50],
                },
              ],
            ],
          },
          'inputs': <dynamic>[
            <String, dynamic>{
              'rows': <dynamic>[
                <String>['Alice', 'Paris'],
                <String>['Bob', 'Rome'],
              ],
              'skipped': null,
            },
          ],
        },
      );
      expect(res.statusCode, 200);
      expect(ascii.decode(res.bodyBytes.sublist(0, 5)), '%PDF-');
    });

    test('a bad template gives 422 with a message', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/pdfme/generate',
        <String, dynamic>{
          'template': <String, dynamic>{'schemas': <dynamic>[]},
          'inputs': <dynamic>[<String, dynamic>{}],
        },
      );
      expect(res.statusCode, 422);
      expect(api.json(res)['message'], isNotEmpty);
    });

    test('a barcode value that bwip-js refuses gives 422', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/pdfme/generate',
        <String, dynamic>{
          'template': <String, dynamic>{
            'basePdf': <String, dynamic>{
              'width': 210,
              'height': 297,
              'padding': <int>[0, 0, 0, 0],
            },
            'schemas': <dynamic>[
              <dynamic>[
                <String, dynamic>{
                  'name': 'code',
                  'type': 'code128',
                  'position': <String, num>{'x': 20, 'y': 20},
                  'width': 100,
                  'height': 20,
                },
              ],
            ],
          },
          'inputs': <dynamic>[
            <String, dynamic>{'code': 'A' * 501},
          ],
        },
      );
      expect(res.statusCode, 422);
      expect(api.json(res)['message'], isNotEmpty);
    });

    test('inputs that are not a list give 422', () async {
      http.DoxHttpClientResponse res = await api.post(
        '/api/pdfme/generate',
        <String, dynamic>{'template': <String, dynamic>{}, 'inputs': 'nope'},
      );
      expect(res.statusCode, 422);
    });
  });
}
