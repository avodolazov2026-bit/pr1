import 'package:flutter/material.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_status_style.dart';
import 'package:geo_groups/group_status_text.dart';
import 'package:geo_groups/theme/app_theme.dart';

class GroupCard extends StatelessWidget {
  const GroupCard({
    super.key,
    required this.group,
    required this.onTap,
    this.onInvite,
    this.now,
  });

  final GeoGroup group;
  final VoidCallback onTap;
  final VoidCallback? onInvite;

  /// Момент для [groupStatusShort]. Если null — [DateTime.now].
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final participating = !group.currentUserHasLeft;
    final onInvite = this.onInvite;
    final at = now ?? DateTime.now();
    final cardColor = colorScheme.brightness == Brightness.dark
        ? colorScheme.surfaceContainerHighest
        : AppColors.surfaceContainer;
    final statusStyle = GroupStatusStyle.of(colorScheme, group);
    const cardRadius = 18.0;
    final metaStyle = textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );
    final scheduleStyle = textTheme.bodyMedium?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );

    return Opacity(
      opacity: group.isFinished ? 0.55 : 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: BorderRadius.circular(cardRadius),
          boxShadow: AppTheme.cardShadows(colorScheme.brightness),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(cardRadius),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  InkWell(
                    onTap: onTap,
                    borderRadius: BorderRadius.circular(cardRadius),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  group.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.titleMedium,
                                ),
                              ),
                              const SizedBox(width: 8),
                              GroupStatusBadge(group: group),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            groupStatusShort(group, at),
                            style: metaStyle,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Начало ${formatGroupSchedulePoint(group.startsAt)}',
                            style: scheduleStyle,
                          ),
                          if (group.endsAt case final endsAt?) ...[
                            const SizedBox(height: 2),
                            Text(
                              'Окончание ${formatGroupSchedulePoint(endsAt)}',
                              style: scheduleStyle,
                            ),
                          ],
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: Row(
                                  children: [
                                    Icon(
                                      participating
                                          ? Icons.check_circle
                                          : Icons.logout,
                                      size: 18,
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        participating
                                            ? 'Участвую'
                                            : 'Покинул группу',
                                        overflow: TextOverflow.ellipsis,
                                        style: metaStyle,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    Icon(
                                      Icons.people_outline,
                                      size: 18,
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        'Участников: ${group.activeMemberCount}',
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.end,
                                        style: metaStyle,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          if (group.invitedCount > 0) ...[
                            const SizedBox(height: 6),
                            Align(
                              alignment: Alignment.centerRight,
                              child: Text(
                                'Приглашены: ${group.invitedCount}',
                                style: metaStyle,
                              ),
                            ),
                          ],
                          if (group.isUpcoming) ...[
                            const SizedBox(height: 12),
                            Text(
                              'Карта и обмен геопозицией станут доступны после начала',
                              style: scheduleStyle,
                            ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: onTap,
                                child: const Text('Подробнее'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (onInvite != null) ...[
                    const Divider(height: 1, thickness: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Center(
                        child: OutlinedButton.icon(
                          onPressed: onInvite,
                          icon: const Icon(Icons.person_add_alt_1_outlined),
                          label: const Text('Пригласить в группу'),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              Positioned(
                top: 0,
                right: 0,
                bottom: 0,
                child: GroupStatusStripe(color: statusStyle.line),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Правая полоса статуса. Лежит внутри обрезанной карточки и тянется по её высоте.
class GroupStatusStripe extends StatelessWidget {
  const GroupStatusStripe({super.key, required this.color});

  final Color color;

  static const width = 4.0;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: ColoredBox(color: color),
    );
  }
}
