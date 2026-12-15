import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pinenacl/ed25519.dart' show Signature, SigningKey, VerifyKey;
import 'package:pointycastle/export.dart'
    show AEADParameters, AESEngine, GCMBlockCipher, KeyParameter;

import 'profile.dart';

typedef RemoteHint = ({String host, int stamp});
typedef RelayRead = Future<Uint8List?> Function(Uri);

const _relays = ['pkarr.pubky.app', 'pkarr.pubky.org'];
const _alphabet = 'ybndrfg8ejkmcpqxot1uwisza345h769';
final _temporary = RegExp(
  r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.trycloudflare\.com$',
);

String _zBase32(List<int> bytes) {
  final text = StringBuffer();
  var bits = 0, value = 0;
  for (final byte in bytes) {
    value = (value << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      text.write(_alphabet[(value >> bits) & 31]);
    }
  }
  if (bits > 0) text.write(_alphabet[(value << (5 - bits)) & 31]);
  return text.toString();
}

Future<Uint8List?> _readRelay(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  Future<Uint8List?> read() async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    final response = await request.close();
    if (response.statusCode != 200 || response.contentLength > 1072) {
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 1072) return null;
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  try {
    return await read().timeout(const Duration(seconds: 6));
  } finally {
    client.close(force: true);
  }
}

// Accept only the desktop's single TXT answer. Hints never replace the SSH pin.
RemoteHint? _decode(
  Uint8List packet,
  String key,
  VerifyKey verify,
  Uint8List secret,
  int now,
  int previous,
) {
  const offset = 77;
  if (packet.length < 72 + offset + 29 || packet.length > 1072) return null;
  final stamp = ByteData.sublistView(packet, 64, 72).getUint64(0);
  if (stamp <= previous ||
      stamp < now - const Duration(hours: 1).inMicroseconds ||
      stamp > now + const Duration(minutes: 5).inMicroseconds) {
    return null;
  }
  final dns = Uint8List.sublistView(packet, 72);
  final length = dns.length - offset;
  const response = [0, 0, 132, 0, 0, 0, 0, 1, 0, 0, 0, 0];
  const txt = [0, 0, 16, 0, 1, 0, 0, 0, 60, 0];
  final header = [
    ...response,
    key.length,
    ...ascii.encode(key),
    ...txt,
    length + 1,
    length,
  ];
  for (var i = 0; i < header.length; i++) {
    if (dns[i] != header[i]) return null;
  }
  if (!verify.verify(
    signature: Signature(packet.sublist(0, 64)),
    message: Uint8List.fromList([
      ...ascii.encode('3:seqi${stamp}e1:v${dns.length}:'),
      ...dns,
    ]),
  )) {
    return null;
  }
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      false,
      AEADParameters(
        KeyParameter(secret),
        128,
        dns.sublist(offset, offset + 12),
        packet.sublist(64, 72),
      ),
    );
  final host = ascii.decode(cipher.process(dns.sublist(offset + 12)));
  return _temporary.hasMatch(host) ? (host: host, stamp: stamp) : null;
}

Future<RemoteHint?> recoverAddress(
  HostProfile profile, {
  RelayRead read = _readRelay,
  DateTime? now,
}) async {
  if (!profile.addressRecovery ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(profile.token) ||
      (profile.remoteHost != null &&
          !_temporary.hasMatch(profile.remoteHost!))) {
    return null;
  }
  final hash = sha256.convert(utf8.encode(profile.token)).bytes;
  Uint8List derive(String label) => Uint8List.fromList(
    Hmac(sha256, hash)
        .convert(
          utf8.encode('worldlinebox/route/v1/$label/${profile.fingerprint}'),
        )
        .bytes,
  );
  final verify = SigningKey.fromSeed(derive('sign')).verifyKey;
  final key = _zBase32(verify);
  final secret = derive('seal');
  final time = (now ?? DateTime.now()).microsecondsSinceEpoch;
  final candidates = await Future.wait(
    _relays.map((relay) async {
      try {
        final packet = await read(Uri.https(relay, '/$key'));
        if (packet == null) return null;
        return _decode(packet, key, verify, secret, time, profile.routeStamp);
      } catch (_) {
        return null; // A single unreachable, corrupt or stale relay is harmless.
      }
    }),
  );
  RemoteHint? newest;
  for (final hint in candidates.nonNulls) {
    if (newest == null || hint.stamp > newest.stamp) newest = hint;
  }
  return newest;
}
