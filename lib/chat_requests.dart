part of 'chat.dart';

// Request ids belong to one running message. Neither transcript rows nor
// pending requests from an old connection should be used to send a reply.
typedef _RequestKey = ({String room, String message, String kind, String id});

_RequestKey _keyFor(String room, Json prompt) => (
  room: room,
  message: prompt['messageId'],
  kind: prompt['kind'],
  id: prompt['id'],
);

List<Json> _requests(Json live) => objects(live['pendingActions']);

bool _canDecide(Json prompt) =>
    prompt['kind'] == 'approval' &&
    prompt['nativeIntent'] == null &&
    (prompt['scope'] == 'application' ||
        prompt['scope'] == 'system-input' ||
        prompt['remote'] == true);

extension _ChatRequests on _CompanionWorkspaceState {
  void _syncRequests(String room, Json state, Map<String, Json> messages) {
    final requests = <_RequestKey, Json>{};
    void add(Json prompt) {
      if (prompt['conversationId'] != null &&
          prompt['conversationId'] != room) {
        return;
      }
      if (prompt['id'] is! String ||
          prompt['messageId'] is! String ||
          prompt['id'].isEmpty ||
          prompt['messageId'].isEmpty) {
        return;
      }
      if (prompt['kind'] == 'question') {
        if (prompt['text'] is! String || prompt['text'].trim().isEmpty) return;
      } else if (prompt['kind'] != 'approval') {
        return;
      }
      requests[_keyFor(room, prompt)] = prompt;
    }

    for (final prompt in objects(state['pendingActions'])) {
      add(prompt);
    }
    if (state['approval'] case final Json prompt) {
      add({...prompt, 'kind': 'approval'});
    }
    // Older hosts expose the question only on the running execution.
    // An explicit empty pending list, however, means it was resolved.
    if (state['pendingActions'] == null) {
      for (final message in objects(state['messages'])) {
        final question = object(message['execution'])['question'];
        if (message['status'] == 'running' && question is Json) {
          add({
            ...question,
            'kind': 'question',
            'messageId': message['id'],
            'companionId': message['senderId'],
            'conversationId': message['conversationId'],
          });
        }
      }
    }
    bool expired(_RequestKey key) =>
        key.room == room && !requests.containsKey(key);
    _answerDrafts.removeWhere((key, _) => expired(key));
    _answerErrors.removeWhere((key, _) => expired(key));
    _submitted.removeWhere(expired);
    requests.removeWhere((key, _) => _submitted.contains(key));

    if (!requests.containsKey(_selectedQuestion)) _selectedQuestion = null;
    final questions = requests.keys.where((key) => key.kind == 'question');
    if (_selectedQuestion == null &&
        questions.length == 1 &&
        !_requests(
          _liveChat.value,
        ).any((p) => _keyFor(room, p) == questions.single) &&
        _composer.text.isEmpty &&
        !_sending &&
        !_changingTopic &&
        !_roomUploading &&
        !_dictating &&
        _recordingRoom == null &&
        (_attachments[room]?.isEmpty ?? true)) {
      _selectedQuestion = questions.single;
      if (_composerFocus.hasFocus) _focusQuestion(questions.single);
    }
    _liveChat.value = {
      'room': room,
      'pendingActions': requests.values.toList(),
      'messages': messages,
    };
  }

  String _requestActor(Json prompt) =>
      prompt['actor'] ??
      _people[prompt['companionId']]?['name'] ??
      object(_liveChat.value['messages'])[prompt['messageId']]?['senderName'] ??
      '伙伴';

  bool _currentRequest(_RequestKey key) =>
      _online &&
      _room == key.room &&
      _liveChat.value['room'] == key.room &&
      _requests(_liveChat.value).any((p) => _keyFor(key.room, p) == key);

  void _openQuestion(Json prompt) {
    final room = _room;
    if (room == null) return;
    final key = _keyFor(room, prompt);
    if (!_currentRequest(key)) return;
    if (_recordingRoom != null || _dictating) {
      _show('请先结束录音转文字。');
      return;
    }
    if (_changingTopic) return;
    _composerFocus.unfocus();
    _update(() => _selectedQuestion = key);
    _focusQuestion(key);
  }

