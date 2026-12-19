import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file/memory.dart';
import 'package:crypto/crypto.dart';
// Use the same Material widgets as the application.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:worldlinebox_mobile/app_brand.dart';
import 'package:worldlinebox_mobile/chat.dart';
import 'package:worldlinebox_mobile/computer_connection.dart';
import 'package:worldlinebox_mobile/mobile_api.dart';
import 'package:worldlinebox_mobile/profile.dart';

class _TestPaths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async => '/support';
  @override
  Future<String?> getTemporaryPath() async => '/cache';
}

Json message(int i, String content, {List<Json>? cards}) => {
  'conversationId': 'room',
  'id': 'message-$i',
  'sequence': i + 1,
  'senderId': 'user',
  'content': content,
  'status': 'sent',
  'cards': ?cards,
};

class _ChatApi extends Fake implements MobileApi {
  final messages = <Json>[];
  final members = <Json>[];
  final otherContacts = <Json>[];
  bool direct = false;
  final sentRequests = <Json>[];
  final appRequests = <String>[];
  final traceRequests = <Json>[];
  final answers = <Json>[];
  bool failAnswer = false, legacy = false;
  Json? approval;
  Completer<void>? answerAck;
  final approvals = <Json>[], pending = <Json>[];
  static const image =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
  int stickerReads = 0, posterReads = 0;
  @override
  Future<Json> stickerPreviews(
    String room,
    String packId,
    List<String> ids,
  ) async {
    posterReads++;
    return {for (final id in ids) id: image};
  }

  @override
  Future<Json> stickers(String room, {String? packId}) async {
    stickerReads++;
    return {
      'stickers': [
        {
          'id': packId,
          'name': packId == 'a' ? '打招呼' : '猫爪',
          'originalName': '$packId.png',
          'previewUrl': 'preview',
          'kind': 'sticker',
          'mimeType': 'image/png',
          'packId': packId,
          'size': base64Decode(image).length,
          'sha256': sha256.convert(base64Decode(image)).toString(),
        },
      ],
    };
  }

  Json? runtime = {
    'apps': ['music', 'video'],
  };
  var streams = 0;
  @override
  Future<Json> cardMusic(
    String room,
    String message,
    String card, {
    String? track,
  }) async {
    if (track == null) {
      return {
        'tracks': [
          {'id': 'track', 'name': '正在播放'},
        ],
      };
    }
    streams++;
    return {
      'stream': {'url': 'https://music.126.net/test.mp3'},
    };
  }

  final history = Completer<void>();
  final updates = StreamController<Json>.broadcast();
  @override
  bool get supportsInbox => true;
  @override
  bool deviceChat = false;
  @override
  Future<Json> deviceMessages({int? before}) async => {'messages': <Json>[]};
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
  Future<Json> request(String type, [Json fields = const {}]) async {
    if (type == 'execution.answer') {
      answers.add(fields);
      await answerAck?.future;
      if (failAnswer) throw Exception('稍后重试');
      pending.removeWhere(
        (p) =>
            p['messageId'] == fields['messageId'] &&
            p['id'] == fields['questionId'],
      );
      return {};
    }
    if (type == 'execution.trace') {
      traceRequests.add(fields);
      return {
        'steps': [
          {
            'id': 'earlier',
            'title': '失败的操作',
            'failed': true,
            'type': 'tool_result',
          },
        ],
      };
    }
    if (type == 'execution.approval') {
      approvals.add(fields);
      if (approval?['id'] == fields['approvalId']) approval = null;
      pending.removeWhere(
        (p) =>
            p['messageId'] == fields['messageId'] &&
            p['id'] == fields['approvalId'],
      );
      return {};
    }
    if (type == 'app.connect' || type == 'app.detach') {
      final id = fields['appId'] as String;
      appRequests.add(id);
      final apps = (runtime!['apps'] as List).toSet();
      type == 'app.connect' ? apps.add(id) : apps.remove(id);
      runtime!['apps'] = apps.toList();
      return {};
    }
    if (type == 'message.send') {
      sentRequests.add(fields);
      final sent = message(messages.length, fields['content'] as String);
      messages.add(sent);
      return {'message': sent};
    }
    if (type != 'state') return {};
    final room = fields['conversationId'];
    if (room != null) await history.future;
    return {
      'snapshot': {
        'conversations': [
          {
            'id': 'room',
            'title': '测试会话',
            'kind': direct ? 'direct' : 'group',
            'memberIds': members.map((m) => m['id']).toList(),
          },
        ],
        'companions': [...members, ...otherContacts],
        if (room != null) ...{
          'packsVersion': 'index',
          'stickerPacks': [
            {'id': 'a', 'name': '常用', 'revision': 'first', 'count': 1},
            {'id': 'b', 'name': '猫猫', 'revision': 'second', 'count': 1},
          ],
        },
        'inbox': {'cursor': 0},
        'hasMore': true,
        'chatRuntime': ?runtime,
        if (!legacy) 'pendingActions': pending.toList(),
        'approval': ?approval,
        if (room != null) 'messages': messages,
      },
    };
  }
}

