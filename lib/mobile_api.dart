import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';

import 'profile.dart';
import 'address_recovery.dart';
import 'computer_connection.dart';
import 'websocket_ssh.dart';

typedef Json = Map<String, dynamic>;

List<Json> objects(dynamic value) =>
    value is List ? value.whereType<Json>().toList() : [];
Json object(dynamic value) => value is Json ? value : const {};

// Keep cancellation connected to the HTTP body even while only heartbeat
// comments arrive. An await-for loop cannot exit until its next yield.
Stream<Json> decodeMobileEvents(Stream<List<int>> bytes) => bytes
    .timeout(const Duration(seconds: 40))
    .transform(utf8.decoder)
    .transform(const LineSplitter())
    .where((line) => line.startsWith('data: '))
    .map((line) => object(jsonDecode(line.substring(6))));

class MobileException implements Exception {
  const MobileException(this.message, {this.status, this.retryable = false});
  final String message;
  final int? status;
  final bool retryable;
  @override
  String toString() => message;
}

class MobileApi {
  MobileApi._(
    this._client,
    this._server,
    this._token,
    this.route,
    this.profile,
  );
  final ComputerRoute route;
  HostProfile profile;

  final SSHClient _client;
  final ServerSocket _server;
  final String _token;
  // Local forwarded requests contain device credentials. Keep them on loopback.
  final _http = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..maxConnectionsPerHost = 7
    ..idleTimeout = const Duration(seconds: 12)
    ..connectionTimeout = const Duration(seconds: 12);
  final Set<Socket> _sockets = {};
  bool _closed = false;
  HttpClient? _fileClient;
  int? _filePort;
  DateTime? _retryFileRoute;
  bool get usesLanFileRoute =>
      _fileClient != null &&
      (_retryFileRoute == null || !DateTime.now().isBefore(_retryFileRoute!));
  int maxUploadBytes = 0;
  int uploadChunkBytes = 256 * 1024;
  bool supportsInbox = false;
  bool deviceChat = false;
  bool supportsTopicApps = false;
  bool attachmentThumbnails = false;
  bool downloadsOriginal = false;
  bool pagedSpeech = false;
  bool companionResources = false;
  bool callCamera = false;
  ({String version, Map<String, Json> people})? _profiles;
  ({String version, List<Json> packs})? _lastCatalog;

  static Future<MobileApi> connect(
    HostProfile profile, {
    String? pairingCode,
    String? deviceName,
    bool localOnly = false,
    List<LanEndpoint>? nearby,
  }) async {
    RemoteHint? recovered;
    final api = await connectComputer<MobileApi>(
      profile,
      (route) {
        final hint = recovered;
        final candidate =
            !route.local && hint != null && hint.host == route.host
            ? profile.withRoutes(remote: hint.host, routeStamp: hint.stamp)
            : profile;
        return _dial(candidate, route, pairingCode);
      },
      localOnly: localOnly,
      discover: nearby == null ? discoverComputer : (_) async => nearby,
      recover: pairingCode != null || !profile.addressRecovery
          ? null
          : () async {
              recovered = await recoverAddress(profile);
              return recovered?.host;
            },
      discard: (unused) => unused.close(),
    );
    if (pairingCode == null) return api;
    // Only the selected authenticated route can consume the single-use QR.
    try {
      await api._json(
        'POST',
        'pair',
        data: {'code': pairingCode, 'token': profile.token, 'name': deviceName},
      );
    } finally {
      await api.close();
    }
    return _dial(profile, api.route, null);
  }