  void _focusQuestion(_RequestKey key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _selectedQuestion == key && _answerFocus.context != null) {
        _answerFocus.requestFocus();
      }
    });
  }

  Future<void> _submitRequest(_RequestKey key, {bool? approved}) async {
    final api = _api;
    if (api == null || !_currentRequest(key) || _submitting.contains(key)) {
      return;
    }
    final text = _answerDrafts[key]?.trim() ?? '';
    if (approved == null) {
      if (key.kind != 'question' || text.isEmpty || text.length > 12000) return;
    } else if (!_requests(
      _liveChat.value,
    ).any((p) => _keyFor(key.room, p) == key && _canDecide(p))) {
      return;
    }

    _update(() {
      _submitting.add(key);
      _answerErrors.remove(key);
    });
    try {
      if (approved == null) {
        await api.request('execution.answer', {
          'messageId': key.message,
          'questionId': key.id,
          'text': text,
        });
      } else {
        await api.request('execution.approval', {
          'messageId': key.message,
          'approvalId': key.id,
          'approved': approved,
        });
      }
      if (!mounted || !identical(api, _api)) return;
      _answerDrafts.remove(key);
      // The acknowledgement can precede the next desktop snapshot.
      if (_currentRequest(key)) {
        _submitted.add(key);
        if (_selectedQuestion == key) _selectedQuestion = null;
        _liveChat.value = {
          ..._liveChat.value,
          'pendingActions': [
            for (final p in _requests(_liveChat.value))
              if (_keyFor(key.room, p) != key) p,
          ],
        };
      }
    } catch (error) {
      if (mounted && identical(api, _api) && _room == key.room) {
        if (key.kind == 'question' && _currentRequest(key)) {
          _answerErrors[key] = connectionError(error);
        } else {
          _show(connectionError(error));
        }
      }
    } finally {
      if (mounted) {
        _update(() => _submitting.remove(key));
        if (identical(api, _api) && _room == key.room) await _refresh();
      }
    }
  }

  Widget _questionPanel(String room, Json prompt, bool compact) {
    final key = _keyFor(room, prompt);
    final actor = _requestActor(prompt);
    final colors = Theme.of(context).colorScheme;
    final busy = _submitting.contains(key);
    final sender =
        prompt['companionId'] ??
        object(_liveChat.value['messages'])[key.message]?['senderId'] ??
        '';
    return Material(
      key: ValueKey(key),
      color: colors.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 0, 8, compact ? 4 : 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                _avatar(id: sender, name: actor, size: 26),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    actor,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '请你补充信息',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: colors.primary),
                  ),
                ),
                IconButton(
                  tooltip: '收起问题',
                  icon: const Icon(Icons.close_rounded, size: 19),
                  onPressed: () => _update(() => _selectedQuestion = null),
                ),
              ],
            ),
            Container(
              constraints: BoxConstraints(maxHeight: compact ? 54 : 106),
              margin: const EdgeInsets.only(right: 6, bottom: 6),
              padding: const EdgeInsets.only(left: 10),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: colors.primaryContainer, width: 3),
                ),
              ),
              child: SingleChildScrollView(
                primary: false,
                child: SelectableText(
                  prompt['text'],
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 14,
                    height: 1.45,
                  ),
                ),
              ),
            ),
            StatefulBuilder(
              builder: (context, rebuild) {
                final text = _answerDrafts[key]?.trim() ?? '';
                final submit = busy || text.isEmpty || text.length > 12000
                    ? null
                    : () => _submitRequest(key);
                final icon = busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.reply_rounded, size: 18);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            initialValue: _answerDrafts[key],
                            focusNode: _answerFocus,
                            readOnly: busy,
                            minLines: 1,
                            maxLines: compact ? 1 : 4,
                            keyboardType: TextInputType.multiline,
                            textInputAction: TextInputAction.newline,
                            maxLength: 12000,
                            decoration: InputDecoration(
                              hintText: '输入你的回复…',
                              counterText: '',
                              errorText: text.length > 12000
                                  ? '回复不能超过 12000 个字符'
                                  : _answerErrors[key],
                              errorMaxLines: 2,
                              isDense: true,
                              filled: true,
                              fillColor: colors.surfaceContainerLow,
                              border: OutlineInputBorder(
                                borderSide: BorderSide.none,
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            onChanged: (value) => rebuild(() {
                              _answerDrafts[key] = value;
                              _answerErrors.remove(key);
                            }),
                          ),
                        ),
                        if (compact)
                          IconButton.filled(
                            tooltip: '回复并继续',
                            icon: icon,
                            onPressed: submit,
                          ),
                      ],
                    ),
                    if (!compact) ...[
                      const SizedBox(height: 4),
                      FilledButton.icon(
                        icon: icon,
                        onPressed: submit,
                        label: Text(busy ? '正在回复…' : '回复并继续'),
                      ),
                    ],
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