Future<void> _withRoom(
  WidgetTester tester,
  _ChatApi api,
  Future<void> Function() check,
) async {
  final fs = MemoryFileSystem();
  final host = Zone.current;
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await IOOverrides.runZoned(
    () async {
      final platform = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestPaths();
      addTearDown(() => PathProviderPlatform.instance = platform);
      const notifications = MethodChannel('worldlinebox/messages');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        notifications,
        (call) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          notifications,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: mobileTheme(Brightness.light),
          darkTheme: mobileTheme(Brightness.dark),
          home: CompanionWorkspace(
            profile: const HostProfile(
              host: 'localhost',
              sshPort: 1,
              username: 'user',
              fingerprint: 'test',
              apiPort: 1,
              token: 'test',
            ),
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
      await tester.tap(find.text('测试会话'));
      await tester.pumpAndSettle();
      expect(find.text('正在读取会话…'), findsOneWidget);
      api.history.complete();
      await tester.pumpAndSettle();

      await check();
      await tester.pumpWidget(const SizedBox.shrink());
    },
    createDirectory: (path) =>
        path.startsWith('/support') || path.startsWith('/cache')
        ? fs.directory(path)
        : host.run(() => Directory(path)),
    createFile: (path) =>
        path.startsWith('/support') || path.startsWith('/cache')
        ? fs.file(path)
        : host.run(() => File(path)),
  );
}

void main() {
  test(
    'guidance and review anchor the reply without changing history cursors',
    () {
      final rows = [
        message(0, '画一条鱼'),
        {
          ...message(1, '画好了'),
          'senderId': 'bot',
          'rank': 3,
          'flow': [
            {
              'key': 'note',
              'rank': 2,
              'item': {'kind': 'progress'},
            },
            {
              'key': 'review',
              'rank': 3,
              'item': {'kind': 'approval'},
            },
          ],
        },
        {...message(2, '鲸鱼'), 'guidance': true},
      ];
      expect(chatDisplayRows(rows, group: false).map((e) => e['id']), [
        'message-0',
        'event:note',
        'message-2',
        'event:review',
        'message-1',
      ]);
      expect(rows[1]['sequence'], 2);
    },
  );

  for (final remote in [false, true]) {
    testWidgets(
      'native approval bound to pending request, handled on ${remote ? 'PC' : 'phone'}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 760);
        addTearDown(tester.view.reset);
        final api = _ChatApi();
        api.pending.add({
          'kind': 'approval',
          'text': '画图',
          'id': 'q',
          'messageId': 'message-0',
          'scope': 'application',
        });
        api.messages.add({
          ...message(0, ''),
          'senderId': 'bot',
          'status': 'running',
          'progress': {'phase': 'waiting-approval'},
        });
        await _withRoom(tester, api, () async {
          await tester.tap(find.textContaining('等待确认 ·'));
          await tester.pumpAndSettle();
          expect(find.text('允许本会话'), findsOneWidget);
          if (remote) {
            api.pending.clear();
            api.updates.add({'type': 'changed'});
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 250));
            await tester.pumpAndSettle();
            expect(find.text('请求已结束'), findsOneWidget);
            expect(find.text('允许本会话'), findsNothing);
            expect(api.approvals, isEmpty);
            await tester.tap(find.text('关闭'));
          } else {
            await tester.tap(find.text('拒绝'));
            await tester.pumpAndSettle();
            expect(api.approvals.single, {
              'messageId': 'message-0',
              'approvalId': 'q',
              'approved': false,
            });
          }
          await tester.pumpAndSettle();
          expect(find.textContaining('等待确认 ·'), findsNothing);
        });
      },
    );
  }
  testWidgets(
    'answer requests stay accessible even when their row left the recent page',
    (tester) async {
      final api = _ChatApi();
      api.pending.add({
        'kind': 'question',
        'text': '用什么颜色？',
        'id': 'question',
        'messageId': 'older',
      });
      await _withRoom(tester, api, () async {
        expect(find.text('用什么颜色？'), findsOneWidget);
        await tester.enterText(find.byType(TextFormField), ' 蓝色 ');
        await tester.pumpAndSettle();
        await tester.tap(find.text('回复并继续'));
        await tester.pumpAndSettle();
        expect(api.sentRequests, isEmpty);
        expect(find.text('回复并继续'), findsNothing);
        expect(api.answers.single, {
          'messageId': 'older',
          'questionId': 'question',
          'text': '蓝色',
        });
        expect(find.textContaining('等待回复 ·'), findsNothing);
      });
    },
  );
  Future<void> refresh(WidgetTester tester, _ChatApi api, {Json? event}) async {
    api.updates.add(event ?? {'type': 'changed'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
  }

  const question = {
    'id': 'ask',
    'kind': 'question',
    'messageId': 'message-0',
    'text': '月亮还是深海？',
  };

  testWidgets(
    'a focused empty composer transfers input to the incoming question',
    (tester) async {
      final api = _ChatApi();
      await _withRoom(tester, api, () async {
        await tester.showKeyboard(find.byType(TextField));
        api.pending.add(question);
        await refresh(tester, api);
        expect(find.byType(TextFormField), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
          isTrue,
        );
        tester.testTextInput.enterText('深海');
        await tester.pumpAndSettle();
        await tester.tap(find.text('回复并继续'));
        await tester.pumpAndSettle();
        expect(api.answers.single['text'], '深海');
        expect(api.sentRequests, isEmpty);
      });
    },
  );

  testWidgets(
    'a live question can be answered from the timeline without overwriting a chat draft',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 760);
      addTearDown(tester.view.reset);
      final api = _ChatApi();
      await _withRoom(tester, api, () async {
        await tester.enterText(find.byType(TextField), '普通消息草稿');
        api.pending.add(question);
        api.messages.add({
          ...message(0, ''),
          'senderId': 'bot',
          'senderName': '大肥鱼',
          'status': 'running',
          'flow': [
            {'key': 'row', 'rank': 1, 'item': question},
          ],
          'execution': {'question': question},
        });
        await refresh(
          tester,
          api,
          event: {
            'type': 'progress',
            'messageId': 'message-0',
            'progress': {'phase': 'waiting-answer'},
          },
        );
        expect(find.text('普通消息草稿'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, '回复'));
        await tester.pumpAndSettle();
        expect(find.text('请你补充信息'), findsOneWidget);
        await tester.enterText(find.byType(TextFormField), '深海');
        await tester.tap(find.byTooltip('收起问题'));
        await tester.pumpAndSettle();
        await refresh(tester, api);
        expect(find.text('普通消息草稿'), findsOneWidget);
        await tester.tap(find.textContaining('等待回复 ·'));
        await tester.pumpAndSettle();
        expect(find.text('深海'), findsOneWidget);
        api.pending.clear();
        api.messages.single['progress'] = {'phase': 'waiting-approval'};
        await refresh(tester, api);
        expect(find.text('回复并继续'), findsNothing);
        expect(find.text('普通消息草稿'), findsOneWidget);
        expect(api.answers, isEmpty);
        expect(api.sentRequests, isEmpty);
      });
    },
  );

  testWidgets(
    'switching questions keeps separate drafts and targets the right running message',
    (tester) async {
      final api = _ChatApi();
      api.pending.addAll([
        question,
        {...question, 'messageId': 'message-1', 'text': '去哪里？'},
        {...question, 'conversationId': 'another-room', 'text': '跨会话'},
      ]);
      await _withRoom(tester, api, () async {
        expect(find.text('回复并继续'), findsNothing);
        await tester.tap(find.textContaining('等待回复 · 月亮'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), '深海');
        await tester.tap(find.textContaining('等待回复 · 去哪里'));
        await tester.pumpAndSettle();
        expect(find.text('深海'), findsNothing);
        await tester.enterText(find.byType(TextFormField), '海边');
        await tester.pump();
        await tester.tap(find.text('回复并继续'));
        await tester.pumpAndSettle();
        expect(api.answers.single, {
          'messageId': 'message-1',
          'questionId': 'ask',
          'text': '海边',
        });
        expect(find.textContaining('跨会话'), findsNothing);
        await tester.tap(find.textContaining('等待回复 · 月亮'));
        await tester.pumpAndSettle();
        expect(find.text('深海'), findsOneWidget);
        await tester.tap(find.text('回复并继续'));
        await tester.pumpAndSettle();
        expect(api.answers.last['messageId'], 'message-0');
        expect(api.sentRequests, isEmpty);
      });
    },
  );

  testWidgets('failed answers retain text, repeated taps cannot submit twice', (
    tester,
  ) async {
    final api = _ChatApi()..failAnswer = true;
    api.pending.add(question);
    await _withRoom(tester, api, () async {
      await tester.enterText(find.byType(TextFormField), '都行');
      await tester.pump();
      await tester.tap(find.text('回复并继续'));
      await tester.pumpAndSettle();
      expect(find.text('都行'), findsOneWidget);
      api.failAnswer = false;
      api.answerAck = Completer<void>();
      await tester.tap(find.text('回复并继续'));
      await tester.tap(find.text('回复并继续'));
      await tester.pump();
      expect(find.text('正在回复…'), findsOneWidget);
      expect(api.answers.length, 2);
      api.answerAck!.complete();
      await tester.pumpAndSettle();
      expect(find.text('回复并继续'), findsNothing);
      expect(api.sentRequests, isEmpty);
    });
  });

  testWidgets(
    'only legacy live executions can supply a question without a pending list',
    (tester) async {
      final api = _ChatApi()..legacy = true;
      api.messages.add({
        ...message(0, ''),
        'status': 'running',
        'senderId': 'bot',
        'execution': {'question': question},
      });
      await _withRoom(tester, api, () async {
        expect(find.text('回复并继续'), findsOneWidget);
        api.messages.single['status'] = 'cancelled';
        await refresh(tester, api);
        expect(find.text('回复并继续'), findsNothing);
      });
    },
  );

  testWidgets(
    'Box approvals open from the live timeline row and use the request id',
    (tester) async {
      final api = _ChatApi();
      api.approval = {
        'id': 'approval',
        'messageId': 'message-0',
        'action': 'apps.enable',
        'remote': true,
        'actor': '伙伴',
        'subject': '音乐',
        'details': '添加应用',
      };
      api.messages.add({
        ...message(0, ''),
        'status': 'running',
        'senderId': 'bot',
        'flow': [
          for (final done in [true, false])
            {
              'key': 'row-$done',
              'rank': 1,
              'item': {
                'id': 'display-$done',
                'kind': 'approval',
                'action': 'apps.enable',
                'subject': '音乐',
                if (done) 'decision': {'outcome': 'allowed'},
              },
            },
        ],
      });
      await _withRoom(tester, api, () async {
        await tester.tap(find.textContaining('查看请求'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('允许本次'));
        api.messages.single['status'] = 'sent';
        await tester.pumpAndSettle();
        expect(api.approvals.single, {
          'messageId': 'message-0',
          'approvalId': 'approval',
          'approved': true,
        });
        expect(find.textContaining('查看请求'), findsNothing);
      });
    },
  );

  testWidgets('native DSH forms are not converted to yes/no approvals', (
    tester,
  ) async {
    final api = _ChatApi();
    api.pending.add({...question, 'kind': 'approval', 'nativeIntent': 'reply'});
    await _withRoom(tester, api, () async {
      await tester.tap(find.text('电脑处理'));
      await tester.pumpAndSettle();
      expect(find.textContaining('查看问题和选项'), findsOneWidget);
      expect(find.text('允许本次'), findsNothing);
      expect(find.text('回复并继续'), findsNothing);
    });
  });
  testWidgets(
    'native plan review points to DSH without presenting a blanket allow button',
    (tester) async {
      final api = _ChatApi();
      api.pending.add({
        'kind': 'approval',
        'nativeIntent': 'plan',
        'text': '计划审核',
        'id': 'plan',
        'messageId': 'older',
      });
      await _withRoom(tester, api, () async {
        await tester.tap(find.textContaining('等待审核 ·'));
        await tester.pumpAndSettle();
        expect(find.textContaining('阅读并审核计划'), findsOneWidget);
        expect(find.text('允许本次'), findsNothing);
        expect(find.text('允许本会话'), findsNothing);
      });
    },
  );
  testWidgets('chat shows highlights on demand and filters failures', (
    tester,
  ) async {
    final api = _ChatApi();
    api.messages.add({
      ...message(0, '完成'),
      'senderId': 'bot',
      'execution': {
        'truncated': true,
        'steps': [
          {
            'id': 'last',
            'title': '打开画图',
            'highlight': true,
            'type': 'tool_call',
          },
        ],
      },
    });
    await _withRoom(tester, api, () async {
      expect(api.traceRequests, isEmpty);
      await tester.tap(find.text('查看执行过程'));
      await tester.pumpAndSettle();
      expect(api.traceRequests.single, {
        'conversationId': 'room',
        'messageId': 'message-0',
      });
      expect(find.text('打开画图'), findsOneWidget);
      expect(find.text('失败的操作'), findsNothing);
      await tester.tap(find.text('异常'));
      await tester.pumpAndSettle();
      expect(find.text('失败的操作'), findsOneWidget);
    });
  });
  testWidgets('only supported apps appear in old rooms, badges and toggles', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.reset);
    final api = _ChatApi();
    api.runtime = {
      'apps': ['music', 'cabin-world', 'music', 'unknown'],
    };
    api.messages.addAll([
      {
        ...message(0, '保留这条消息'),
        'apps': ['cabin-world', 'music'],
      },
      message(
        1,
        '',
        cards: [
          {'kind': 'cabin-world', 'id': 'old', 'title': '旧卡片'},
        ],
      ),
    ]);
    await _withRoom(tester, api, () async {
      expect(find.text('保留这条消息'), findsOneWidget);
      expect(find.text('旧卡片'), findsNothing);
      expect(find.text('音乐'), findsOneWidget);
      final apps = find.byTooltip('聊天应用');
      expect(
        find.descendant(of: apps, matching: find.text('1')),
        findsOneWidget,
      );
      await tester.tap(apps);
      await tester.pumpAndSettle();
      expect(find.textContaining('小屋世界'), findsNothing);
      expect(find.byType(SwitchListTile), findsNWidgets(5));
      for (final id in ['box', 'browser', 'asset-manager', 'music', 'video']) {
        expect(find.byKey(ValueKey('app-$id')), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('app-video')));
      await tester.pumpAndSettle();
      expect(api.appRequests, ['video']);
      await tester.tap(find.byKey(const ValueKey('app-box')));
      await tester.pumpAndSettle();
      expect(api.appRequests, ['video', 'box']);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: apps, matching: find.text('3')),
        findsOneWidget,
      );
    });
  });

  testWidgets(
    'linked names are grouped by computer, searchable and open a regular chat',
    (tester) async {
      final api = _ChatApi()
        ..direct = true
        ..members.add({
          'id': 'linked-a',
          'name': '橘幼鲸 · 工作站',
          'linked': {
            'device': '工作站',
            'label': '橘幼鲸',
            'online': true,
            'available': true,
          },
          'summary': '画师',
        })
        ..otherContacts.add({
          'id': 'local',
          'name': '橘幼鲸',
          'contactGroup': '好友',
        })
        ..runtime = {
          'topic': {'id': 'current'},
          'running': [
            {'companionId': 'linked-a', 'topicId': 'current'},
          ],
        };
      await _withRoom(tester, api, () async {
        expect(find.byTooltip('桌宠视频通话'), findsNothing);
        expect(find.byTooltip('聊天应用'), findsNothing);
        expect(find.byTooltip('压缩话题上下文'), findsNothing);
        expect(find.byTooltip('排队发送，等当前回复结束'), findsNothing);
        expect(find.byTooltip('添加附件'), findsOneWidget);
        await tester.tap(find.byTooltip('返回伙伴'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('联系人'));
        await tester.pumpAndSettle();
        expect(find.text('橘幼鲸'), findsNWidgets(2));
        expect(find.text('好友'), findsOneWidget);
        expect(find.text('在线 · 画师'), findsOneWidget);
        await tester.tap(find.text('工作站'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('entry-linked-a')), findsNothing);
        await tester.enterText(find.byType(TextField), '工作站');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('entry-local')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('entry-linked-a')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '你好');
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(api.sentRequests.single['delivery'], 'queue');
        expect(api.sentRequests.single['conversationId'], 'room');
      });
    },
  );

  testWidgets(
    'a temporarily offline linked computer leaves the message in the draft',
    (tester) async {
      final api = _ChatApi()
        ..direct = true
        ..members.add({
          'id': 'linked-a',
          'name': '伙伴 · 工作站',
          'linked': {
            'device': '工作站',
            'label': '伙伴',
            'online': false,
            'available': true,
          },
        });
      await _withRoom(tester, api, () async {
        expect(find.text('对方电脑离线'), findsOneWidget);
        await tester.enterText(find.byType(TextField), '稍后发送');
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(api.sentRequests, isEmpty);
        expect(find.textContaining('草稿已保留'), findsOneWidget);
        expect(find.text('稍后发送'), findsOneWidget);
      });
    },
  );

  testWidgets(
    'an older PC without linked metadata still supports regular local calls',
    (tester) async {
      final api = _ChatApi()
        ..direct = true
        ..members.add({'id': 'alice', 'name': 'Alice'})
        ..runtime = {
          'topic': {'id': 'current'},
          'running': [
            {'companionId': 'alice', 'topicId': 'current'},
          ],
          'queued': [
            {
              'messageId': 'next',
              'content': '稍后回复',
              'waitingFor': 'other-chat',
              'canGuide': false,
            },
          ],
        };
      await _withRoom(tester, api, () async {
        expect(find.byTooltip('桌宠视频通话'), findsOneWidget);
        expect(find.byTooltip('聊天应用'), findsOneWidget);
        await tester.tap(find.text('伙伴正在处理其他会话 · 稍后回复'));
        await tester.pumpAndSettle();
        expect(find.text('引导当前回复'), findsNothing);
        expect(find.text('从队列移除'), findsOneWidget);
      });
    },
  );

  testWidgets(
    'device transfer appears in contacts only on a compatible computer',
    (tester) async {
      final api = _ChatApi()..deviceChat = true;
      await _withRoom(tester, api, () async {
        await tester.tap(find.byTooltip('返回伙伴'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('联系人'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('消息与文件'));
        await tester.pumpAndSettle();
        expect(find.text('直接互传消息和文件，不调用伙伴'), findsOneWidget);
        expect(find.byTooltip('添加文件'), findsOneWidget);
        expect(api.sentRequests, isEmpty);
        api.deviceChat = false;
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.text('消息'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('联系人'));
        await tester.pumpAndSettle();
        expect(find.text('消息与文件'), findsNothing);
        expect(find.byTooltip('设备互传'), findsNothing);
      });
    },
  );

  testWidgets(
    'directory searches group members and shows the draft after leaving a room',
    (tester) async {
      final api = _ChatApi()..members.add({'id': 'guest', 'name': '风铃'});
      await _withRoom(tester, api, () async {
        await tester.enterText(find.byType(TextField), '明天见');
        await tester.tap(find.byTooltip('返回伙伴'));
        await tester.pumpAndSettle();
        expect(find.text('草稿 · 明天见'), findsOneWidget);
        await tester.enterText(find.byType(TextField), '风铃');
        await tester.pumpAndSettle();
        expect(find.text('测试会话'), findsOneWidget);
        await tester.tap(find.text('联系人'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('entry-guest')), findsOneWidget);
        await tester.tap(find.byTooltip('清除搜索'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('未读'));
        await tester.pumpAndSettle();
        expect(find.text('消息都读完了'), findsOneWidget);
        await tester.tap(find.text('查看全部消息'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('测试会话'));
        await tester.pumpAndSettle();
        expect(find.text('明天见'), findsOneWidget);
      });
    },
  );

  testWidgets(
    'opens a room at the newest message after loading and on re-entry',
    (tester) async {
      final api = _ChatApi();
      for (var i = 0; i < 65; i++) {
        api.messages.add(
          message(i, i == 64 ? '最后一条消息' : '消息 $i\\n' * (1 + i % 5)),
        );
      }
      await _withRoom(tester, api, () async {
        final latest = find.text('最后一条消息').hitTestable();
        expect(latest, findsOneWidget);
        expect(find.byTooltip('回到最新'), findsNothing);
        final timeline = find.byKey(const ValueKey('room')).first;
        final list = find
            .descendant(of: timeline, matching: find.byType(Scrollable))
            .first;
        await tester.drag(list, const Offset(0, 1100));
        await tester.pumpAndSettle();
        expect(latest, findsNothing);
        await tester.tap(find.byTooltip('回到最新'));
        await tester.pumpAndSettle();
        expect(latest, findsOneWidget);
        expect(find.byTooltip('回到最新'), findsNothing);
        await tester.drag(list, const Offset(0, 1100));
        await tester.pumpAndSettle();
        expect(latest, findsNothing);
        await tester.tap(find.byTooltip('返回伙伴'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('测试会话'));
        await tester.pumpAndSettle();
        expect(latest, findsOneWidget);
      });
    },
  );

  testWidgets('sticker-only message is previewed, removable and sendable', (
    tester,
  ) async {
    final api = _ChatApi();
    await _withRoom(tester, api, () async {
      bool enabled() =>
          tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.arrow_upward_rounded),
              )
              .onPressed !=
          null;
      expect(enabled(), isFalse);
      await tester.enterText(find.byType(TextField), '   ');
      await tester.pump();
      expect(enabled(), isFalse);
      await tester.tap(find.byTooltip('表情'));
      await tester.pumpAndSettle();
      expect(find.text('打招呼'), findsOneWidget);
      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('a.png'), findsNothing);
      await tester.tap(find.text('猫猫'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('猫爪'));
      await tester.pumpAndSettle();
      expect(enabled(), isTrue);
      expect(find.byType(InputChip), findsOneWidget);
      await tester.tap(find.byTooltip('移除猫爪'));
      await tester.pumpAndSettle();
      expect(enabled(), isFalse);
      await tester.tap(find.byTooltip('表情'));
      await tester.pumpAndSettle();
      expect(find.text('猫爪'), findsOneWidget);
      await tester.tap(find.text('常用'));
      await tester.pumpAndSettle();
      expect(api.stickerReads, 2);
      expect(api.posterReads, 1);
      await tester.tap(find.text('打招呼'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(api.sentRequests.single['attachmentIds'], ['a']);
      expect(api.sentRequests.single['delivery'], 'steer');
      expect(enabled(), isFalse);
    });
  });

  testWidgets(
    'long questions remain answerable above the keyboard and while rotating',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 620);
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final api = _ChatApi();
      api.pending.add({
        ...question,
        'actor': '一位名字非常长的伙伴',
        'text': '月亮还是深海？' * 100,
      });
      await _withRoom(tester, api, () async {
        await tester.enterText(find.byType(TextFormField), '深海，那里有鱼。');
        tester.view.viewInsets = const FakeViewPadding(bottom: 290);
        for (final size in [const Size(320, 620), const Size(620, 410)]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(TextField).hitTestable(), findsOneWidget);
          expect(
            tester
                .widget<TextField>(find.byType(TextField))
                .focusNode!
                .hasFocus,
            isTrue,
          );
          expect(find.text('深海，那里有鱼。'), findsOneWidget);
          expect(find.byTooltip('回复并继续').hitTestable(), findsOneWidget);
        }
        await tester.tap(find.byTooltip('回复并继续'));
        await tester.pumpAndSettle();
        expect(api.answers.single['text'], '深海，那里有鱼。');
      });
    },
  );
  testWidgets(
    'small screens keep draft and send action accessible above the keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 620);
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final api = _ChatApi();
      api.members.addAll([
        {'id': 'a', 'name': '一位名字很长的伙伴'},
        {'id': 'b', 'name': '另一位伙伴'},
      ]);
      api.runtime = {
        'topic': {'title': '这是一个标题比较长的聊天话题', 'id': 'news'},
        'contexts': {
          'a': {
            'pressure': {'projectedTokens': 50, 'contextWindow': 100},
          },
        },
        'running': [
          {'id': 'task', 'topicId': 'news'},
        ],
        'queued': [
          {'messageId': 'next', 'content': '等我一下'},
        ],
      };
      api.messages.add({
        ...message(0, '今天的天气很好！'),
        'senderId': 'a',
        'senderName': '一位名字很长的伙伴',
        'createdAt': DateTime.now().toIso8601String(),
      });
      await _withRoom(tester, api, () async {
        expect(find.byTooltip('排队发送，等当前回复结束'), findsOneWidget);
        await tester.tap(find.byTooltip('添加附件'));
        await tester.pumpAndSettle();
        expect(find.text('手机相册').hitTestable(), findsOneWidget);
        expect(find.text('录像'), findsOneWidget);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
        const draft = '多行内容测试\n附带第二行说明\n第三行';
        await tester.enterText(find.byType(TextField), draft);
        tester.view.viewInsets = const FakeViewPadding(bottom: 290);
        for (final size in [const Size(320, 620), const Size(620, 410)]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text(draft), findsOneWidget);
          expect(find.byType(TextField).hitTestable(), findsOneWidget);
          expect(
            tester
                .widget<TextField>(find.byType(TextField))
                .focusNode!
                .hasFocus,
            isTrue,
          );
          expect(find.byTooltip('发送').hitTestable(), findsOneWidget);
        }
      });
    },
  );

  testWidgets(
    'ordinary messages retain the same player until a new playback request',
    (tester) async {
      final api = _ChatApi();
      api.messages.add(
        message(
          0,
          '已分享歌曲',
          cards: [
            {'kind': 'music', 'id': 'first-card', 'title': '歌曲'},
          ],
        ),
      );
      final created = <int>[], disposed = <int>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        final args = call.arguments as Map;
        if (call.method == 'create') {
          created.add(args['id'] as int);
          return 7;
        }
        if (call.method == 'dispose') disposed.add(args['id'] as int);
        if (call.method == 'resize') {
          return {'width': args['width'], 'height': args['height']};
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );
      await _withRoom(tester, api, () async {
        await tester.tap(find.byTooltip('播放音乐'));
        await tester.pumpAndSettle();
        expect(created, hasLength(1));
        final music = created.single;
        await tester.enterText(find.byType(TextField), '继续聊天');
        await tester.pump();
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(api.messages.last['content'], '继续聊天');
        expect(disposed, isEmpty);
        for (var i = 2; i < 76; i++) {
          api.messages.add(message(i, '普通回复 $i'));
        }
        api.runtime = null;
        api.updates.add({'type': 'changed'});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(find.text('普通回复 75').hitTestable(), findsOneWidget);
        expect(api.streams, 1);
        expect(created, [music]);
        expect(disposed, isEmpty);

        api.messages.add(
          message(
            76,
            '视频',
            cards: [
              {
                'id': 'next-card',
                'kind': 'video',
                'title': '新视频',
                'player': 'https://player.bilibili.com/player.html',
              },
            ],
          ),
        );
        api.runtime = {
          'apps': ['music', 'video'],
        };
        api.updates.add({
          'type': 'video-present',
          'conversationId': 'room',
          'surface': 'chat',
          'cardId': 'next-card',
        });
        await tester.pumpAndSettle();
        expect(created, hasLength(2));
        expect(disposed, [music]);
      });
    },
  );
}
