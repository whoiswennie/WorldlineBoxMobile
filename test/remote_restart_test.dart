import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';
import 'package:worldlinebox_mobile/pairing.dart';
import 'package:worldlinebox_mobile/profile.dart';

void main() {
  test(
    'one QR survives a desktop restart and rotation without a LAN',
    () async {
      final process = await Process.start('node', [
        'node_modules/jiti/lib/jiti-cli.mjs',
        'tests/fixtures/mobile-address-recovery.ts',
      ], workingDirectory: '../WorldlineBox');
      final lines = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      final errors = process.stderr.transform(utf8.decoder).join();
      final parent = Zone.current;
      final visited = <String>[];
      try {
        expect(await lines.moveNext(), isTrue);
        final data = jsonDecode(lines.current) as Json;
        final random = Random.secure();
        final token = List.generate(
          32,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
        final qr = ComputerInvitation.parse(data['invitation'], token);
        await HttpOverrides.runZoned(
          () async {
            final first = await MobileApi.connect(
              qr.computer,
              pairingCode: qr.code,
              deviceName: 'Test phone',
            );
            final saved = jsonEncode(first.profile.toJson());
            expect(first.route.host, 'before.trycloudflare.com');
            expect(first.profile.addressRecovery, isTrue);
            await first.close();
            process.stdin.writeln('restart');
            await process.stdin.flush();
            expect(await lines.moveNext(), isTrue);
            expect(lines.current, 'restarted');
            final reloaded = HostProfile.fromJson(jsonDecode(saved));
            final recovered = await MobileApi.connect(reloaded);
            try {
              expect(recovered.route.local, isFalse);
              expect(recovered.route.host, 'after.trycloudflare.com');
              expect(recovered.profile.remoteHost, recovered.route.host);
              expect(recovered.profile.fingerprint, qr.computer.fingerprint);
              expect(recovered.profile.token, token);
              expect(recovered.profile.routeStamp, greaterThan(0));
              expect(
                visited,
                containsAll(['pkarr.pubky.app', 'pkarr.pubky.org']),
              );
              await recovered.readHostProfile();
            } finally {
              await recovered.close();
            }
          },
          createHttpClient: (context) {
            final client = parent.run(() => HttpClient(context: context));
            client.findProxy = (_) => 'DIRECT';
            client.connectionFactory = (uri, _, _) {
              visited.add(uri.host);
              return Socket.startConnect(
                InternetAddress.loopbackIPv4,
                uri.host == '127.0.0.1' ? uri.port : data['port'] as int,
              );
            };
            return client;
          },
        );
      } finally {
        await process.stdin.close();
        await lines.cancel();
        final exit = await process.exitCode.timeout(
          const Duration(seconds: 8),
          onTimeout: () {
            process.kill();
            return -1;
          },
        );
        expect(exit, 0, reason: await errors);
      }
    },
    skip: Platform.environment['WORLDLINEBOX_RECOVERY_FIXTURE'] == '1'
        ? false
        : 'Requires the adjacent desktop checkout and Node.js.',
  );
}
