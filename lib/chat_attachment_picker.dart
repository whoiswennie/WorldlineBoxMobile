import 'dart:io';

import 'package:file_picker/file_picker.dart';
// Use the same Material widgets as the composer.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

import 'mobile_api.dart';

enum ChatAttachmentSource {
  gallery('手机相册', Icons.photo_library_outlined),
  videos('本地视频', Icons.video_library_outlined),
  file('手机文件', Icons.folder_outlined),
  photo('拍照', Icons.photo_camera_outlined),
  movie('录像', Icons.videocam_outlined);

  const ChatAttachmentSource(this.label, this.icon);
  final String label;
  final IconData icon;

  bool get isCamera => this == photo || this == movie;
}

typedef PickedAttachment = ({String name, String? path});

Future<ChatAttachmentSource?> chooseAttachmentSource(
  BuildContext context, {
  required ValueChanged<bool> onOriginal,
}) => showModalBottomSheet<ChatAttachmentSource>(
  context: context,
  showDragHandle: true,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final large = MediaQuery.textScalerOf(context).scale(14) > 19;
    var original = false;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '添加附件',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '选好后可在输入框确认再发送',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final stacked = large || width < 270;
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final source in ChatAttachmentSource.values)
                      SizedBox(
                        width: stacked
                            ? width
                            : source == ChatAttachmentSource.gallery ||
                                  source == ChatAttachmentSource.videos
                            ? (width - 10) / 2
                            : (width - 20) / 3,
                        child: Material(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                          ),
                          color: colors.surfaceContainerLow,
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => Navigator.pop(context, source),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 16,
                                horizontal: 4,
                              ),
                              child: Flex(
                                direction: stacked
                                    ? Axis.horizontal
                                    : Axis.vertical,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    source.icon,
                                    color: colors.primary,
                                    size: 25,
                                  ),
                                  const SizedBox(width: 10, height: 10),
                                  Text(
                                    source.label,
                                    style: theme.textTheme.labelLarge,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            StatefulBuilder(
              builder: (context, update) => SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('拍照发送原图'),
                subtitle: const Text('默认用高清照片节省流量，相册和录像保留原文件'),
                value: original,
                onChanged: (v) {
                  update(() => original = v);
                  onOriginal(v);
                },
              ),
            ),
          ],
        ),
      ),
    );
  },
);

String _albumLabel(AssetPathEntity path, bool videosOnly) {
  if (path.isAll) return videosOnly ? '所有视频' : '图片和视频';
  return switch (path.name.toLowerCase()) {
    'camera' => '相机',
    'screenshots' => '截屏',
    _ => path.name,
  };
}

Future<List<PickedAttachment>> pickChatFiles(
  BuildContext context,
  ChatAttachmentSource source,
  int limit,
) async {
  if (source == ChatAttachmentSource.file) {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: limit > 1,
    );
    return [
      for (final file in result?.files ?? <PlatformFile>[])
        (name: file.name, path: file.path),
    ];
  }
  final videosOnly = source == ChatAttachmentSource.videos;
  final List<AssetEntity>? assets;
  try {
    assets = await AssetPicker.pickAssets(
      context,
      pickerConfig: AssetPickerConfig(
        maxAssets: limit,
        requestType: videosOnly ? RequestType.video : RequestType.common,
        textDelegate: const AssetPickerTextDelegate(),
        pathNameBuilder: (path) => _albumLabel(path, videosOnly),
        themeColor: Theme.of(context).colorScheme.primary,
      ),
    );
  } on StateError catch (error) {
    if (!error.message.contains('Permission state')) rethrow;
    throw const MobileException('请在手机设置中允许访问照片和视频，再打开相册。');
  }
  final files = <PickedAttachment>[];
  for (final asset in assets ?? <AssetEntity>[]) {
    String? name = asset.title;
    File? file;
    try {
      if (name == null || name.isEmpty) name = await asset.titleAsync;
      file = await asset.file;
    } on PlatformException {
      // The user can still attach other items if one was removed from the album.
    }
    files.add((
      name: (name?.isNotEmpty ?? false)
          ? name!
          : file?.uri.pathSegments.last ?? '媒体文件',
      path: file?.path,
    ));
  }
  return files;
}

/// Android can recreate the chat process while the system camera is in front.
/// Its plugin keeps one global result, so only the initiating request may claim it.
class ChatCamera {
  static Future<File> _owner() async => File(
    '${(await getApplicationSupportDirectory()).path}/chat-camera-request',
  );

  static Future<XFile?> capture(
    String id,
    bool video, {
    required bool original,
    required bool local,
  }) async {
    await (await _owner()).writeAsString(id, flush: true);
    final picker = ImagePicker();
    return video
        ? picker.pickVideo(source: ImageSource.camera)
        : picker.pickImage(
            source: ImageSource.camera,
            requestFullMetadata: false,
            maxWidth: original ? null : (local ? 2560 : 2048),
            maxHeight: original ? null : (local ? 2560 : 2048),
            imageQuality: original ? null : (local ? 92 : 88),
          );
  }

  static Future<XFile?> recover(String id) async {
    final owner = await _owner();
    if (!await owner.exists() || await owner.readAsString() != id) return null;
    final result = await ImagePicker().retrieveLostData();
    if (result.exception case final error?) throw error;
    return result.files?.firstOrNull;
  }

  static String name(XFile file, bool video, int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp)
        .toIso8601String()
        .replaceFirst('T', '_')
        .replaceAll(':', '-')
        .split('.')
        .first;
    final extension = RegExp(
      r'\.([a-zA-Z0-9]{1,8})$',
    ).firstMatch(file.name)?.group(1);
    return '${video ? "录像" : "照片"}_$date.${extension ?? (video ? "mp4" : "jpg")}';
  }

  static Future<void> discardTempFile(String path) async {
    try {
      final cache = await getTemporaryDirectory();
      final file = File(path);
      if (file.absolute.path.startsWith(
            '${cache.absolute.path}${Platform.pathSeparator}',
          ) &&
          await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Android may already have reclaimed the camera cache.
    }
  }
}
