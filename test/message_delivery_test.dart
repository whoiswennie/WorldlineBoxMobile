import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:worldlinebox_mobile/message_inbox.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';
import 'package:worldlinebox_mobile/resumable_upload.dart';

class _InterruptedConnection implements MobileApi {
  final received = <int>[];
  var interrupted = false;
  @override
  int get maxUploadBytes => 4 * 1024 * 1024;
  @override
  bool get usesLanFileRoute => false;
  @override
  int get uploadChunkBytes => 64 * 1024;
  @override
  Future<Json> uploadStatus(String room, String id) async => {
    'offset': received.length,
  };
  @override
  Future<Json> uploadPart(
    String room,
    String id,
    String name,
    int total,
    int offset,
    List<int> bytes,
  ) async {
    expect(offset, received.length);
    received.addAll(bytes);
    if (!interrupted) {
      interrupted = true;
      throw const SocketException('confirmation lost');
    }
    return {
      'offset': received.length,
      if (received.length == total) 'attachment': {'id': id},
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('leaving a quiet room immediately releases its event stream', () async {
    final source = StreamController<List<int>>();
    final ready = Completer<Json>();
    final events = decodeMobileEvents(source.stream).listen(ready.complete);
    try {
      // Include a split Chinese character and a heartbeat without any
      // further data event. The previous subscription would never close.
      final bytes = utf8.encode('data: {"name":"伙伴"}\n\n: heartbeat\n\n');
      source.add(bytes.sublist(0, 16));
      source.add(bytes.sublist(16));
      expect(await ready.future, {'name': '伙伴'});
      await Future<void>.delayed(Duration.zero);
      await events.cancel().timeout(const Duration(seconds: 1));
      expect(source.hasListener, isFalse);
    } finally {
      await source.close();
    }
  });

  test('cancelling a failed part exits before the retry delay', () async {
    final root = await Directory.systemTemp.createTemp('wlb-upload-cancel-');
    addTearDown(() => root.delete(recursive: true));
    final source = await File('${root.path}/a').writeAsString('ab');
    final api = _InterruptedConnection();
    final result = await resumeUpload(
      id: 'id',
      room: 'r',
      name: 'a',
      file: source,
      size: 2,
      modified: (await source.stat()).modified.millisecondsSinceEpoch,
      connection: () => api,
      cancelled: () => api.interrupted,
      progress: (_, _) => fail('cancelled upload reported progress'),
      wait: (_) async => fail('cancelled upload scheduled another retry'),
    );
    expect(result, isNull);
  });

  test('resume rejects a file replaced during the interruption', () async {
    final root = await Directory.systemTemp.createTemp('wlb-upload-changed-');
    addTearDown(() => root.delete(recursive: true));
    final source = await File('${root.path}/a').writeAsString('x' * 70000);
    final api = _InterruptedConnection();
    final result = resumeUpload(
      id: 'id',
      room: 'r',
      name: 'a',
      file: source,
      size: 70000,
      modified: (await source.stat()).modified.millisecondsSinceEpoch,
      connection: () => api,
      cancelled: () => false,
      progress: (_, _) {},
      wait: (_) async {
        await source.writeAsString('y' * 71000);
      },
    );
    await expectLater(
      result,
      throwsA(
        isA<MobileException>().having(
          (error) => error.message,
          'message',
          contains('原文件已移动或更改'),
        ),
      ),
    );
    expect(api.received, hasLength(65536));
  });

  test(
    'visible chat stays read and other chats retain counts across replay and restart',
    () {
      final inbox = MessageInbox();
      final rooms = {'one', 'two'};
      inbox.apply({'messages': [], 'cursor': 5}, rooms, null);
      final page = {
        'cursor': 9,
        'messages': [
          for (final n in [6, 7, 8])
            {'sequence': n, 'room': n == 6 ? 'one' : 'two', 'preview': 'hi'},
        ],
      };
      expect(inbox.apply(page, rooms, 'one').keys, ['two']);
      expect(inbox.unread, {'two': 2});
      final reopened = MessageInbox()..restore(inbox.toJson());
      expect(reopened.apply(page, rooms, null), isEmpty);
      expect(reopened.unread, {'two': 2});
      reopened.apply(page, rooms, 'two');
      expect(reopened.unread, isEmpty);
    },
  );

  test(
    'weak link resumes the acknowledged bytes after a lost reply and a longer disconnection',
    () async {
      final tmp = await Directory.systemTemp.createTemp('upload-source');
      try {
        final file = File('${tmp.path}/source.zip');
        final contents = List.generate(270000, (n) => n % 251);
        await file.writeAsBytes(contents);
        final api = _InterruptedConnection();
        var attempts = 0;
        final result = await resumeUpload(
          id: 'abc',
          room: 'room',
          name: 'source.zip',
          file: file,
          size: contents.length,
          modified: (await file.stat()).modified.millisecondsSinceEpoch,
          connection: () {
            attempts++;
            return attempts > 1 && attempts < 13 ? null : api;
          },
          cancelled: () => false,
          progress: (_, _) {},
          wait: (_) async {},
        );
        expect(result, {'id': 'abc'});
        expect(api.received, contents);
      } finally {
        await tmp.delete(recursive: true);
      }
    },
  );
}