  static Future<MobileApi> pairNearby(
    HostProfile profile,
    String deviceName,
    Future<void> cancelled, {
    required void Function() onRequest,
  }) async {
    var stopped = false;
    SSHClient? active;
    unawaited(
      cancelled.then((_) {
        stopped = true;
        active?.close();
      }),
    );
    var mismatch = false;
    for (final address in profile.localRoutes) {
      if (stopped) break;
      var submitted = false;
      try {
        final socket = await SSHSocket.connect(
          address.host,
          address.port,
          timeout: const Duration(seconds: 3),
        );
        if (stopped) {
          socket.destroy();
          break;
        }
        final client = active = SSHClient(
          socket,
          username: 'nearby:$deviceName',
          onPasswordRequest: () {
            if (stopped) return null;
            submitted = true;
            onRequest();
            return profile.token;
          },
          onVerifyHostKey: (type, key) {
            final matches =
                type == 'ssh-ed25519' &&
                utf8.decode(key) == profile.fingerprint;
            if (!matches) mismatch = true;
            return matches;
          },
          algorithms: const SSHAlgorithms(hostkey: [SSHHostkeyType.ed25519]),
          handshakeTimeout: const Duration(seconds: 6),
          authTimeout: const Duration(seconds: 65),
        );
        unawaited(client.done.then<void>((_) {}, onError: (Object _) {}));
        await client.authenticated;
      } catch (_) {
        if (submitted) {
          throw const MobileException('电脑未确认配对，或请求已过期。请在两端核对连接码后重试。');
        }
        continue;
      } finally {
        active?.close();
        active = null;
      }
      return _dial(profile, (
        host: address.host,
        port: address.port,
        local: true,
      ), null);
    }
    if (mismatch) throw const MobileException('局域网地址的 SSH 主机指纹不匹配，请刷新电脑列表。');
    throw nearbyUnreachable(profile.localRoutes);
  }

  static MobileException nearbyUnreachable(List<LanEndpoint> addresses) {
    final targets = addresses
        .map((address) => '${address.host}:${address.port}')
        .join('、');
    return MobileException(
      '无法从手机连接 $targets。请核对电脑「设备连接」里的局域网配对地址，并确认 Windows 防火墙允许同一子网的手机连接。',
    );
  }

  static Future<MobileApi> _dial(
    HostProfile profile,
    ComputerRoute route,
    String? pairingCode,
  ) async {
    final identities = <SSHKeyPair>[];
    try {
      if (profile.privateKey.isNotEmpty) {
        identities.addAll(
          SSHKeyPair.fromPem(
            profile.privateKey.trim(),
            profile.passphrase.isEmpty ? null : profile.passphrase,
          ),
        );
      }
    } catch (_) {
      throw const MobileException('无法读取 SSH 私钥，请检查文件和口令。');
    }

    final socket = !route.local
        ? await WebSocketSsh.connect(route.host)
        : await SSHSocket.connect(
            route.host,
            route.port,
            timeout: const Duration(seconds: 3),
          );
    var fingerprintMismatch = false;
    final client = SSHClient(
      socket,
      username: pairingCode == null ? profile.username : 'pair',
      onPasswordRequest: identities.isEmpty
          ? () => pairingCode ?? profile.token
          : null,
      identities: identities,
      onVerifyHostKey: (type, fingerprint) {
        final matches =
            type == 'ssh-ed25519' &&
            utf8.decode(fingerprint) == profile.fingerprint;
        fingerprintMismatch = !matches;
        return matches;
      },
      algorithms: const SSHAlgorithms(hostkey: [SSHHostkeyType.ed25519]),
      handshakeTimeout: const Duration(seconds: 15),
      authTimeout: const Duration(seconds: 15),
    );
    // Authentication and transport shutdown can both fail during the handshake.
    unawaited(client.done.then<void>((_) {}, onError: (Object _) {}));
    MobileApi? api;
    try {
      await client.authenticated;
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      api = MobileApi._(client, server, profile.token, route, profile);
      final connection = api;
      server.listen(
        (socket) => unawaited(connection._forward(socket, profile.apiPort)),
      );
      unawaited(
        client.done.then(
          (_) => connection.close(),
          onError: (Object _) => connection.close(),
        ),
      );
      if (pairingCode != null) return api;
      final health = await api
          ._json('GET', 'health')
          .timeout(const Duration(seconds: 12));
      if (health['protocol'] != 1) throw const MobileException('电脑端移动协议版本不兼容。');
      api.deviceChat = health['deviceChat'] == true;
      final files = object(health['lanTransfers']);
      if (route.local &&
          validPort(files['port']) &&
          files['sha256'] is String &&
          RegExp(r'^[0-9a-f]{64}$').hasMatch(files['sha256'])) {
        final port = files['port'] as int;
        // No system roots or proxy. Only the cert announced by the pinned SSH peer is trusted.
        api._filePort = port;
        api._fileClient =
            HttpClient(context: SecurityContext(withTrustedRoots: false))
              ..connectionTimeout = const Duration(seconds: 3)
              ..maxConnectionsPerHost = 4
              ..findProxy = ((_) => 'DIRECT')
              ..badCertificateCallback = (cert, host, peerPort) =>
                  host == route.host &&
                  peerPort == port &&
                  sha256.convert(cert.der).toString() == files['sha256'];
      }
      api.uploadChunkBytes =
          ((health['uploadChunkBytes'] as int?) ?? 256 * 1024).clamp(
            32 * 1024,
            8 * 1024 * 1024,
          );
      api.maxUploadBytes = health['maxUploadBytes'] as int;
      api.attachmentThumbnails = health['attachmentThumbnails'] == true;
      api.downloadsOriginal = health['downloadOriginal'] == true;
      api.supportsInbox = health['inbox'] == true;
      api.supportsTopicApps = health['topicApps'] == true;
      api.pagedSpeech = health['pagedSpeech'] == true;
      api.companionResources = health['companionResources'] == true;
      api.callCamera = health['callCamera'] == true;
      api.profile = profile
          .withHealth(health)
          .withRoutes(
            local: [if (route.local) (host: route.host, port: route.port)],
          );
      return api;
    } catch (_) {
      if (api != null) {
        await api.close();
      } else {
        try {
          await client.close();
        } catch (_) {}
      }
      if (fingerprintMismatch) {
        throw const MobileException('SSH 主机指纹不匹配，请在电脑上重新核对。');
      }
      rethrow;
    }
  }

