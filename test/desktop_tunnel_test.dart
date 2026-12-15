import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';
import 'package:worldlinebox_mobile/profile.dart';

void main() {
  final path = Platform.environment['WORLDLINEBOX_DESKTOP_SSH_TEST_FIXTURE'];
  test(
    'reads real desktop companion state and uploads a file over SSH',
    () async {
      final data = jsonDecode(await File(path!).readAsString()) as Json;
      final api = await MobileApi.connect(HostProfile.fromJson(data));
      try {
        final state = object((await api.request('state'))['snapshot']);
        final people = objects(state['companions']);
        expect(people, isNotEmpty);
        final room = objects(state['conversations']).first['id'] as String;
        expect(people.first['summary'], isNotEmpty);
        for (var run = 0; run < 2; run++) {
          final data = object(
            (await api.request('state', {'conversationId': room}))['snapshot'],
          );
          expect(
            objects(data['companions']).first['summary'],
            people.first['summary'],
          );
          final packs = objects(data['stickerPacks']);
          expect(packs, isNotEmpty);
          if (run > 0) continue;
          expect(data['pendingActions'], isList);
          expect(data.containsKey('approval'), isTrue);
          final initial = object(data['chatRuntime'])['apps'] as List;
          for (final enabled in [
            !initial.contains('box'),
            initial.contains('box'),
          ]) {
            await api.request(enabled ? 'app.connect' : 'app.detach', {
              'conversationId': room,
              'appId': 'box',
            });
            final snapshot = object(
              (await api.request('state', {
                'conversationId': room,
              }))['snapshot'],
            );
            expect(
              (object(snapshot['chatRuntime'])['apps'] as List).contains('box'),
              enabled,
            );
          }
          final pack = packs.first['id'] as String;
          final items = objects(
            (await api.stickers(room, packId: pack))['stickers'],
          );
          final animated = items.firstWhere((s) => s['animated'] == true);
          final id = animated['id'] as String;
          final posters = await api.stickerPreviews(room, pack, [id]);
          expect(utf8.decode(base64Decode(posters[id]).sublist(8, 12)), 'WEBP');
          expect(
            (await sha256.bind(api.stickerBytes(room, pack, id, 0)).first)
                .toString(),
            animated['sha256'],
          );
        }
        final bytes = utf8.encode('n\n1\n2\n');
        final file = await api.upload(
          room,
          'mobile-transport.csv',
          bytes.length,
          Stream.value(bytes),
        );
        expect(file['size'], bytes.length);
        expect(
          await api.request('state', {'conversationId': room}),
          containsPair('ok', true),
        );
        expect(await api.events(room).first, containsPair('type', 'ready'));
      } finally {
        await api.close();
      }
    },
    skip: path == null
        ? 'Requires an isolated desktop profile and a local SSH fixture.'
        : false,
  );
}
