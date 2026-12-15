import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'mobile_api.dart';

String _key(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();
final _digest = RegExp(r'^[a-f0-9]{64}$');

/// One store per pairing, independent of the current IP address or tunnel.
/// User downloads survive Android cache eviction. Re-creatable thumbnails
/// live in the OS cache and have a separate budget.
class CompanionResources {
  CompanionResources(
    String fingerprint,
    String token,
    this.connection, {
    this.base,
  }) : _scope = _key([fingerprint, token]);

  final Directory? base;
  final MobileApi? Function() connection;
  final String _scope;
  late final Future<Directory> _saved = _location(false);
  late final Future<Directory> _temporary = _location(true);
  final _running = <String, Future<Object>>{};
  final _batches = <(String, String), Map<String, Completer<Uint8List>>>{};
  final _queue = <Completer<void>>[];
  int _active = 0;
  int _generation = 0;
  bool _closed = false;
  int _writes = 0;

  Future<Directory> _location(bool temp) async {
    final dir =
        base ??
        (temp
            ? await getTemporaryDirectory()
            : await getApplicationSupportDirectory());
    return Directory(
      '${dir.path}/${temp ? 'chat-thumbnails' : 'companion-resources'}/$_scope',
    );
  }

  void _check(int generation) {
    if (_closed || generation != _generation) {
      throw const MobileException('已停止下载');
    }
  }

  MobileApi get _online =>
      connection() ?? (throw const MobileException('连接电脑后可下载未缓存的表情。'));

  Future<T> _once<T extends Object>(
    String key,
    Future<T> Function(int) work,
  ) async {
    final existing = _running[key];
    if (existing != null) return await existing as T;
    final next = work(_generation);
    _running[key] = next;
    try {
      return await next;
    } finally {
      if (identical(_running[key], next)) _running.remove(key);
    }
  }

  // Leave bandwidth and SSH channels available for live messages.
  Future<T> _limited<T>(int generation, Future<T> Function() run) async {
    if (_active >= 3) {
      final ready = Completer<void>();
      _queue.add(ready);
      await ready.future;
    } else {
      _active++;
    }
    try {
      _check(generation);
      return await run();
    } finally {
      if (_queue.isEmpty) {
        _active--;
      } else {
        _queue.removeAt(0).complete();
      }
    }
  }

  Future<void> _put(File file, List<int> bytes, int generation) async {
    _check(generation);
    await file.parent.create(recursive: true);
    final staging = File('${file.path}.tmp');
    await staging.writeAsBytes(bytes, flush: true);
    _check(generation);
    await staging.rename(file.path);
  }

  Future<Uint8List> avatar(String id, String hash) =>
      _once('avatar:$hash', (generation) async {
        if (!_digest.hasMatch(hash)) throw const FormatException('头像校验信息无效');
        final file = File('${(await _saved).path}/avatar-$hash');
        if (await file.exists() && await file.length() <= 150000) {
          final data = await file.readAsBytes();
          if (sha256.convert(data).toString() == hash) return data;
        }
        final data = await _limited(generation, () => _online.avatar(id, hash));
        if (sha256.convert(data).toString() != hash) {
          throw const MobileException('头像校验失败');
        }
        try {
          await _put(file, data, generation);
        } on FileSystemException {
          /* Can still display in memory. */
        }
        return data;
      });

  Future<List<Json>> items(String room, Json pack) {
    final key = _key([
      pack['builtin'] == true ? null : room,
      pack['id'],
      pack['revision'],
    ]);
    return _once('list:$key', (generation) async {
      final file = File('${(await _saved).path}/list-$key');
      if (await file.exists()) {
        try {
          final cached = objects(jsonDecode(await file.readAsString()));
          if (cached.length == pack['count']) return cached;
        } on FormatException {
          /* Rebuild the affected index only. */
        }
      }
      final result = await _online.stickers(room, packId: pack['id'] as String);
      final items = objects(result['stickers']);
      try {
        await _put(file, utf8.encode(jsonEncode(items)), generation);
      } on FileSystemException {
        /* Usable online. */
      }
      return items;
    });
  }

  String _content(Json item) {
    final hash = item['sha256'];
    if (hash is! String || !_digest.hasMatch(hash)) {
      throw const FormatException('缺少表情校验信息');
    }
    return hash;
  }

  Future<File> _original(Json item) async =>
      File('${(await _saved).path}/sticker-${_content(item)}');

  Future<File?> saved(Json item) async {
    final file = await _original(item);
    final stat = await file.stat();
    return stat.type == FileSystemEntityType.file && stat.size == item['size']
        ? file
        : null;
  }

  Future<File> download(
    String room,
    Json item, {
    Json? message,
    bool Function()? cancelled,
  }) {
    final hash = _content(item);
    return _once('sticker:$hash', (generation) async {
      final existing = await saved(item);
      if (existing != null) return existing;
      final target = await _original(item);
      final partial = File('${target.path}.part');
      final size = item['size'] as int;
      if (size <= 0 || size > 200 * 1024 * 1024) {
        throw const MobileException('表情文件大小无效');
      }
      return _limited(generation, () async {
        await target.parent.create(recursive: true);
        if (!await partial.exists()) await partial.create();
        if (await partial.length() > size) await partial.writeAsBytes([]);
        var failures = 0;
        while (await partial.length() < size) {
          _check(generation);
          if (cancelled?.call() == true) throw const MobileException('已暂停下载');
          final offset = await partial.length();
          final api = connection();
          try {
            if (api == null) throw const SocketException('offline');
            final stream = message == null
                ? api.stickerBytes(
                    room,
                    item['packId'] as String,
                    item['id'] as String,
                    offset,
                  )
                : await api.download(
                    room,
                    message['id'] as String,
                    item['id'] as String,
                    offset: offset,
                  );
            final handle = await partial.open(mode: FileMode.append);
            try {
              var received = offset;
              await for (final chunk in stream.timeout(
                const Duration(seconds: 20),
              )) {
                _check(generation);
                if (cancelled?.call() == true) {
                  throw const MobileException('已暂停下载');
                }
                received += chunk.length;
                if (received > size) {
                  await handle.truncate(0);
                  throw const MobileException('表情文件大小不匹配');
                }
                await handle.writeFrom(chunk);
              }
              if (received < size) throw const SocketException('incomplete');
            } finally {
              await handle.close();
            }
          } catch (error) {
            if (error is MobileException ||
                error is FileSystemException ||
                ++failures > 3) {
              rethrow;
            }
            await Future<void>.delayed(
              Duration(milliseconds: 500 * (1 << failures)),
            );
          }
        }
        if ((await sha256.bind(partial.openRead()).first).toString() != hash) {
          await partial.delete();
          throw const MobileException('表情文件校验失败，请重试。');
        }
        _check(generation);
        return partial.rename(target.path);
      });
    });
  }

  /// Group visible missing previews into a single request per page.
  Future<Uint8List> _poster(String room, Json item, int generation) {
    final scope = (room, item['packId'] as String);
    final group = _batches.putIfAbsent(scope, () => {});
    final id = item['id'] as String;
    if (group.isEmpty) {
      Timer(const Duration(milliseconds: 24), () async {
        _batches.remove(scope);
        final ids = group.keys.toList();
        for (var i = 0; i < ids.length; i += 24) {
          final page = ids.sublist(i, min(i + 24, ids.length));
          try {
            final result = await _limited(
              generation,
              () => _online.stickerPreviews(room, scope.$2, page),
            );
            for (final key in page) {
              final data = result[key];
              if (data is String && data.isNotEmpty) {
                group[key]!.complete(base64Decode(data));
              } else {
                group[key]!.completeError(const MobileException('预览不可用'));
              }
            }
          } catch (error) {
            for (final key in page) {
              if (!group[key]!.isCompleted) group[key]!.completeError(error);
            }
          }
        }
      });
    }
    return group.putIfAbsent(id, () => Completer<Uint8List>()).future;
  }

  Future<File> messageThumbnail(Json message, Json item, String fallbackKey) {
    return thumbnail(
      item['sha256'] as String? ?? fallbackKey,
      () => _limited(_generation, () async {
        final response = await _online.download(
          message['conversationId'] as String,
          message['id'] as String,
          item['id'] as String,
          thumbnail: true,
        );
        final bytes = BytesBuilder(copy: false);
        await for (final part in response.timeout(
          const Duration(seconds: 20),
        )) {
          bytes.add(part);
          if (bytes.length > 4 * 1024 * 1024) {
            throw const MobileException('图片过大，请下载查看。');
          }
        }
        return bytes.takeBytes();
      }),
    );
  }

  Future<File> poster(String room, Json item) =>
      thumbnail(_content(item), () => _poster(room, item, _generation));

  Future<File> thumbnail(String identity, Future<Uint8List> Function() fetch) {
    final name = _key(identity);
    return _once('thumb:$name', (generation) async {
      final file = File('${(await _temporary).path}/$name');
      if (await file.exists() && await file.length() > 0) return file;
      _check(generation);
      final bytes = await fetch();
      if (bytes.isEmpty || bytes.length > 4 * 1024 * 1024) {
        throw const MobileException('图片预览不可用');
      }
      await _put(file, bytes, generation);
      if (++_writes % 128 == 1) unawaited(_trim(file.parent));
      return file;
    });
  }

  Future<void> _trim(Directory folder) async {
    try {
      final files = <(File, FileStat)>[];
      await for (final entry in folder.list(followLinks: false)) {
        if (entry is File && !entry.path.endsWith('.tmp')) {
          files.add((entry, await entry.stat()));
        }
      }
      files.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      var bytes = 0;
      for (final file in files) {
        bytes += file.$2.size;
        if (bytes > 96 * 1024 * 1024) await file.$1.delete();
      }
    } on FileSystemException {
      /* Android may have evicted the cache. */
    }
  }

  void dispose() {
    _closed = true;
    _generation++;
  }

  Future<void> clear() async {
    _generation++;
    await Future.wait(
      _running.values.toList().map(
        (f) => f.then<void>((_) {}, onError: (Object _) {}),
      ),
    );
    for (final dir in [await _saved, await _temporary]) {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }
}