  Future<void> releasePairing() async {
    await _json('DELETE', 'profile');
  }

  // Only a positive acknowledgement from the pinned PC proves a pairing is gone.
  // Paused, offline and older PCs cannot produce this acknowledgement.
  static Future<bool> confirmedRemoved(
    HostProfile profile, {
    List<LanEndpoint>? nearby,
  }) async {
    try {
      return await connectComputer(
        profile,
        (route) async {
          final socket = route.local
              ? await SSHSocket.connect(
                  route.host,
                  route.port,
                  timeout: const Duration(seconds: 3),
                )
              : await WebSocketSsh.connect(route.host);
          final client = SSHClient(
            socket,
            username: 'check-removed',
            onPasswordRequest: () => profile.token,
            onVerifyHostKey: (type, fingerprint) =>
                type == 'ssh-ed25519' &&
                utf8.decode(fingerprint) == profile.fingerprint,
            algorithms: const SSHAlgorithms(hostkey: [SSHHostkeyType.ed25519]),
            handshakeTimeout: const Duration(seconds: 6),
            authTimeout: const Duration(seconds: 6),
          );
          unawaited(client.done.then<void>((_) {}, onError: (Object _) {}));
          try {
            await client.authenticated;
            return true;
          } finally {
            client.close();
          }
        },
        localOnly: nearby != null,
        discover: nearby == null ? discoverComputer : (_) async => nearby,
      );
    } catch (_) {
      return false;
    }
  }

  Future<String?> currentRemoteHost() async {
    final host = (await _json('GET', 'health'))['remoteHost'];
    return validRemoteHost(host) ? host as String : null;
  }

  Future<HostProfile> readHostProfile({HostProfile? base}) async =>
      (base ?? profile).withHealth(
        await _json('GET', 'health').timeout(const Duration(seconds: 10)),
      );

