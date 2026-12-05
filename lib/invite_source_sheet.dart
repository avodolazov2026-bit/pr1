import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation_repository.dart';
import 'package:geo_groups/qr_invite_screen.dart';

enum _InviteChannel { qrCode, shareLink }

typedef ShareGroupInvite = Future<void> Function({
  required String text,
  required String subject,
});

Future<void> shareGroupInvite({
  required String text,
  required String subject,
}) async {
  await SharePlus.instance.share(ShareParams(text: text, subject: subject));
}

Future<void> showGroupInviteOptions({
  required BuildContext context,
  GeoGroup? group,
  ShareGroupInvite? shareInvite,
  GroupInvitationRepository? invitations,
}) async {
  final channel = await showModalBottomSheet<_InviteChannel>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (context) => _InviteSourceSheet(group: group),
  );
  if (channel == null || !context.mounted) {
    return;
  }

  switch (channel) {
    case _InviteChannel.qrCode:
      if (group == null) {
        await _showNotice(
          context,
          title: 'QR-код группы',
          message:
              'Сначала сохраните группу, чтобы создать QR-код приглашения.',
        );
        return;
      }
      if (group.isFinished) {
        await _showNotice(
          context,
          title: 'QR-код группы',
          message: 'В завершённую группу нельзя приглашать участников.',
        );
        return;
      }
      if (!context.mounted) {
        return;
      }
      final link = await _inviteLink(
        context,
        group: group,
        invitations: invitations,
      );
      if (link == null || !context.mounted) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (context) => QrInviteScreen(group: group, inviteLink: link),
        ),
      );
      return;
    case _InviteChannel.shareLink:
      if (group == null) {
        await _showNotice(
          context,
          title: 'Ссылка-приглашение',
          message:
              'Сначала сохраните группу, чтобы создать ссылку-приглашение.',
        );
        return;
      }
      if (group.isFinished) {
        await _showNotice(
          context,
          title: 'Ссылка-приглашение',
          message: 'В завершённую группу нельзя приглашать участников.',
        );
        return;
      }
      if (!context.mounted) {
        return;
      }
      final link = await _inviteLink(
        context,
        group: group,
        invitations: invitations,
      );
      if (link == null || !context.mounted) {
        return;
      }
      final share = shareInvite ?? shareGroupInvite;
      try {
        await share(
          text: group.inviteMessage(link),
          subject: 'Приглашение в Qunora',
        );
      } catch (_) {}
      return;
  }
}

/// Ссылка из RPC create_or_get_group_invitation; локальный qrInviteToken не читаем.
Future<String?> _inviteLink(
  BuildContext context, {
  required GeoGroup group,
  required GroupInvitationRepository? invitations,
}) async {
  final repository = invitations ?? defaultGroupInvitationRepository();
  while (true) {
    try {
      final created = await repository.createOrGet(group.id);
      final token = created?.inviteToken;
      if (token != null && token.isNotEmpty) {
        // Тот же формат, что у buildGroupInvitePayload / groupInviteUrl.
        return groupInviteUrl(token);
      }
    } on PostgrestException {
      // Показать диалог повтора ниже.
    } catch (_) {
      // Сеть и прочие сбои — тот же диалог.
    }
    if (!context.mounted) {
      return null;
    }
    final retry = await _showInviteFetchError(context);
    if (retry != true || !context.mounted) {
      return null;
    }
  }
}

Future<bool?> _showInviteFetchError(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        content: const Text(
          'Не удалось получить приглашение. Проверьте связь',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Повторить'),
          ),
        ],
      );
    },
  );
}

Future<void> _showNotice(
  BuildContext context, {
  required String title,
  required String message,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Понятно'),
          ),
        ],
      );
    },
  );
}

class _InviteSourceSheet extends StatelessWidget {
  const _InviteSourceSheet({required this.group});

  final GeoGroup? group;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final currentGroup = group;
    final savedAndFinished = currentGroup != null && currentGroup.isFinished;
    final canInvite =
        currentGroup == null ||
        (!currentGroup.isFinished && currentGroup.currentUserIsActiveMember);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Пригласить участников', style: textTheme.titleLarge),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            enabled: canInvite && !savedAndFinished,
            leading: const Icon(Icons.qr_code_2_outlined),
            title: const Text('QR-код группы'),
            subtitle: Text(
              savedAndFinished
                  ? 'В завершённую группу нельзя приглашать участников'
                  : 'Показать код для присоединения',
            ),
            onTap: canInvite && !savedAndFinished
                ? () => Navigator.of(context).pop(_InviteChannel.qrCode)
                : null,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            enabled: canInvite && !savedAndFinished,
            leading: const Icon(Icons.ios_share_outlined),
            title: const Text('Поделиться ссылкой'),
            subtitle: Text(
              savedAndFinished
                  ? 'В завершённую группу нельзя приглашать участников'
                  : 'Отправить приглашение через другое приложение',
            ),
            onTap: canInvite && !savedAndFinished
                ? () => Navigator.of(context).pop(_InviteChannel.shareLink)
                : null,
          ),
        ],
      ),
    );
  }
}
