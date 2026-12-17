import 'dart:async';
import 'dart:io';

import 'package:file/memory.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:worldlinebox_mobile/chat.dart';
import 'package:worldlinebox_mobile/chat_cache.dart';
import 'package:worldlinebox_mobile/computer_connection.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';
import 'package:worldlinebox_mobile/profile.dart';

class _Paths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async => '/support';
  @override
  Future<String?> getTemporaryPath() async => '/cache';
}

class _Api extends Fake implements MobileApi {
  final updates = StreamController<Json>.broadcast();
  final sends = <Json>[];
  Completer<void>? delayFirst;
  bool interrupted = false;
  MobileException? sendFailure;
  bool removed = false;
  int revision = 0;
  int directoryReads = 0;

  @override
  bool get supportsInbox => true;
  @override
  bool deviceChat = false;
  final deviceLog = <Json>[
    {'seq': 1, 'side': 'me', 'content': '电脑发来消息', 'files': <Json>[]},
  ];
  @override
  Future<Json> deviceMessages({int? before}) async =>
      {'messages': deviceLog, 'more': false};
  @override
  Future<Json> sendDeviceMessage(String content, List<Json> files) async {
    deviceLog.add({'seq': 2, 'side': 'remote', 'content': content, 'files': files});
    return {'ok': true};
  }
  @override
  bool get supportsTopicApps => true;
  @override
  ComputerRoute get route => (local: true, host: 'localhost', port: 1);
  @override
  Stream<Json> events(String? conversationId, {bool inbox = false}) =>
      updates.stream;
  @override
  Future<void> close() => updates.close();
  @override
  Future<void> releasePairing() async {}
  @override
  Future<Json> request(String type, [Json fields = const {}]) async {
    if (type == 'message.send') {
      sends.add(fields);
      if (sendFailure case final MobileException failure) throw failure;
      if (interrupted) throw const SocketException('reply lost');
      return {'ok': true};
    }
    if (type != 'state') return {};
    final room = fields['conversationId'];
    if (room == null) directoryReads++;
    final sequence = room == 'a' ? ++revision : 1;
    if (room == 'a' && sequence == 1) await delayFirst?.future;
    if (room == 'a' && removed) {
      throw const MobileException('会话已删除', status: 403);
    }
    return {
      'snapshot': {
        'conversations': [
          if (!removed) {'id': 'a', 'title': '会话甲', 'kind': 'group'},
          {'id': 'b', 'title': '会话乙', 'kind': 'group'},
        ],
        'companions': [],
        'inbox': {'cursor': 0},
        if (room != null)
          'messages': [
            {
              'id': 'body',
              'senderId': 'user',
              'conversationId': room,
              'sequence': sequence,
              'content': '$room-$sequence',
              'status': 'sent',
            },
          ],
      },
    };
  }
}

const _profile = HostProfile(
  host: 'localhost',
  sshPort: 1,
  username: 'user',
  fingerprint: 'test',
  apiPort: 1,
  token: 'test',
);

