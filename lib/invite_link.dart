import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation_repository.dart';

/// Идентификатор приглашения из QR.
///
/// То же правило, что у сервера: 64 hex-символа.
/// Принимает ссылку `https://qunora.pro/invite/...` и `qunora://join/...`.
/// Пустая строка, чужая ссылка, короткий код и произвольный текст дают null.
String? parseInviteQrPayload(String raw) {
  final text = raw.trim();
  if (text.isEmpty) {
    return null;
  }
  final https = parseGroupInvitePayload(text);
  if (https != null) {
    return _tokenOrNull(https.inviteToken);
  }
  final uri = Uri.tryParse(text);
  if (uri == null || uri.scheme != 'qunora' || uri.host != 'join') {
    return null;
  }
  if (uri.hasQuery || uri.fragment.isNotEmpty) {
    return null;
  }
  if (uri.pathSegments.length != 1) {
    return null;
  }
  return _tokenOrNull(uri.pathSegments.single);
}

String? _tokenOrNull(String token) {
  if (!isGroupInviteToken(token)) {
    return null;
  }
  return token;
}
