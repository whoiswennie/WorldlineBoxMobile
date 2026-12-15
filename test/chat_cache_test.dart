import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:worldlinebox_mobile/chat_cache.dart';

void main() {
  test(
    'a queued write snapshots its outbox before the next mutation',
    () async {
      final root = await Directory.systemTemp.createTemp('wlb-mobile-queue-');
      addTearDown(() => root.delete(recursive: true));
      final cache = ChatCache('test', file: File('${root.path}/chat.json'));
      final pending = {
        'id': {'content': '原始消息'},
      };
      final save = cache.write({}, {}, outbox: pending);
      pending['id']!['content'] = '下一次修改';
      pending.clear();
      await save;
      expect((await cache.read())['outbox'], {
        'id': {'content': '原始消息'},
      });
    },
  );

  test('large display history never blocks or displaces the journal', () async {
    final root = await Directory.systemTemp.createTemp('wlb-mobile-budget-');
    addTearDown(() => root.delete(recursive: true));
    final cache = ChatCache('test', file: File('${root.path}/chat.json'));
    final pending = {
      'id': {'content': '待发送'},
    };
    final transfers = {
      'textDrafts': {'room': '正在编辑'},
    };
    await cache.write(
      {},
      {
        'room': [
          {'content': '界' * (1 << 21)},
        ],
      },
      outbox: pending,
      transfers: transfers,
    );
    final saved = await cache.read();
    expect(saved['outbox'], pending);
    expect(saved['transfers'], transfers);
    expect(saved['own'], isEmpty);
    // A failed oversized journal write must leave the previous one intact.
    await expectLater(
      cache.write({}, {}, outbox: {'id': 'x' * (4 << 20)}),
      throwsA(isA<FileSystemException>()),
    );
    expect(await cache.read(), saved);
  });

  test(
    'retains an undelivered message after re-opening and clearing display cache',
    () async {
      final root = await Directory.systemTemp.createTemp('wlb-mobile-cache-');
      try {
        final file = File('${root.path}/chat.json');
        final pending = {
          'retry-id': {
            'requestId': 'retry-id',
            'conversationId': 'test',
            'content': '消息',
          },
        };
        await ChatCache('test', file: file).write(
          {
            'companions': [
              {'id': 'test'},
            ],
          },
          {
            'test': [
              {'id': 'delivered'},
            ],
          },
          outbox: pending,
        );
        final reopened = ChatCache('test', file: file);
        expect((await reopened.read())['outbox'], pending);
        await reopened.write({}, {}, outbox: pending);
        expect(await reopened.read(), {
          'directory': {},
          'own': {},
          'outbox': pending,
        });
        await reopened.clear();
        expect(await reopened.read(), isEmpty);
      } finally {
        await root.delete(recursive: true);
      }
    },
  );
}