  Future<void> _forward(Socket socket, int port) async {
    if (_closed || _sockets.length >= 16) {
      socket.destroy();
      return;
    }
    _sockets.add(socket);
    SSHForwardChannel? channel;
    StreamSubscription<List<int>>? upstream;
    StreamSubscription<List<int>>? downstream;
    final finished = Completer<void>();
    void finish() {
      if (!finished.isCompleted) finished.complete();
    }

    try {
      channel = await _client
          .forwardLocal('127.0.0.1', port)
          .timeout(const Duration(seconds: 10));
      if (_closed) return;
      final tunnel = channel;
      upstream = socket.listen(
        tunnel.sink.add,
        onError: (Object _) => finish(),
        onDone: finish,
      );
      downstream = tunnel.stream.listen(
        socket.add,
        onError: (Object _) => finish(),
        onDone: () async {
          try {
            await socket.flush();
          } catch (_) {}
          finish();
        },
      );
      unawaited(
        socket.done.then((_) => finish(), onError: (Object _) => finish()),
      );
      await finished.future;
    } catch (_) {
      // The calling HTTP request observes the closed tunnel.
    } finally {
      await upstream?.cancel();
      await downstream?.cancel();
      channel?.destroy();
      socket.destroy();
      _sockets.remove(socket);
    }
  }

