import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:worldlinebox_mobile/call_camera.dart';
import 'package:worldlinebox_mobile/computer_connection.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';

class _Phone extends Fake implements MobileApi {
  _Phone(this.local);
  final bool local;
  @override
  ComputerRoute get route => (host: 'isolated', port: 1, local: local);
  @override
  bool get callCamera => true;
  final frames = <int>[];
  int closed = 0;
  @override
  Future<bool> sendCameraFrame(
    String room,
    String session,
    int sequence,
    Uint8List? bytes, {
    Future<void>? cancel,
  }) async {
    if (bytes == null) {
      closed++;
      return true;
    }
    frames.add(sequence);
    // A 500 ms round trip and only 256 kbit/s of available uplink.
    if (!local) {
      await Future<void>.delayed(
        Duration(milliseconds: 500 + bytes.length ~/ 32),
      );
    }
    return true;
  }
}

void main() {
  test('pacing adapts to slow and then recovered routes', () {
    final lan = CameraPacing(true)..record(17);
    expect(lan.intervalMs, 200);
    final slow = CameraPacing(false)..record(2140);
    expect(slow.limit, 384);
    expect(slow.intervalMs, 4280);
    for (var i = 0; i < 6; i++) {
      slow.record(90);
    }
    expect(slow.limit, 544);
    expect(slow.intervalMs, 1400);
  });
  testWidgets(
    'a question bypasses a congested uplink and takes a new sharp picture',
    (tester) async {
      final remote = _Phone(false);
      final limits = <int>[];
      final feed = CallCameraFeed(
        room: 'one',
        connection: () => remote,
        status: (_) {},
        fatal: fail,
        capture: (limit, quality, force) async {
          limits.add(limit);
          return Uint8List(64000)..first = limits.length;
        },
      );
      feed.start();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(remote.frames, [1]);
      final question = await feed
          .question(finePrint: true)
          .timeout(const Duration(milliseconds: 100));
      expect(question['seq'], 2);
      expect(base64Decode(question['jpeg']).first, 2);
      expect(limits, [544, 1280]);
      feed.afterQuestion(true);
      feed.close();
      await tester.pump(const Duration(seconds: 5));
      expect(remote.frames, [1]);
      expect(remote.closed, 1);
    },
  );

  testWidgets(
    'LAN settles once, reuses the acknowledged detail and stops sending stationary frames',
    (tester) async {
      final lan = _Phone(true);
      final remote = _Phone(false);
      var api = lan;
      final limits = <int>[];
      final feed = CallCameraFeed(
        room: 'one',
        connection: () => api,
        status: (_) {},
        fatal: fail,
        capture: (limit, quality, force) async {
          if (!force) return null;
          limits.add(limit);
          return Uint8List(4096);
        },
      );
      feed.start();
      await tester.pump();
      for (var i = 0; i < 9; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(limits, [864, 1280]);
      expect(lan.frames, [1, 2]);
      final question = await feed.question();
      expect(question['seq'], 2);
      expect(question.containsKey('jpeg'), false);
      feed.afterQuestion(true);
      api = remote;
      await tester.pump(const Duration(milliseconds: 250));
      expect(remote.frames, [3]);
      expect(limits.last, 544);
      await tester.pump(const Duration(seconds: 1));
      api = lan;
      await tester.pump(const Duration(seconds: 2));
      // One live frame and one settled detail after returning to LAN.
      expect(lan.frames, [1, 2, 4, 5]);
      expect(limits, [864, 1280, 544, 864, 1280]);
      feed.close();
      expect(lan.closed, 1);
    },
  );
  testWidgets('closing while the encoder is busy prevents a later upload', (
    tester,
  ) async {
    final api = _Phone(true);
    final captured = Completer<Uint8List>();
    final feed = CallCameraFeed(
      room: 'a',
      connection: () => api,
      status: (_) {},
      fatal: fail,
      capture: (_, _, _) => captured.future,
    );
    feed.start();
    feed.close();
    captured.complete(Uint8List(1));
    await tester.pump(const Duration(seconds: 3));
    expect(api.frames, isEmpty);
  });
}
