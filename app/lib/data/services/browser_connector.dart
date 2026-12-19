import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../domain/models/library_models.dart';
import '../repositories/library_repository.dart';

/// Only the folder added by this import may be replaced by the popup.
class _Receipt {
  _Receipt(this.owner, this.itemId, this.assigned);
  final String owner;
  final String itemId;
  String? assigned;
  final expires = DateTime.now().add(const Duration(minutes: 15));
}

class BrowserConnector extends ChangeNotifier {
  BrowserConnector({
    required this.repository,
    required this.clientsFile,
    required this.onChanged,
    this.port = 24196,
  });

  final LibraryRepository repository;
  final File clientsFile;
  final Future<void> Function() onChanged;
  final int port;
  final _random = Random.secure();
  final _clients = <String>{};
  final _receipts = <String, _Receipt>{};
  HttpServer? _server;
  Timer? _expiry;
  int _attempts = 0;
  int _active = 0;
  bool _disposed = false;
  bool starting = false;
  String? error;
  String? pairingCode;

  bool get enabled => _server != null;
  int? get boundPort => _server?.port;
  int get clientCount => _clients.length;

  String _nonce() =>
      base64Url.encode(List.generate(32, (_) => _random.nextInt(256)));
  String _digest(String value) => sha256.convert(utf8.encode(value)).toString();

  Future<void> initialize() async {
    if (clientsFile.existsSync()) await enable();
  }

