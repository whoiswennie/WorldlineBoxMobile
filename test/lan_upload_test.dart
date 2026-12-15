import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';
import 'package:worldlinebox_mobile/profile.dart';
import 'package:worldlinebox_mobile/resumable_upload.dart';

// The desktop tests/fixtures/mobile-lan-files.ts fixture supplies this temporary profile.
void main() {
  final fixture = Platform.environment['WORLDLINEBOX_LAN_UPLOAD_FIXTURE'];
  test(
    'uploads and downloads over pinned LAN HTTPS and verifies both copies',
    () async {
      final profile = HostProfile.fromJson(
        jsonDecode(await File(fixture!).readAsString()),
      );
      final api = await MobileApi.connect(profile, localOnly: true);
      final temp = await Directory.systemTemp.createTemp('wlb-lan-upload-');
      try {
        expect(api.route.local, isTrue);
        expect(api.usesLanFileRoute, isTrue);
        expect(api.callCamera, isTrue);
        final frame = await File('$fixture.jpg').readAsBytes();
        final session = const Uuid().v4();
        final timings = <int>[];
        for (var seq = 1; seq <= 12; seq++) {
          final time = Stopwatch()..start();
          expect(
            await api.sendCameraFrame('fixture', session, seq, frame),
            isTrue,
          );
          timings.add(time.elapsedMilliseconds);
        }
        timings.sort();
        final ask = Stopwatch()..start();
        await api.request('message.send', {
          'surface': 'call',
          'requestId': const Uuid().v4(),
          'conversationId': 'fixture',
          'content': '看看画面',
          'camera': {
            'session': session,
            'seq': 13,
            'jpeg': base64Encode(frame),
          },
        });
        // ignore: avoid_print
        print(
          'LAN fixture camera ${frame.length} bytes median ${timings[6]} ms, question ${ask.elapsedMilliseconds} ms',
        );
        await api.sendCameraFrame('fixture', session, 14, null);
        expect(api.usesLanFileRoute, isTrue);
        final packs = objects((await api.stickers('fixture'))['packs']);
        final pack = packs.first['id'] as String;
        final item = objects(
          (await api.stickers('fixture', packId: pack))['stickers'],
        ).first;
        final id = item['id'] as String;
        final previews = await api.stickerPreviews('fixture', pack, [id]);
        expect(base64Decode(previews[id]), isNotEmpty);
        final digest = await sha256
            .bind(api.stickerBytes('fixture', pack, id, 0))
            .first;
        expect(digest.toString(), item['sha256']);
        expect(api.usesLanFileRoute, isTrue);
        final block = Uint8List.fromList(
          List.generate(1 << 20, (i) => i % 251),
        );
        for (final mib in [
          2,
          int.parse(Platform.environment['WORLDLINEBOX_TEST_MIB'] ?? '201'),
        ]) {
          final file = File('${temp.path}/${mib}MiB.zip');
          final writer = await file.open(mode: FileMode.write);
          for (var i = 0; i < mib; i++) {
            await writer.writeFrom(block);
          }
          await writer.close();
          final digest = await sha256.bind(file.openRead()).first;
          final stat = await file.stat();
          final watch = Stopwatch()..start();
          final result = await resumeUpload(
            id: const Uuid().v4(),
            room: 'fixture',
            name: '${mib}MiB.zip',
            file: file,
            size: stat.size,
            modified: stat.modified.millisecondsSinceEpoch,
            connection: () => api,
            cancelled: () => false,
            progress: (_, _) {},
          );
          watch.stop();
          expect(result?['size'], stat.size);
          expect(result?['sha256'], digest.toString());
          // ignore: avoid_print
          print('Upload $mib MiB / ${watch.elapsedMilliseconds} ms');
          watch.reset();
          watch.start();
          final response = await api.download(
            'fixture',
            'fixture-message',
            result!['id'] as String,
          );
          final copy = File('${temp.path}/received-$mib.zip');
          await response.pipe(copy.openWrite());
          expect(await sha256.bind(copy.openRead()).first, digest);
          watch.stop();
          expect(api.usesLanFileRoute, isTrue);
          // ignore: avoid_print
          print('Download $mib MiB / ${watch.elapsedMilliseconds} ms');
        }
      } finally {
        await api.close();
        await temp.delete(recursive: true);
      }
    },
    skip: fixture == null ? 'Requires an isolated LAN upload fixture.' : false,
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
