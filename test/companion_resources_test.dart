import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:worldlinebox_mobile/companion_resources.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';

final bytes = Uint8List.fromList(List.generate(256, (i) => i));
final hash = sha256.convert(bytes).toString();
final pack = <String, dynamic>{
  'id': 'pack',
  'count': 1,
  'revision': 'one',
  'builtin': true,
};
final sticker = <String, dynamic>{
  'id': 's',
  'packId': 'pack',
  'size': bytes.length,
  'sha256': hash,
  'name': 'test',
};

class _Host extends Fake implements MobileApi {
  int avatars = 0, lists = 0;
  final offsets = <int>[];
  final previews = <List<String>>[];
  void Function()? interrupt;
  bool corrupt = false;
  @override
  Future<Uint8List> avatar(String id, String hash) async {
    avatars++;
    return bytes;
  }

  @override
  Future<Json> stickers(String room, {String? packId}) async {
    lists++;
    return {
      'stickers': [sticker],
    };
  }

  @override
  Future<Json> stickerPreviews(
    String room,
    String packId,
    List<String> ids,
  ) async {
    previews.add(ids);
    return {for (final id in ids) id: base64Encode(bytes)};
  }

  @override
  Stream<List<int>> stickerBytes(
    String room,
    String packId,
    String id,
    int offset,
  ) async* {
    offsets.add(offset);
    if (interrupt != null) {
      yield bytes.sublist(0, 57);
      interrupt!();
      throw const SocketException('route lost');
    }
    yield corrupt ? Uint8List(bytes.length) : bytes.sublist(offset);
  }
}

void main() {
  late Directory temp;
  late _Host local, remote;
  late MobileApi? api;
  CompanionResources make([String token = 'pair']) =>
      CompanionResources('host', token, () => api, base: temp);
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('mobile-resources-');
    local = _Host();
    remote = _Host();
    api = local;
  });
  tearDown(() async => temp.delete(recursive: true));

  test(
    'LAN downloads survive restart, public route, repeated tabs and offline mode without network reads',
    () async {
      final store = make();
      await Future.wait([store.avatar('a', hash), store.avatar('a', hash)]);
      await Future.wait([store.items('a', pack), store.items('a', pack)]);
      await Future.wait([
        store.poster('a', sticker),
        store.poster('a', sticker),
      ]);
      await Future.wait([
        store.download('a', sticker),
        store.download('a', sticker),
      ]);
      expect(
        [
          local.avatars,
          local.lists,
          local.previews.length,
          local.offsets.length,
        ],
        [1, 1, 1, 1],
      );
      store.dispose();
      for (final route in [remote, null]) {
        api = route;
        final fresh = make();
        expect(await fresh.avatar('a', hash), bytes);
        expect((await fresh.items('b', pack)).single['id'], 's');
        expect(await (await fresh.poster('b', sticker)).readAsBytes(), bytes);
        expect(await (await fresh.download('b', sticker)).readAsBytes(), bytes);
        fresh.dispose();
      }
      expect(
        [
          remote.avatars,
          remote.lists,
          remote.previews.length,
          remote.offsets.length,
        ],
        [0, 0, 0, 0],
      );
    },
  );
  test('updates the pack index independently and isolates accounts', () async {
    final store = make();
    await store.download('room', sticker);
    await store.items('room', pack);
    await store.items('room', {...pack, 'revision': 'two'});
    expect(local.lists, 2);
    expect(await make('different').saved(sticker), isNull);
    await store.clear();
    expect(await make().saved(sticker), isNull);
  });
  test('groups visible posters and only asks for missing images', () async {
    final store = make();
    final items = [
      for (var i = 0; i < 31; i++)
        {
          ...sticker,
          'id': '$i',
          'sha256': sha256.convert([i]).toString(),
        },
    ];
    await Future.wait(items.map((item) => store.poster('a', item)));
    expect(local.previews.expand((ids) => ids).toSet(), hasLength(31));
    expect(local.previews.every((page) => page.length <= 24), isTrue);
    expect(local.previews.length, lessThan(5));
    await Future.wait(items.map((item) => store.poster('a', item)));
    expect(local.previews.expand((ids) => ids), hasLength(31));
  });
  test(
    'a dropped remote route resumes at the verified length on the new LAN route',
    () async {
      api = remote;
      remote.interrupt = () => api = local;
      final store = make();
      expect(await (await store.download('a', sticker)).readAsBytes(), bytes);
      expect(remote.offsets, [0]);
      expect(local.offsets, [57]);
    },
  );
  test(
    'never promotes a corrupt download, and retries after failure',
    () async {
      final store = make();
      local.corrupt = true;
      await expectLater(
        store.download('a', sticker),
        throwsA(isA<MobileException>()),
      );
      expect(await store.saved(sticker), isNull);
      local.corrupt = false;
      expect(await (await store.download('a', sticker)).readAsBytes(), bytes);
      expect(local.offsets, [0, 0]);
    },
  );
}
