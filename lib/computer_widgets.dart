// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// The same computer should be recognizable in discovery and in the switcher.
class ComputerTile extends StatelessWidget {
  const ComputerTile({
    super.key,
    required this.name,
    required this.onTap,
    this.address,
    this.badge,
    this.online,
    this.current = false,
    this.identifier,
  });

  final String name;
  final String? address;
  final String? badge;
  final bool? online;
  final bool current;
  final String? identifier;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = current ? colors.primaryContainer : colors.surface;
    return Semantics(
      button: onTap != null,
      selected: current,
      child: Material(
        color: surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: current
                ? colors.primary.withValues(alpha: .22)
                : colors.outlineVariant,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
            child: Row(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: current
                        ? colors.surface
                        : colors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(11),
                    child: Icon(
                      Icons.desktop_windows_rounded,
                      color: current ? colors.primary : colors.onSurfaceVariant,
                      size: 22,
                    ),
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 5),
                      DefaultTextStyle(
                        style: theme.textTheme.bodySmall!.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 9,
                          runSpacing: 4,
                          children: [
                            if (online case final bool connected)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.circle,
                                    size: 7,
                                    color: connected
                                        ? colors.primary
                                        : colors.outline,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(connected ? '在线' : '未连接'),
                                ],
                              ),
                            if (address != null)
                              Text(
                                address!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            if (badge != null)
                              Text(
                                badge!,
                                style: TextStyle(
                                  color: colors.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            if (identifier != null) Text(identifier!),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                if (current)
                  Icon(Icons.check_circle_rounded, color: colors.primary)
                else if (onTap != null)
                  Icon(
                    Icons.chevron_right_rounded,
                    color: colors.onSurfaceVariant,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ConnectionNotice extends StatelessWidget {
  const ConnectionNotice(
    this.text, {
    super.key,
    this.retry,
    this.error = false,
  });
  final String text;
  final VoidCallback? retry;
  final bool error;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = error ? colors.onErrorContainer : colors.onSurface;
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: error ? colors.errorContainer : colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                error
                    ? Icons.error_outline_rounded
                    : Icons.info_outline_rounded,
                color: foreground,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      text,
                      style: TextStyle(color: foreground, height: 1.5),
                    ),
                    if (retry != null)
                      TextButton.icon(
                        onPressed: retry,
                        style: TextButton.styleFrom(
                          foregroundColor: foreground,
                        ),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('重新连接'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
