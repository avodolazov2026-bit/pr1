import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation_repository.dart';
import 'package:geo_groups/invite_link.dart';

/// Токен из https://qunora.pro/invite/<64 hex>. Иначе null.
String? groupInviteTokenFromUri(Uri uri) {
  final parsed = parseGroupInvitePayload(uri.toString());
  if (parsed == null || !isGroupInviteToken(parsed.inviteToken)) {
    return null;
  }
  return parsed.inviteToken;
}

bool isGroupJoinLink(Uri uri) => groupInviteTokenFromUri(uri) != null;

/// Токен из ссылки, `qunora://join/<64 hex>` или уже выделенного идентификатора.
/// Иначе null. Короткий и чужой текст сюда не проходит.
String? groupInviteTokenFromText(String raw) {
  final text = raw.trim();
  if (text.isEmpty) {
    return null;
  }
  if (isGroupInviteToken(text)) {
    return text;
  }
  final uri = Uri.tryParse(text);
  if (uri != null && uri.hasScheme) {
    final token = groupInviteTokenFromUri(uri);
    if (token != null) {
      return token;
    }
  }
  final id = parseInviteQrPayload(text);
  if (id != null && isGroupInviteToken(id)) {
    return id;
  }
  return null;
}

enum SavedInviteStatus { saved, unavailable, rejected, failed, stale }

class SavedInviteAttempt {
  const SavedInviteAttempt._(this.status, this.message);

  const SavedInviteAttempt.saved() : this._(SavedInviteStatus.saved, null);

  const SavedInviteAttempt.unavailable()
    : this._(SavedInviteStatus.unavailable, 'Приглашение недоступно');

  const SavedInviteAttempt.rejected()
    : this._(SavedInviteStatus.rejected, 'Не удалось распознать приглашение');

  const SavedInviteAttempt.failed(String message)
    : this._(SavedInviteStatus.failed, message);

  const SavedInviteAttempt.stale() : this._(SavedInviteStatus.stale, null);

  final SavedInviteStatus status;
  final String? message;

  bool get isSaved => status == SavedInviteStatus.saved;
}

/// Сначала resolve, и только потом save.
/// [stillCurrent] ложный после смены сессии или закрытия: save не начинается,
/// а уже полученный ответ не считается успехом.
Future<SavedInviteAttempt> saveResolvedGroupInvite({
  required GroupInvitationRepository repository,
  required String token,
  required bool Function() stillCurrent,
}) async {
  if (!stillCurrent()) {
    return const SavedInviteAttempt.stale();
  }
  if (!isGroupInviteToken(token)) {
    return const SavedInviteAttempt.rejected();
  }
  try {
    final resolved = await repository.resolve(token);
    if (!stillCurrent()) {
      return const SavedInviteAttempt.stale();
    }
    if (resolved == null) {
      return const SavedInviteAttempt.unavailable();
    }
    final saved = await repository.save(token);
    if (!stillCurrent()) {
      return const SavedInviteAttempt.stale();
    }
    if (saved == null) {
      return const SavedInviteAttempt.unavailable();
    }
    return const SavedInviteAttempt.saved();
  } on PostgrestException catch (error) {
    if (!stillCurrent()) {
      return const SavedInviteAttempt.stale();
    }
    return SavedInviteAttempt.failed(_inviteFailureMessage(error.message));
  } on AuthException catch (error) {
    if (!stillCurrent()) {
      return const SavedInviteAttempt.stale();
    }
    return SavedInviteAttempt.failed(_inviteFailureMessage(error.message));
  } catch (_) {
    if (!stillCurrent()) {
      return const SavedInviteAttempt.stale();
    }
    return const SavedInviteAttempt.failed('Не удалось сохранить приглашение');
  }
}

String _inviteFailureMessage(String message) {
  final text = message.trim();
  if (text.isEmpty) {
    return 'Не удалось сохранить приглашение';
  }
  return text;
}

/// Адрес qunora.pro/invite/..., но токен не проходит ^[0-9a-f]{64}$.
bool isMalformedGroupInviteLink(Uri uri) {
  if (uri.scheme != 'https' || uri.host != 'qunora.pro') {
    return false;
  }
  if (uri.pathSegments.isEmpty || uri.pathSegments.first != 'invite') {
    return false;
  }
  return groupInviteTokenFromUri(uri) == null;
}
