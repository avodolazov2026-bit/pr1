import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:geo_groups/geo_group.dart';

class _InviteMessageText extends StatelessWidget {
  const _InviteMessageText({required this.group, required this.link});

  final GeoGroup group;
  final String link;

  @override
  Widget build(BuildContext context) {
    final message = group.inviteMessage(link);
    final linkStart = message.lastIndexOf(link);
    return Text.rich(
      TextSpan(
        style: Theme.of(context).textTheme.bodyLarge,
        children: [
          TextSpan(text: message.substring(0, linkStart)),
          TextSpan(
            text: link,
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
              decoration: TextDecoration.underline,
            ),
          ),
        ],
      ),
      softWrap: true,
    );
  }
}

class QrInviteScreen extends StatelessWidget {
  const QrInviteScreen({super.key, required this.group, this.inviteLink});

  final GeoGroup group;
  final String? inviteLink;

  String get _link => inviteLink ?? buildGroupInviteLink(group);

  bool get _canCopy {
    final saved = GroupsStore.instance.groupById(group.id);
    final hasLink = inviteLink != null
        ? inviteLink!.isNotEmpty
        : group.qrInviteToken.isNotEmpty;
    return identical(saved, group) &&
        !group.isFinished &&
        hasLink &&
        group.currentUserIsActiveOrganizer;
  }

  Future<void> _copyPayload(BuildContext context) async {
    final payload = _link;
    try {
      await Clipboard.setData(
        ClipboardData(text: group.inviteMessage(payload)),
      );
    } catch (_) {
      return;
    }
    if (!context.mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Код приглашения скопирован')));
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final canCopy = _canCopy;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final qrSize = (screenWidth - 96).clamp(180.0, 300.0);

    return Scaffold(
      appBar: AppBar(title: const Text('QR-код приглашения')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: QrImageView(
                    data: _link,
                    version: QrVersions.auto,
                    size: qrSize,
                    backgroundColor: colorScheme.surface,
                    errorCorrectionLevel: QrErrorCorrectLevel.M,
                    eyeStyle: QrEyeStyle(
                      eyeShape: QrEyeShape.square,
                      color: colorScheme.onSurface,
                    ),
                    dataModuleStyle: QrDataModuleStyle(
                      dataModuleShape: QrDataModuleShape.square,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              group.name,
              style: textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              group.scheduleSummary,
              style: textTheme.bodyLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            _InviteMessageText(group: group, link: _link),
            const SizedBox(height: 16),
            Text(
              'Покажите этот код человеку, которого хотите пригласить в группу.',
              style: textTheme.bodyLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            DecoratedBox(
              decoration: BoxDecoration(
                color: colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'Код не передаёт вашу геолокацию. Присоединение к группе потребует отдельного подтверждения.',
                  style: textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (canCopy) ...[
                OutlinedButton.icon(
                  onPressed: () => _copyPayload(context),
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('Скопировать код приглашения'),
                ),
                const SizedBox(height: 12),
              ],
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Готово'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