  Future<void> enable() async {
    if (enabled || starting || _disposed) return;
    starting = true;
    error = null;
    notifyListeners();
    HttpServer? server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      if (_disposed) {
        await server.close(force: true);
        return;
      }
      if (clientsFile.existsSync()) {
        _clients.addAll(
          clientsFile.readAsLinesSync().where((s) => s.length == 64),
        );
      } else {
        clientsFile.createSync(recursive: true);
      }
      server.idleTimeout = const Duration(seconds: 12);
      _server = server;
      server.listen(
        _handle,
        onError: (Object e) => debugPrint('Connector: $e'),
      );
    } on SocketException {
      error = '连接端口 $port 不可用，请关闭其他 Paste 实例后重试。';
    } on FileSystemException {
      await server?.close(force: true);
      error = '无法保存浏览器配对设置。';
    } finally {
      starting = false;
      if (!_disposed) notifyListeners();
    }
  }

  void newCode() {
    if (!enabled) return;
    clearCode();
    _attempts = 0;
    pairingCode = _random.nextInt(100000000).toString().padLeft(8, '0');
    _expiry = Timer(const Duration(minutes: 5), () {
      clearCode();
      notifyListeners();
    });
    notifyListeners();
  }

  void clearCode() {
    _expiry?.cancel();
    pairingCode = null;
  }

  Future<void> disable() async {
    final server = _server;
    _server = null;
    clearCode();
    _clients.clear();
    _receipts.clear();
    try {
      if (clientsFile.existsSync()) clientsFile.deleteSync();
      error = null;
    } on FileSystemException {
      error = '无法移除配对记录，请检查设置文件权限。';
    }
    if (!_disposed) notifyListeners();
    await server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    res.headers.contentType = ContentType.json;
    res.headers.set('Cache-Control', 'no-store');
    res.persistentConnection = false;
    void reply(int status, Object data) {
      res.statusCode = status;
      res.write(jsonEncode(data));
    }

    _active++;
    try {
      final origin = req.headers.value('origin');
      if (!enabled ||
          req.headers.value('host') != '127.0.0.1:$boundPort' ||
          (origin != null &&
              !RegExp(r'^(moz|chrome)-extension://[a-zA-Z0-9-]+$')
                  .hasMatch(origin))) {
        return reply(403, {'error': '来源不允许'});
      }
      if (origin != null) {
        res.headers.set('Access-Control-Allow-Origin', origin);
        res.headers.set(
          'Access-Control-Allow-Headers',
          'Content-Type, Authorization, X-Paste-Connector',
        );
        res.headers.set('Access-Control-Allow-Methods', 'POST');
        if (req.method == 'OPTIONS') {
          res.statusCode = 204;
          return;
        }
      }
      if (req.method != 'POST' ||
          req.headers.value('x-paste-connector') != '1') {
        return reply(403, {'error': '只接受 Paste 扩展请求'});
      }
      if (_active > 4) return reply(429, {'error': '导入繁忙，请稍后重试'});
      final route = req.uri.path;
      if (route == '/v1/pair') {
        final data = await _json(req);
        if (!enabled || _disposed) return;
        if (pairingCode == null || data['code'] != pairingCode) {
          if (++_attempts >= 5 && enabled) {
            clearCode();
            notifyListeners();
          }
          return reply(401, {'error': '配对码无效或已过期，请在 Paste 重新生成'});
        }
        clearCode();
        final token = _nonce();
        final digest = _digest(token);
        clientsFile.writeAsStringSync(
          '$digest\n',
          mode: FileMode.append,
          flush: true,
        );
        _clients.add(digest);
        notifyListeners();
        return reply(200, {'token': token});
      }

      final auth = req.headers.value('authorization') ?? '';
      final owner = _digest(auth.replaceFirst('Bearer ', ''));
      if (!auth.startsWith('Bearer ') || !_clients.contains(owner)) {
        return reply(401, {'error': '请重新配对 Paste'});
      }
      _receipts.removeWhere(
        (_, receipt) => receipt.expires.isBefore(DateTime.now()),
      );
      switch (route) {
        case '/v1/unpair':
          final remaining = _clients.where((id) => id != owner);
          clientsFile.writeAsStringSync(
            remaining.map((id) => '$id\n').join(),
            flush: true,
          );
          _clients.remove(owner);
          _receipts.removeWhere((_, receipt) => receipt.owner == owner);
          notifyListeners();
          reply(200, {'ok': true});
        case '/v1/save':
          final saved = await _save(req, owner);
          if (_disposed || !_clients.contains(owner)) return;
          final ids = (saved['collectionIds'] as List).cast<String>();
          final receipt = _nonce();
          final assigned = saved['duplicate'] == false ? ids.firstOrNull : null;
          _receipts[receipt] = _Receipt(
            owner,
            saved['itemId'] as String,
            assigned,
          );
          await onChanged();
          if (_disposed || !_clients.contains(owner)) return;
          reply(200, {
            ...saved,
            'receipt': receipt,
            'assigned': assigned,
            'collections': _folders(await repository.getCollectionTree())
                .toList(),
          });
        case '/v1/collection':
          final data = await _json(req);
          final receipt = _receipts[data['receipt']];
          if (receipt == null || receipt.owner != owner) {
            return reply(403, {'error': '此次导入已过期，请重新打开扩展'});
          }
          if (!data.containsKey('collectionId') ||
              (data['collectionId'] != null &&
                  data['collectionId'] is! String)) {
            throw const FormatException();
          }
          final newId = data['collectionId'] as String?;
          final item = await repository.getItem(receipt.itemId);
          if (item == null) return reply(404, {'error': '文献已移除'});
          if (newId != null &&
              !_folders(await repository.getCollectionTree())
                  .any((c) => c['id'] == newId)) {
            return reply(400, {'error': '分类已被删除'});
          }
          final previous = receipt.assigned;
          if (newId != previous) {
            final adding = newId != null && !item.collectionIds.contains(newId);
            if (adding) {
              await repository.setItemCollection(item.id, newId, member: true);
            }
            if (previous != null && item.collectionIds.contains(previous)) {
              await repository.setItemCollection(
                item.id,
                previous,
                member: false,
              );
            }
            receipt.assigned = adding ? newId : null;
            if (!_disposed) await onChanged();
          }
          reply(200, {
            'assigned': receipt.assigned,
            'collectionIds':
                (await repository.getItem(item.id))?.collectionIds ?? [],
          });
        default:
          reply(404, {'error': '不支持的操作'});
      }
    } on FormatException {
      reply(400, {'error': '网页数据无效或附件过大'});
    } catch (e) {
      if (!_disposed && enabled) {
        reply(500, {
          'error': e.toString().contains('item_in_trash')
              ? '这篇文献已在回收站中，请先还原'
              : 'Paste 未能保存，请检查文库和附件后重试',
        });
      }
    } finally {
      _active--;
      try {
        await res.close();
      } catch (_) {
        // The popup may have closed while the document was being saved.
      }
    }
  }

  Iterable<Map<String, String>> _folders(
    List<CollectionTreeNode> nodes, [
    String prefix = '',
  ]) sync* {
    for (final node in nodes) {
      final path = prefix + node.collection.name;
      yield {'id': node.collection.id, 'name': path};
      yield* _folders(node.children, '$path / ');
    }
  }

  Future<Map<String, dynamic>> _json(HttpRequest request) async {
    final body = BytesBuilder(copy: false);
    await for (final chunk in request.timeout(const Duration(seconds: 5))) {
      if (body.length + chunk.length > 2048) throw const FormatException();
      body.add(chunk);
    }
    final data = jsonDecode(utf8.decode(body.takeBytes()));
    if (data is! Map<String, dynamic>) throw const FormatException();
    return data;
  }

  // Framing: one bounded UTF-8 JSON line, then optional raw PDF bytes.
  // Only this process chooses the temporary path passed to Rust.
  Future<Map<String, dynamic>> _save(HttpRequest request, String owner) async {
    const maxMeta = 128 * 1024;
    const maxPdf = 64 * 1024 * 1024;
    if (request.contentLength > maxPdf + maxMeta + 1) {
      throw const FormatException();
    }
    final metadata = BytesBuilder(copy: false);
    Map<String, dynamic>? article;
    Directory? dir;
    File? pdf;
    RandomAccessFile? output;
    var size = 0;
    var discarded = 0;
    try {
      await for (final chunk in request.timeout(const Duration(seconds: 15))) {
        var start = 0;
        if (article == null) {
          final end = chunk.indexOf(10);
          final length = end == -1 ? chunk.length : end;
          if (discarded > 0 || metadata.length + length > maxMeta) {
            // Cancelling a request with unread bytes can reset the socket on
            // Windows before the 400 reaches the extension. Drain only a
            // bounded tail, never parsing or storing the rejected upload.
            discarded += chunk.length;
            if (discarded > maxMeta) throw const FormatException();
            continue;
          }
          metadata.add(chunk.sublist(0, length));
          if (end == -1) continue;
          final decoded = jsonDecode(utf8.decode(metadata.takeBytes()));
          if (decoded is! Map<String, dynamic>) throw const FormatException();
          article = decoded;
          start = end + 1;
        }
        if (start == chunk.length) continue;
        size += chunk.length - start;
        if (size > maxPdf) throw const FormatException();
        if (output == null) {
          dir = await Directory.systemTemp.createTemp('paste_web_');
          pdf = File.fromUri(dir.uri.resolve('paper.pdf'));
          output = await pdf.open(mode: FileMode.write);
        }
        await output.writeFrom(chunk, start);
      }
      await output?.close();
      output = null;
      if (article == null || !_clients.contains(owner)) {
        throw const FormatException();
      }
      return await repository.saveBrowserCapture(article, pdfPath: pdf?.path);
    } finally {
      await output?.close();
      await dir?.delete(recursive: true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    clearCode();
    _clients.clear();
    unawaited(_server?.close(force: true));
    _server = null;
    super.dispose();
  }
}