Future<void> _storage(WidgetTester tester, Future<void> Function() run) async {
  final fs = MemoryFileSystem();
  final host = Zone.current;
  final paths = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _Paths();
  const channel = MethodChannel('worldlinebox/messages');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (_) async => null);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  try {
    await IOOverrides.runZoned(
      () async {
        try {
          await run();
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
      createDirectory: (path) =>
          path.startsWith('/support') || path.startsWith('/cache')
          ? fs.directory(path)
          : host.run(() => Directory(path)),
      createFile: (path) => path.startsWith('/support')
          ? fs.file(path)
          : host.run(() => File(path)),
    );
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
    PathProviderPlatform.instance = paths;
  }
}

Future<void> _launch(
  WidgetTester tester,
  _Api api, {
  String fingerprint = 'test',
}) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    MaterialApp(
      home: CompanionWorkspace(
        profile: HostProfile.fromJson({
          ..._profile.toJson(),
          'fingerprint': fingerprint,
        }),
        initialConnection: api,
        onForget: () async {},
        replacePairing: (_, _) async {},
        manageHosts: (_) async {},
        switchFromNotification: (_) async {},
        saveProfile: (_) async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, String id) async {
  await tester.tap(find.byKey(ValueKey('entry-$id')));
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.tap(find.byTooltip('返回伙伴'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('device transfers can start from either end without invoking an agent', (tester) async {
    await _storage(tester, () async {
      final api = _Api()..deviceChat = true;
      await _launch(tester, api);
      await tester.tap(find.byTooltip('设备互传'));
      await tester.pumpAndSettle();
      expect(find.text('电脑发来消息'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '手机回复');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(api.deviceLog.last['content'], '手机回复');
      expect(api.sends, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
  testWidgets(
    'temporary startup retries the same message, permanent rejections wait for user action',
    (tester) async {
      await _storage(tester, () async {
        final api = _Api()
          ..sendFailure = const MobileException(
            '正在启动',
            status: 409,
            retryable: true,
          );
        await _launch(tester, api);
        await _open(tester, 'a');
        await tester.enterText(find.byType(TextField), '启动时发送');
        await tester.pump();
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(api.sends, hasLength(1));
        api.sendFailure = null;
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(api.sends, hasLength(2));
        expect(api.sends.first, api.sends.last);
        final cache = ChatCache('test');
        expect((await cache.read())['outbox'], isEmpty);
        api.sendFailure = const MobileException('需要配置', status: 409);
        await tester.enterText(find.byType(TextField), '需处理');
        await tester.pump();
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 5));
        expect(api.sends, hasLength(3));
        expect((await cache.read())['outbox'].values.single['error'], '需要配置');
      });
    },
  );
  testWidgets(
    'clearing cache refreshes the directory but unpairing suspends all writes',
    (tester) async {
      await _storage(tester, () async {
        final api = _Api();
        await _launch(tester, api);
        await _open(tester, 'a');
        await tester.enterText(find.byType(TextField), '草稿');
        await _back(tester);
        final cache = ChatCache('test');
        final reads = api.directoryReads;
        Future<void> settings(String item, String confirm) async {
          await tester.tap(find.byTooltip('设置'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text(item));
          await tester.tap(find.text(item));
          await tester.pumpAndSettle();
          await tester.tap(find.text(confirm));
          await tester.pumpAndSettle();
        }

        await settings('清理本地缓存', '清理');
        expect(api.directoryReads, greaterThan(reads));
        expect(find.text('会话甲'), findsOneWidget);
        expect((await cache.read())['transfers']['textDrafts'], {'a': '草稿'});
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await settings('取消配对', '取消配对');
        await tester.pump(const Duration(seconds: 20));
        expect(api.updates.isClosed, isTrue);
        expect(await cache.read(), isEmpty);
      });
    },
  );

  testWidgets('late room snapshots neither block nor overwrite another visit', (
    tester,
  ) async {
    await _storage(tester, () async {
      final api = _Api()..delayFirst = Completer<void>();
      await _launch(tester, api);
      await _open(tester, 'a');
      await _back(tester);
      await _open(tester, 'b');
      expect(find.text('b-1'), findsOneWidget);
      await _back(tester);
      await _open(tester, 'a');
      expect(find.text('a-2'), findsOneWidget);
      api.delayFirst!.complete();
      await tester.pumpAndSettle();
      expect(find.text('a-2'), findsOneWidget);
      expect(find.text('a-1'), findsNothing);
    });
  });

  testWidgets(
    'a removed conversation returns to the directory without losing the connection',
    (tester) async {
      await _storage(tester, () async {
        final api = _Api();
        await _launch(tester, api);
        api.removed = true;
        await _open(tester, 'a');
        expect(api.updates.isClosed, isFalse);
        expect(find.byKey(const ValueKey('entry-a')), findsNothing);
        await _open(tester, 'b');
        expect(find.text('b-1'), findsOneWidget);
      });
    },
  );

  testWidgets(
    'pause persists the active draft, restart retries the same request only on the paired host',
    (tester) async {
      await _storage(tester, () async {
        final api = _Api()..interrupted = true;
        await _launch(tester, api);
        await _open(tester, 'a');
        await tester.enterText(find.byType(TextField), '还未发送');
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
          await tester.pump();
        }
        await tester.pumpAndSettle();
        final cache = ChatCache('test');
        final saved = await cache.read();
        expect(saved['transfers']['textDrafts'], {'a': '还未发送'});
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(api.sends, hasLength(1));
        final queued = await cache.read();
        expect(queued['transfers']['textDrafts'], isEmpty);
        expect(queued['outbox'], hasLength(1));
        await tester.enterText(find.byType(TextField), '下一条草稿');
        final other = _Api();
        await _launch(tester, other, fingerprint: 'other');
        await _open(tester, 'a');
        expect(other.sends, isEmpty);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
        final reopened = _Api();
        await _launch(tester, reopened);
        await _open(tester, 'a');
        expect(reopened.sends, api.sends);
        expect((await cache.read())['outbox'], isEmpty);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '下一条草稿',
        );
      });
    },
  );
}
