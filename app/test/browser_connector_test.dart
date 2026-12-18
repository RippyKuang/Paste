import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paste_app/data/repositories/library_repository.dart';
import 'package:paste_app/data/services/browser_connector.dart';
import 'package:paste_app/data/services/paste_ffi_service.dart';

void main() {
  late Directory temp;
  late HttpClient http;
  late LibraryRepository repo;
  late PasteFfiService ffi;
  late BrowserConnector connector;
  late File clients;
  int reloads = 0;

  BrowserConnector create() => BrowserConnector(
    repository: repo,
    clientsFile: clients,
    port: 0,
    onChanged: () async {
      reloads++;
    },
  );

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('paste_connector_');
    clients = File.fromUri(temp.uri.resolve('clients'));
    ffi = PasteFfiService.open(temp.uri.resolve('vault').toFilePath());
    repo = LibraryRepository(ffi: ffi);
    http = HttpClient()..findProxy = (_) => 'DIRECT';
    reloads = 0;
    connector = create();
    await connector.initialize();
    expect(connector.enabled, isFalse);
    await connector.enable();
    expect(connector.error, isNull);
  });

  tearDown(() {
    http.close(force: true);
    connector.dispose();
    ffi.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<Map<String, dynamic>> post(
    String route,
    Map<String, dynamic> payload, {
    String? token,
    String origin = 'chrome-extension://abcdefghijklmnop',
    int status = 200,
    List<int>? bytes,
  }) async {
    final req = await http.post(
      '127.0.0.1',
      connector.boundPort!,
      '/v1/$route',
    );
    req.headers.set('Origin', origin);
    req.headers.set('X-Paste-Connector', '1');
    if (token != null) req.headers.set('Authorization', 'Bearer $token');
    req.add(utf8.encode(jsonEncode(payload)));
    if (route == 'save') req.add([10]);
    if (bytes != null) req.add(bytes);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    expect(res.statusCode, status, reason: body);
    return jsonDecode(body) as Map<String, dynamic>;
  }

  Future<String> pair() async {
    connector.newCode();
    final response = await post('pair', {'code': connector.pairingCode});
    return response['token'] as String;
  }

  const page = {
    'title': '我的 Vision-Language Model',
    'url': 'https://example.org/paper/1',
    'classify': true,
    'academic': true,
    'doi': '10.1000/one',
  };

  test('blocks web origins, expires codes and can revoke a single persistent pairing', () async {
    connector.newCode();
    final code = connector.pairingCode;
    await post(
      'pair',
      {'code': code},
      origin: 'https://example.org',
      status: 403,
    );
    for (int i = 0; i < 5; i++) {
      await post('pair', {'code': 'invalid'}, status: 401);
    }
    expect(connector.pairingCode, isNull);
    await post('pair', {'code': code}, status: 401);
    final token = await pair();
    expect(connector.pairingCode, isNull);
    expect(clients.readAsStringSync(), isNot(contains(token)));
    final other = await pair();
    connector.dispose();
    connector = create();
    await connector.initialize();
    expect(connector.clientCount, 2);
    await post('save', page, status: 401);
    await post('unpair', {}, token: token);
    expect(connector.clientCount, 1);
    await post('save', page, token: token, status: 401);
    await post('save', page, token: other, origin: 'moz-extension://abc-123');
    await connector.disable();
    expect(clients.existsSync(), isFalse);
    await connector.enable();
    await post('save', page, token: other, status: 401);
    expect(reloads, 1);
  });

  test(
    'a receipt can only replace the new folder for the importing browser',
    () async {
      final token = await pair();
      final other = await pair();
      final vision = await repo.createCollection(name: 'VLM');
      final robot = await repo.createCollection(name: '人形');
      final saved = await post('save', page, token: token);
      expect(saved['assigned'], vision.id);
      expect(saved['title'], page['title']);
      final move = {'collectionId': robot.id, 'receipt': saved['receipt']};
      await post('collection', move, token: other, status: 403);
      await post(
        'collection',
        {...move, 'collectionId': 'gone'},
        token: token,
        status: 400,
      );
      final changed = await post('collection', move, token: token);
      expect(changed['collectionIds'], [robot.id]);
      final again = await post('save', page, token: token);
      expect(again['duplicate'], isTrue);
      expect(again['assigned'], isNull);
      final added = await post('collection', {
        'receipt': again['receipt'],
        'collectionId': vision.id,
      }, token: token);
      expect(added['collectionIds'], unorderedEquals([vision.id, robot.id]));
      final undone = await post('collection', {
        'receipt': again['receipt'],
        'collectionId': null,
      }, token: token);
      expect(undone['collectionIds'], [robot.id]);
      expect(reloads, 5);
    },
  );

  test(
    'saves only uploaded bytes and attaches a real PDF to an existing record',
    () async {
      final token = await pair();
      final source = PasteFfiService.open(
        temp.uri.resolve('fixture').toFilePath(),
      );
      addTearDown(source.dispose);
      final sample = LibraryRepository(ffi: source);
      final demo = await sample.seedDemoWorkspace();
      final path = sample.resolvePdfPath(demo.pdfSha256)!;
      final original = await File(path).readAsBytes();
      await post(
        'save',
        {'title': 'x' * (128 * 1024)},
        token: token,
        status: 400,
      );
      final metadata = await post('save', {
        ...page,
        'pdfPath': path,
      }, token: token);
      expect(metadata['hasPdf'], isFalse);
      final saved = await post('save', page, token: token, bytes: original);
      expect(saved['attached'], isTrue);
      expect(saved['itemId'], metadata['itemId']);
      final item = (await repo.getItem(saved['itemId'] as String))!;
      expect(item.pageCount, greaterThan(0));
      expect(item.pdfSha256, demo.pdfSha256);
      expect(
        await File(repo.resolvePdfPath(item.pdfSha256)!).readAsBytes(),
        original,
      );
      final direct = await post(
        'save',
        {
          'url': 'https://elsewhere.example/download.pdf',
          'title': 'download.pdf',
          'directPdf': true,
        },
        token: token,
        bytes: original,
      );
      expect(direct['itemId'], item.id);
      expect(direct['attached'], isFalse);
      expect(direct['duplicate'], isTrue);
    },
  );
}