  Future<HttpClientRequest> _open(
    String method,
    String route, [
    Map<String, String>? query,
  ]) async {
    if (_closed) throw const MobileException('电脑连接已断开。');
    final uri = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: _server.port,
      path: '/mobile/v1/$route',
      queryParameters: query,
    );
    final isFile =
        const {
          'files',
          'upload',
          'avatar',
          'sticker',
          'sticker-previews',
          'call-camera',
        }.contains(route) ||
        callCamera && route == 'speech';
    if (isFile && usesLanFileRoute) {
      try {
        final direct = await _fileClient!.openUrl(
          method,
          uri.replace(scheme: 'https', host: this.route.host, port: _filePort),
        );
        direct.followRedirects = false;
        direct.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
        return direct;
      } on IOException {
        // No request body has been sent. Keep this transfer on the paired SSH connection.
        _retryFileRoute = DateTime.now().add(const Duration(minutes: 1));
      }
    }
    final request = await _http.openUrl(method, uri);
    request.followRedirects = false;
    request.persistentConnection =
        isFile || route == 'requests' || route == 'health';
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
    return request;
  }

  Future<bool> sendCameraFrame(
    String room,
    String session,
    int sequence,
    Uint8List? bytes, {
    Future<void>? cancel,
  }) async {
    var cancelled = false;
    HttpClientRequest? active;
    unawaited(
      cancel?.then((_) {
        cancelled = true;
        active?.abort();
      }),
    );
    final request = await _open(
      bytes == null ? 'DELETE' : 'PUT',
      'call-camera',
      {'conversationId': room, 'session': session, 'seq': sequence.toString()},
    );
    if (cancelled) {
      request.abort();
      return false;
    }
    active = request;
    if (bytes != null) {
      request.headers.contentType = ContentType('image', 'jpeg');
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final result = await request
        .close()
        .then(_readJson)
        .timeout(
          Duration(milliseconds: route.local ? 1800 : 5000),
          onTimeout: () {
            request.abort();
            throw const MobileException('画面传输超时。');
          },
        );
    return result['accepted'] == true;
  }

  Future<Json> _readJson(HttpClientResponse response) async {
    // Receiving headers alone does not mean the tunnel is still delivering
    // bytes. Bound an idle response body so refresh and outbox can recover.
    final body = await utf8.decoder
        .bind(response.timeout(const Duration(seconds: 45)))
        .join();
    final decoded = object(jsonDecode(body));
    if (response.statusCode >= 300 || decoded['ok'] != true) {
      throw MobileException(
        decoded['error'] as String? ?? '电脑拒绝了请求。',
        status: response.statusCode,
        retryable: decoded['retryable'] == true,
      );
    }
    return decoded;
  }

  Future<Json> _json(
    String method,
    String route, {
    Json? data,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final request = await _open(method, route, query);
    if (data != null) {
      final bytes = utf8.encode(jsonEncode(data));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close().timeout(
      timeout,
      onTimeout: () {
        request.abort();
        throw const MobileException('电脑响应超时，请重试。');
      },
    );
    return _readJson(response);
  }

  Future<Json> deviceMessages({int? before}) => _json('GET', 'device-chat',
      query: before == null ? null : {'before': '$before'});

  Future<Json> sendDeviceMessage(String content, List<Json> files) =>
      _json('POST', 'device-chat', data: {'content': content, 'files': files});

  Future<Uint8List> deviceFile(String id) async {
    final data = await _json('GET', 'device-chat', query: {'file': id});
    return base64Decode(data['data'] as String);
  }

  Future<Json> request(String type, [Json fields = const {}]) async {
    final resources =
        companionResources &&
        type == 'state' &&
        !fields.containsKey('before') &&
        !fields.containsKey('callAfter');
    // Capture the exact base used by this request. Another room can finish
    // its refresh while this response is still crossing the tunnel.
    final profiles = _profiles;
    final catalog = _lastCatalog;
    final result = await _json(
      'POST',
      type == 'message.send' && fields['camera'] != null
          ? 'call-camera'
          : 'requests',
      data: {
        'type': type,
        ...fields,
        if (resources)
          'resources': {
            'profiles': ?profiles?.version,
            'packs': ?catalog?.version,
          },
      },
      timeout: type == 'topic.compact'
          ? const Duration(minutes: 4)
          : const Duration(seconds: 45),
    );
    if (!resources) return result;
    final state = object(result['snapshot']);
    if (state['profileVersion'] case final String version) {
      final people = objects(state['companions']);
      if (profiles != null && profiles.version == version) {
        for (final person in people) {
          person.addAll(profiles.people[person['id']] ?? const {});
        }
      } else {
        _profiles = (
          version: version,
          people: {
            for (final p in people)
              p['id'] as String: {
                for (final key in [
                  'avatarHash',
                  'portraitId',
                  'summary',
                  'work',
                ])
                  if (p[key] != null) key: p[key],
              },
          },
        );
      }
    }
    if (state['packsVersion'] case final String version) {
      if (catalog != null && catalog.version == version) {
        state['stickerPacks'] = catalog.packs;
      } else {
        _lastCatalog = (
          version: version,
          packs: objects(state['stickerPacks']),
        );
      }
    }
    return result;
  }

  Future<Json> uploadPart(
    String room,
    String id,
    String name,
    int total,
    int offset,
    List<int> bytes,
  ) async {
    final request = await _open('PUT', 'upload', {
      'conversationId': room,
      'id': id,
      'name': name,
      'total': '$total',
      'offset': '$offset',
    });
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close().timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        request.abort();
        throw const MobileException('上传暂时中断。');
      },
    );
    return _readJson(response);
  }

  Future<Json> cancelUpload(String room, String id) =>
      _json('DELETE', 'upload', query: {'conversationId': room, 'id': id});

  Future<Json> uploadStatus(String room, String id) =>
      _json('GET', 'upload', query: {'conversationId': room, 'id': id});

  Future<Json> browserTabs(String room, {String? tabId}) => _json(
    'GET',
    'browser-tabs',
    query: {'conversationId': room, 'tabId': ?tabId},
  );

  Future<Json> cardMusic(
    String room,
    String message,
    String card, {
    String? track,
  }) => _json(
    'GET',
    'card-music',
    query: {
      'conversationId': room,
      'messageId': message,
      'cardId': card,
      'trackId': ?track,
    },
  );

  Future<Json> stickers(String room, {String? packId}) => _json(
    'GET',
    'stickers',
    query: {'conversationId': room, 'packId': ?packId},
  );

  Future<Json> stickerPreviews(
    String room,
    String packId,
    List<String> ids,
  ) async => object(
    (await _json(
      'POST',
      'sticker-previews',
      query: {'conversationId': room},
      data: {'packId': packId, 'ids': ids},
      timeout: const Duration(seconds: 20),
    ))['previews'],
  );

  Future<Uint8List> avatar(String id, String hash) async {
    final request = await _open('GET', 'avatar', {'id': id, 'hash': hash});
    try {
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      if (response.statusCode != 200 || response.contentLength > 150000) {
        throw MobileException('头像暂不可用', status: response.statusCode);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final part in response.timeout(const Duration(seconds: 15))) {
        bytes.add(part);
        if (bytes.length > 150000) throw const MobileException('头像过大');
      }
      return bytes.takeBytes();
    } catch (_) {
      request.abort();
      rethrow;
    }
  }

  Stream<List<int>> stickerBytes(
    String room,
    String packId,
    String id,
    int offset,
  ) async* {
    final request = await _open('GET', 'sticker', {
      'conversationId': room,
      'packId': packId,
      'id': id,
    });
    if (offset > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
    }
    try {
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (offset == 0
          ? response.statusCode != 200
          : response.statusCode != 206 ||
                !(response.headers.value(HttpHeaders.contentRangeHeader) ?? '')
                    .startsWith('bytes $offset-')) {
        throw MobileException('表情暂不可用', status: response.statusCode);
      }
      yield* response.timeout(const Duration(seconds: 20));
    } catch (_) {
      request.abort();
      rethrow;
    }
  }

  Stream<List<int>> speech(
    String room,
    String message, {
    String? part,
    int? pageIndex,
    Future<void>? cancel,
  }) async* {
    final request = await _open('GET', 'speech', {
      'conversationId': room,
      'messageId': message,
      'partId': ?part,
      'pageIndex': ?pageIndex?.toString(),
    });
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
    if (cancel != null) unawaited(cancel.then((_) => request.abort()));
    try {
      final response = await request.close().timeout(
        const Duration(seconds: 50),
      );
      if (response.statusCode != 200) await _readJson(response);
      yield* response.timeout(const Duration(seconds: 35));
    } finally {
      request.abort();
    }
  }

  Future<String> transcribe(String room, Uint8List bytes) async {
    final request = await _open('POST', 'speech', {'conversationId': room});
    try {
      request.contentLength = bytes.length;
      request.headers.contentType = ContentType('audio', 'wav');
      request.add(bytes);
      final response = await request.close().timeout(
        const Duration(seconds: 135),
      );
      return (await _readJson(response))['text'] as String? ?? '';
    } finally {
      request.abort();
    }
  }

  Stream<Json> events(String? conversationId, {bool inbox = false}) async* {
    final request = await _open('GET', 'events', {
      if (inbox) 'inbox': '1',
      'conversationId': ?conversationId,
    });
    final response = await request.close().timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        request.abort();
        throw const MobileException('连接电脑事件流超时。');
      },
    );
    try {
      if (response.statusCode != 200) await _readJson(response);
      yield* decodeMobileEvents(response);
    } finally {
      request.abort();
    }
  }

  Future<Json> upload(
    String conversationId,
    String name,
    int size,
    Stream<List<int>> bytes,
  ) async {
    if (size < 0 || size > maxUploadBytes) {
      throw const MobileException('文件超过电脑允许的上传大小。');
    }
    final request = await _open('PUT', 'files', {
      'conversationId': conversationId,
      'name': name,
    });
    request.contentLength = size;
    request.headers.contentType = ContentType.binary;
    try {
      await request.addStream(bytes.timeout(const Duration(seconds: 60)));
      final result = await request.close().timeout(const Duration(minutes: 3));
      return object((await _readJson(result))['attachment']);
    } catch (_) {
      request.abort();
      rethrow;
    }
  }

  Future<HttpClientResponse> download(
    String conversationId,
    String messageId,
    String id, {
    int offset = 0,
    bool thumbnail = false,
  }) async {
    final request = await _open('GET', 'files', {
      'conversationId': conversationId,
      'messageId': messageId,
      'id': id,
      if (thumbnail) 'thumbnail': '1',
    });
    if (offset > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
    }
    final response = await request.close().timeout(
      const Duration(seconds: 45),
      onTimeout: () {
        request.abort();
        throw const MobileException('电脑未开始传输附件。');
      },
    );
    if (response.statusCode != 200 && response.statusCode != 206) {
      await response.drain<void>();
      throw MobileException('此附件暂时无法下载。', status: response.statusCode);
    }
    return response;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _fileClient?.close(force: true);
    _http.close(force: true);
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    await _server.close();
    try {
      await _client.close();
    } catch (_) {}
  }
}
