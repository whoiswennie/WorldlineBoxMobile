import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';
import 'package:worldlinebox_mobile/profile.dart';

void main() {
  final fixture = Platform.environment['WORLDLINEBOX_DEVICE_CHAT_FIXTURE'];
  test(
    'receives a desktop attachment and sends a phone attachment over pinned SSH',
    () async {
      final api = await MobileApi.connect(
        HostProfile.fromJson(jsonDecode(await File(fixture!).readAsString())),
        localOnly: true,
      );
      try {
        expect(api.deviceChat, isTrue);
        final message = objects((await api.deviceMessages())['messages']).single;
        final id = objects(message['files']).single['id'] as String;
        expect(utf8.decode(await api.deviceFile(id)), 'desktop-file');
        await api.sendDeviceMessage('手机发起', [
          {'name': '手机.txt', 'data': base64Encode(utf8.encode('phone-file'))},
        ]);
        final history = objects((await api.deviceMessages())['messages']);
        expect(history.last['content'], '手机发起');
        await api.sendDeviceMessage('done', []);
      } finally {
        await api.close();
      }
    },
    skip: fixture == null ? 'Requires the desktop device-chat fixture.' : false,
  );
}
