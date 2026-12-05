import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/geo_coordinate.dart';
import 'package:geo_groups/group_invitation.dart';
import 'package:geo_groups/group_repository.dart';

/// Совпадает с флагом локального репозитория групп. RPC в этом режиме не вызывается.
const _useLocalGroupRepository = bool.fromEnvironment(
  'USE_LOCAL_GROUP_REPOSITORY',
);

/// Ошибка завершения группы на сервере. Локальная модель к этому моменту уже возвращена.
class GroupRequestException implements Exception {
  const GroupRequestException(this.message);

  final String message;

  @override
  String toString() => message;
}

enum MemberRole { organizer, participant }

enum MembershipStatus { active, invited, left, removedByOrganizer }

/// Id аккаунта, для которого загружен текущий список групп.
/// Пусто после выхода, пока новая сессия не запишет свой список.
String? loadedAccountUserId;

String? _authSessionUserId() {
  try {
    if (!Supabase.instance.isInitialized) {
      return null;
    }
    final id = Supabase.instance.client.auth.currentUser?.id;
    if (id == null || id.isEmpty) {
      return null;
    }
    return id;
  } catch (_) {
    return null;
  }
}

/// Подмена только в тестах. Боевой код читает auth.currentUser.
String? Function() readSessionUserId = _authSessionUserId;

/// Сигнал смены UID. Сам по себе экран приглашений при входе не уничтожается.
final sessionEpoch = ValueNotifier<int>(0);

String? get sessionUserId {
  final id = readSessionUserId();
  if (id == null || id.isEmpty) {
    return null;
  }
  return id;
}

/// Строки groups + memberships для [GroupsStore.reloadGroup].
typedef GroupReloadRows = ({
  List<Map<String, dynamic>> groupRows,
  List<Map<String, dynamic>> membershipRows,
});

/// Подмена только в тестах. Боевой код читает Supabase.
Future<GroupReloadRows> Function(String groupId) fetchGroupReload =
    _fetchGroupReloadFromSupabase;

Future<GroupReloadRows> _fetchGroupReloadFromSupabase(String groupId) async {
  final groupRows = await Supabase.instance.client
      .from('groups')
      .select(
        'id,name,creator_id,created_at,starts_at,ends_at,ended_at,ended_by_user_id',
      )
      .eq('id', groupId);
  final membershipRows = await Supabase.instance.client
      .from('memberships')
      .select('group_id,user_id,role,status,display_name,avatar_id')
      .eq('group_id', groupId);
  return (
    groupRows: _asRowMaps(groupRows),
    membershipRows: _asRowMaps(membershipRows),
  );
}

/// UID сессии. Пустая строка, если сессии нет.
String get groupActorUserId => sessionUserId ?? '';

/// Короткое имя для подписи, пока профиль не прочитан. Без сессии пусто.
String get groupActorName => groupActorUserId.isEmpty ? '' : 'Вы';

bool _sameUser(String id) {
  final session = sessionUserId;
  return id.isNotEmpty && session != null && id == session;
}

/// Участники новой группы. Создатель всегда активный организатор и встречается один раз.
List<GroupMember> membersForNewGroup({
  required String creatorId,
  required String creatorName,
  String creatorAvatarId = defaultAvatarId,
  List<GroupMember> others = const [],
}) {
  final avatarId = creatorAvatarId.isEmpty ? defaultAvatarId : creatorAvatarId;
  final members = <GroupMember>[
    GroupMember(
      id: creatorId,
      name: creatorName,
      avatarId: avatarId,
      role: MemberRole.organizer,
      status: MembershipStatus.active,
    ),
  ];
  final seen = <String>{creatorId};
  for (final member in others) {
    if (seen.add(member.id)) {
      members.add(member);
    }
  }
  return members;
}

const defaultAvatarId = 'teal_person';

class GroupMember {
  GroupMember({
    required this.id,
    required this.name,
    this.avatarId = defaultAvatarId,
    this.role = MemberRole.participant,
    this.status = MembershipStatus.active,
    this.distanceMeters,
  });

  final String id;

  /// Имя, выбранное для этой группы. Не следует за последующими правками профиля.
  String name;

  /// Имя для UI: уже после coalesce membership.display_name.
  String get displayName => name;

  /// Аватар, выбранный для этой группы.
  String avatarId;

  /// Снимок аватара для отображения. Пустое значение заменяется пресетом.
  String get displayAvatarId => avatarId.isEmpty ? defaultAvatarId : avatarId;
  final MemberRole role;
  MembershipStatus status;

  /// Расстояние только у активного участника. У приглашённого его нет.
  final int? distanceMeters;

  bool get isCurrentUser => _sameUser(id);
}

/// Логический статус группы по расписанию. Текст бейджа и цвета берутся отсюда.
enum GroupScheduleStatus { upcoming, active, finished, cancelled, expired }

class GeoGroup {
  GeoGroup({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.startsAt,
    required this.endsAt,
    required this.members,
    this.createdByUserId,
    List<GroupMemberLocation> memberLocations = const [],
    String? qrInviteToken,
  }) : qrInviteToken = qrInviteToken ?? '',
       _memberLocations = _memberLocationsFor(members, memberLocations);

  final String id;
  String name;
  final DateTime createdAt;

  /// Токен локальной проверки вставленного приглашения. Клиент его для ссылки не создаёт.
  final String qrInviteToken;

  /// Начало группы. Меняется только пока группа запланирована, поэтому поле не final.
  DateTime startsAt;

  /// null — группа бессрочная и не завершается по времени.
  DateTime? endsAt;

  /// Организатор завершил группу раньше срока. Объект и приглашения сохраняются.
  bool endedByOrganizer = false;

  /// Момент ручной отмены или завершения. null у старых групп без этой отметки.
  DateTime? endedAt;
  final List<GroupMember> members;

  /// Последние известные позиции участников. Пусто, пока координаты не заданы.
  final List<GroupMemberLocation> _memberLocations;

  List<GroupMemberLocation> get memberLocations =>
      List<GroupMemberLocation>.unmodifiable(_memberLocations);

  /// Кто создал группу. Общий список групп не делится по пользователям.
  final String? createdByUserId;

  bool get createdByCurrentUser =>
      createdByUserId != null && _sameUser(createdByUserId!);

  bool get currentUserHasLeft => members.any(
    (member) => member.isCurrentUser && member.status == MembershipStatus.left,
  );

  bool get currentUserIsActiveOrganizer => members.any(
    (member) =>
        member.isCurrentUser &&
        member.role == MemberRole.organizer &&
        member.status == MembershipStatus.active,
  );

  bool get currentUserIsActiveMember => members.any(
    (member) =>
        member.isCurrentUser && member.status == MembershipStatus.active,
  );

  String get organizerName {
    for (final member in members) {
      if (member.role == MemberRole.organizer) {
        return member.name;
      }
    }
    return 'Организатор';
  }

  /// Обновляет группу только если новое название и срок допустимы.
  /// Возвращает текст ошибки и ничего не меняет, если сохранить нельзя.
  String? updateDetails({
    required String name,
    required DateTime startsAt,
    required DateTime? endsAt,
    required List<GroupMember> members,
  }) {
    if (isFinished) {
      return 'Завершённую группу нельзя изменить.';
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return 'Введите название группы';
    }
    final issue = validateGroupSchedule(
      originalStartsAt: this.startsAt,
      nextStartsAt: startsAt,
      originalEndsAt: this.endsAt,
      nextEndsAt: endsAt,
      upcoming: isUpcoming,
    );
    if (issue != null) {
      return issue;
    }
    this.name = trimmed;
    this.startsAt = startsAt;
    this.endsAt = endsAt;
    this.members
      ..clear()
      ..addAll(members);
    _dropLocationsOfMissingMembers();
    return null;
  }

  /// Записывает название и срок, уже подтверждённые сервером.
  /// Состав и приглашения не меняет.
  void applyConfirmedDetails({
    required String name,
    required DateTime startsAt,
    required DateTime? endsAt,
  }) {
    this.name = name;
    this.startsAt = startsAt;
    this.endsAt = endsAt;
  }

  /// Позиция участника или null, если её ещё нет.
  GroupMemberLocation? memberLocation(String memberId) {
    for (final location in _memberLocations) {
      if (location.memberId == memberId) {
        return location;
      }
    }
    return null;
  }

  /// Заменяет позицию участника. Участник должен уже состоять в группе.
  void updateMemberLocation(GroupMemberLocation location) {
    if (!members.any((member) => member.id == location.memberId)) {
      throw ArgumentError.value(
        location.memberId,
        'location',
        'Позиция относится к участнику, которого нет в группе',
      );
    }
    _memberLocations.removeWhere((item) => item.memberId == location.memberId);
    _memberLocations.add(location);
  }

  void _dropLocationsOfMissingMembers() {
    final memberIds = members.map((member) => member.id).toSet();
    _memberLocations.removeWhere(
      (location) => !memberIds.contains(location.memberId),
    );
  }

  int get activeMemberCount => members
      .where((member) => member.status == MembershipStatus.active)
      .length;

  int get invitedCount => members
      .where((member) => member.status == MembershipStatus.invited)
      .length;

  bool get isIndefinite => endsAt == null;

  bool get isUpcoming =>
      endedAt == null && !endedByOrganizer && DateTime.now().isBefore(startsAt);

  bool get isActive {
    final endsAt = this.endsAt;
    return endedAt == null &&
        !endedByOrganizer &&
        !DateTime.now().isBefore(startsAt) &&
        (endsAt == null || DateTime.now().isBefore(endsAt));
  }

  bool get isFinished {
    final endsAt = this.endsAt;
    return endedAt != null ||
        endedByOrganizer ||
        (endsAt != null && !DateTime.now().isBefore(endsAt));
  }

  /// Карта и передача геопозиции доступны только у уже начавшейся группы.
  bool get canUseMap => isActive;

  bool get wasCancelledBeforeStart {
    final endedAt = this.endedAt;
    return endedByOrganizer && endedAt != null && endedAt.isBefore(startsAt);
  }

  GroupScheduleStatus get scheduleStatus {
    if (isUpcoming) {
      return GroupScheduleStatus.upcoming;
    }
    if (isActive) {
      return GroupScheduleStatus.active;
    }
    if (wasCancelledBeforeStart) {
      return GroupScheduleStatus.cancelled;
    }
    if (endedByOrganizer) {
      return GroupScheduleStatus.finished;
    }
    return GroupScheduleStatus.expired;
  }

  String get statusBadge {
    return switch (scheduleStatus) {
      GroupScheduleStatus.upcoming => 'Запланирована',
      GroupScheduleStatus.active => 'Активна',
      GroupScheduleStatus.finished => 'Завершена',
      GroupScheduleStatus.cancelled => 'Отменена',
      GroupScheduleStatus.expired => 'Истекла',
    };
  }

  String get scheduleSummary {
    if (isUpcoming) {
      return 'Начнётся ${formatGroupDateTime(startsAt)}';
    }
    if (isActive) {
      final activeUntil = endsAt;
      if (activeUntil == null) {
        return 'Без срока окончания';
      }
      return 'До ${formatGroupDateTime(activeUntil)}';
    }
    if (wasCancelledBeforeStart) {
      return 'Была запланирована на ${formatGroupDateTime(startsAt)}';
    }
    if (endedByOrganizer) {
      return 'Завершена организатором';
    }
    final finishedAt = endsAt;
    if (finishedAt != null) {
      return 'Истекла ${formatGroupDateTime(finishedAt)}';
    }
    return 'Завершена организатором';
  }

  String get activeUntilLabel => scheduleSummary;

  /// Текст приглашения для экрана, буфера и системного Share.
  String inviteMessage(String link) {
    final endsAt = this.endsAt;
    final ending = endsAt == null
        ? groupScheduleOpenEnded
        : formatGroupSchedulePoint(endsAt);
    return 'Присоединяйтесь к группе «$name» в Qunora:\n'
        'Начало: ${formatGroupSchedulePoint(startsAt)}\n'
        'Окончание: $ending\n'
        '$link';
  }
}

/// Ближайший будущий старт или конец среди [groups]. null, если переходов нет.
DateTime? nextGroupStatusChange(Iterable<GeoGroup> groups, DateTime now) {
  DateTime? nearest;
  for (final group in groups) {
    final moments = <DateTime>[
      group.startsAt,
      if (group.endsAt != null) group.endsAt!,
    ];
    for (final moment in moments) {
      if (!moment.isAfter(now)) {
        continue;
      }
      if (nearest == null || moment.isBefore(nearest)) {
        nearest = moment;
      }
    }
  }
  return nearest;
}

enum GroupPeriod {
  week,
  month,
  year;

  Duration get duration => switch (this) {
    GroupPeriod.week => const Duration(days: 7),
    GroupPeriod.month => const Duration(days: 30),
    GroupPeriod.year => const Duration(days: 365),
  };
}

enum InvitationAcceptResult {
  joined,
  notPending,
  missingGroup,
  groupEnded,
  alreadyMember,
}

class GroupsStore with ChangeNotifier {
  GroupsStore._();

  static final GroupsStore instance = GroupsStore._();

  final List<GeoGroup> groups = <GeoGroup>[];
  final List<GroupInvitation> invitations = <GroupInvitation>[];
  int _sequence = 0;
  int _loadGeneration = 0;
  int _reloadTicketSeq = 0;
  final Map<String, int> _reloadTicketByGroupId = <String, int>{};
  bool _groupsLoaded = false;

  bool get groupsLoaded => _groupsLoaded;

  /// Число незавершённых reload-токенов. Только для тестов.
  @visibleForTesting
  int get debugReloadTicketCount => _reloadTicketByGroupId.length;

  /// Номер загрузки. Результат применяют, только если номер не сменился.
  int beginLoad() {
    _loadGeneration += 1;
    return _loadGeneration;
  }

  bool isCurrentLoad(int generation) => generation == _loadGeneration;

  /// Сбрасывает группы предыдущей сессии. Демо-выбор не трогает.
  void clear() {
    _loadGeneration += 1;
    _reloadTicketByGroupId.clear();
    groups.clear();
    invitations.clear();
    loadedAccountUserId = null;
    _groupsLoaded = false;
    notifyListeners();
  }

  void noteGroupsLoaded() {
    _groupsLoaded = true;
  }

  String nextId(String prefix) {
    _sequence += 1;
    return '$prefix-$_sequence';
  }

  void addGroup(GeoGroup group) {
    groups.insert(0, group);
  }

  /// Заменяет список групп. Приглашения не меняются.
  ///
  /// Слушатели узнают о публикации сразу, без паузы приложения.
  void replaceGroups(List<GeoGroup> next) {
    _reloadTicketByGroupId.clear();
    groups
      ..clear()
      ..addAll(next);
    notifyListeners();
  }

  GeoGroup? groupById(String id) {
    for (final group in groups) {
      if (group.id == id) {
        return group;
      }
    }
    return null;
  }

  List<GeoGroup> get myGroups =>
      groups.where((group) => group.currentUserIsActiveMember).toList();

  /// Завершает активную группу или отменяет запланированную.
  /// Участник без роли организатора сделать этого не может.
  bool endGroup(GeoGroup group) {
    if (group.isFinished || !group.currentUserIsActiveOrganizer) {
      return false;
    }
    group.endedByOrganizer = true;
    group.endedAt = DateTime.now();
    return true;
  }

  /// Снимает локальную отметку завершения, поставленную оптимистичным [endGroup].
  void restoreGroup(GeoGroup group) {
    group.endedByOrganizer = false;
    group.endedAt = null;
    notifyListeners();
  }

  /// Перечитывает одну группу и её членства и записывает их в уже лежащую модель.
  ///
  /// Если группы нет в store **в начале** запроса — сразу
  /// [GroupRequestException] «Группа не найдена», сеть не вызывается.
  /// Устаревший ответ (смена сессии/поколения/токена/экземпляра) отбрасывается
  /// без [notifyListeners]; ошибка загрузки устаревшего запроса глотается.
  /// Пустой актуальный `groupRows` — throw «Группа не найдена» для текущего запроса.
  /// Свой ticket снимается в `finally` при любом исходе (в т.ч. исключение из
  /// [_applyServerGroup]); ticket другого запроса не трогается.
  ///
  /// [_applyServerGroup] может успеть изменить имя/даты до ошибки или раннего
  /// return по пустым memberships — атомарности нет.
  Future<void> reloadGroup(String groupId) async {
    final target = groupById(groupId);
    if (target == null) {
      throw const GroupRequestException('Группа не найдена');
    }
    final generation = _loadGeneration;
    final epoch = sessionEpoch.value;
    final sessionUser = sessionUserId;
    final ticket = ++_reloadTicketSeq;
    _reloadTicketByGroupId[groupId] = ticket;

    try {
      final data = await fetchGroupReload(groupId);

      if (!_reloadRequestCurrent(
        groupId: groupId,
        target: target,
        generation: generation,
        epoch: epoch,
        sessionUser: sessionUser,
        ticket: ticket,
      )) {
        return;
      }

      final row = _firstRow(data.groupRows);
      if (row == null) {
        throw const GroupRequestException('Группа не найдена');
      }
      _applyServerGroup(target, row, data.membershipRows);
      notifyListeners();
    } catch (_) {
      if (!_reloadRequestCurrent(
        groupId: groupId,
        target: target,
        generation: generation,
        epoch: epoch,
        sessionUser: sessionUser,
        ticket: ticket,
      )) {
        return;
      }
      rethrow;
    } finally {
      _releaseReloadTicket(groupId, ticket);
    }
  }

  bool _reloadRequestCurrent({
    required String groupId,
    required GeoGroup target,
    required int generation,
    required int epoch,
    required String? sessionUser,
    required int ticket,
  }) {
    return isCurrentLoad(generation) &&
        sessionEpoch.value == epoch &&
        sessionUserId == sessionUser &&
        _reloadTicketByGroupId[groupId] == ticket &&
        identical(groupById(groupId), target);
  }

  /// Снимает токен, только если он всё ещё принадлежит этому запросу.
  void _releaseReloadTicket(String groupId, int ticket) {
    if (_reloadTicketByGroupId[groupId] == ticket) {
      _reloadTicketByGroupId.remove(groupId);
    }
  }

  bool _supabaseIsInitialized() {
    try {
      return Supabase.instance.isInitialized;
    } catch (_) {
      return false;
    }
  }

  /// Сначала завершает группу локально, затем вызывает public.end_group.
  /// При ошибке RPC локальная отметка снимается и ошибка пробрасывается.
  Future<bool> endGroupAsync(String groupId) async {
    final group = groupById(groupId);
    if (group == null || !endGroup(group)) {
      return false;
    }
    notifyListeners();
    if (_useLocalGroupRepository || !_supabaseIsInitialized()) {
      return true;
    }
    try {
      await Supabase.instance.client.rpc(
        'end_group',
        params: {'p_group_id': groupId},
      );
    } catch (error, stackTrace) {
      _logGroupRpc(error, stackTrace);
      restoreGroup(group);
      throw GroupRequestException(_groupRpcMessage(error));
    }
    try {
      await reloadGroup(groupId);
    } catch (error, stackTrace) {
      _logGroupRpc(error, stackTrace);
      if (error is GroupRequestException) {
        rethrow;
      }
      throw GroupRequestException(_groupRpcMessage(error));
    }
    return true;
  }

  /// Сначала помечает текущего участника вышедшим, затем вызывает public.leave_group.
  /// При ошибке RPC прежний статус возвращается и ошибка пробрасывается.
  Future<bool> leaveGroupAsync(String groupId) async {
    final group = groupById(groupId);
    if (group == null) {
      return false;
    }
    GroupMember? member;
    for (final candidate in group.members) {
      if (candidate.isCurrentUser) {
        member = candidate;
        break;
      }
    }
    if (member == null) {
      return false;
    }
    final previous = member.status;
    member.status = MembershipStatus.left;
    notifyListeners();
    if (_useLocalGroupRepository || !_supabaseIsInitialized()) {
      return true;
    }
    try {
      await SupabaseGroupRepository().leaveGroup(groupId);
    } on GroupRequestException {
      member.status = previous;
      notifyListeners();
      rethrow;
    } catch (error, stackTrace) {
      _logLeaveGroupFailure(error, stackTrace);
      member.status = previous;
      notifyListeners();
      throw GroupRequestException(_leaveFailureMessage(error));
    }
    try {
      await reloadGroup(groupId);
    } catch (error, stackTrace) {
      _logLeaveGroupFailure(error, stackTrace);
      if (error is GroupRequestException) {
        rethrow;
      }
      throw GroupRequestException(_leaveFailureMessage(error));
    }
    return true;
  }

  /// Ожидающие приглашения пользователя в запланированные и активные группы.
  int pendingInvitationCountFor(String userId) {
    var count = 0;
    for (final invitation in invitations) {
      if (invitation.inviteeId != userId ||
          invitation.status != InvitationStatus.pending) {
        continue;
      }
      final group = groupById(invitation.groupId);
      if (group != null && !group.isFinished) {
        count += 1;
      }
    }
    return count;
  }

  List<GroupInvitation> get incomingPending {
    final result = invitations
        .where(
          (invitation) =>
              invitation.inviteeId == sessionUserId &&
              invitation.status == InvitationStatus.pending,
        )
        .toList();
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return result;
  }

  bool hasPendingInvitation(String groupId, String inviteeId) {
    return invitations.any(
      (invitation) =>
          invitation.groupId == groupId &&
          invitation.inviteeId == inviteeId &&
          invitation.status == InvitationStatus.pending,
    );
  }

  bool _hasInvitation({
    required String groupId,
    required String inviteeId,
    required InvitationStatus status,
  }) {
    return invitations.any(
      (invitation) =>
          invitation.groupId == groupId &&
          invitation.inviteeId == inviteeId &&
          invitation.status == status,
    );
  }

  /// Проверяет QR payload и не меняет участников или приглашения.
  QrInviteInspection inspectQrInvitation(String rawPayload) {
    final payload = rawPayload.trim();
    if (payload.isEmpty) {
      return const QrInviteInspection(QrInviteClaimResult.empty);
    }
    final parsed = parseGroupInvitePayload(payload);
    if (parsed == null) {
      return const QrInviteInspection(QrInviteClaimResult.unrecognized);
    }
    GeoGroup? group;
    for (final candidate in groups) {
      if (candidate.qrInviteToken == parsed.inviteToken) {
        group = candidate;
        break;
      }
    }
    if (group == null) {
      return const QrInviteInspection(QrInviteClaimResult.unavailable);
    }
    if (group.qrInviteToken != parsed.inviteToken) {
      return QrInviteInspection(QrInviteClaimResult.invalidToken, group);
    }
    if (group.isFinished) {
      return QrInviteInspection(QrInviteClaimResult.inactive, group);
    }

    final userId = sessionUserId;
    if (userId == null) {
      return const QrInviteInspection(QrInviteClaimResult.unavailable);
    }
    final isOrganizer = group.members.any(
      (member) => member.id == userId && member.role == MemberRole.organizer,
    );
    if (isOrganizer) {
      return QrInviteInspection(QrInviteClaimResult.organizer, group);
    }
    if (group.currentUserIsActiveMember ||
        _hasInvitation(
          groupId: group.id,
          inviteeId: userId,
          status: InvitationStatus.accepted,
        )) {
      return QrInviteInspection(QrInviteClaimResult.alreadyMember, group);
    }
    if (hasPendingInvitation(group.id, userId)) {
      return QrInviteInspection(QrInviteClaimResult.alreadyPending, group);
    }
    return QrInviteInspection(QrInviteClaimResult.added, group);
  }

  /// Разбирает QR payload и создаёт обычное pending-приглашение текущему пользователю.
  /// Сканер камеры позже может передать сюда распознанную строку.
  QrInviteClaimResult claimQrInvitation(String rawPayload) {
    final inspection = inspectQrInvitation(rawPayload);
    if (inspection.result != QrInviteClaimResult.added) {
      return inspection.result;
    }
    final group = inspection.group!;
    final userId = sessionUserId;
    if (userId == null) {
      return QrInviteClaimResult.unavailable;
    }
    if (!group.members.any((member) => member.id == userId)) {
      group.members.add(
        GroupMember(
          id: userId,
          name: 'Вы',
          role: MemberRole.participant,
          status: MembershipStatus.invited,
        ),
      );
    }
    invitations.add(
      GroupInvitation(
        id: nextId('invitation'),
        groupId: group.id,
        inviterName: group.organizerName,
        inviteeId: userId,
        inviteeName: 'Вы',
        source: InvitationSource.qrCode,
        status: InvitationStatus.pending,
        createdAt: DateTime.now(),
        expiresAt: group.endsAt,
      ),
    );
    return QrInviteClaimResult.added;
  }

  /// Вступает по уже проверенному QR после подтверждения имени и аватара.
  InvitationAcceptResult joinFromQrPayload(
    String rawPayload, {
    required String displayName,
    required String avatarId,
  }) {
    if (displayName.trim().isEmpty) {
      return InvitationAcceptResult.notPending;
    }
    final inspection = inspectQrInvitation(rawPayload);
    if (inspection.result == QrInviteClaimResult.added) {
      final claimed = claimQrInvitation(rawPayload);
      if (claimed != QrInviteClaimResult.added &&
          claimed != QrInviteClaimResult.alreadyPending) {
        return _acceptResultForQr(claimed);
      }
    } else if (inspection.result != QrInviteClaimResult.alreadyPending) {
      return _acceptResultForQr(inspection.result);
    }

    final group = inspection.group;
    if (group == null) {
      return InvitationAcceptResult.missingGroup;
    }
    GroupInvitation? invitation;
    for (final candidate in invitations) {
      if (candidate.groupId == group.id &&
          candidate.inviteeId == sessionUserId &&
          candidate.status == InvitationStatus.pending) {
        invitation = candidate;
        break;
      }
    }
    if (invitation == null) {
      return InvitationAcceptResult.notPending;
    }
    return acceptInvitation(
      invitation,
      displayName: displayName,
      avatarId: avatarId,
    );
  }

  InvitationAcceptResult _acceptResultForQr(QrInviteClaimResult result) {
    return switch (result) {
      QrInviteClaimResult.alreadyMember => InvitationAcceptResult.alreadyMember,
      QrInviteClaimResult.inactive => InvitationAcceptResult.groupEnded,
      QrInviteClaimResult.unavailable => InvitationAcceptResult.missingGroup,
      _ => InvitationAcceptResult.notPending,
    };
  }

  /// Создаёт pending-приглашения для приглашённых и отзывает снятые.
  void syncInvitations(GeoGroup group) {
    final invitedMembers = group.members
        .where((member) => member.status == MembershipStatus.invited)
        .toList();
    final invitedIds = invitedMembers.map((member) => member.id).toSet();

    for (final invitation in invitations) {
      if (invitation.groupId != group.id ||
          invitation.status != InvitationStatus.pending) {
        continue;
      }
      if (!invitedIds.contains(invitation.inviteeId)) {
        invitation.status = InvitationStatus.revoked;
      }
    }
    if (group.isFinished) {
      return;
    }

    for (final member in invitedMembers) {
      if (hasPendingInvitation(group.id, member.id)) {
        continue;
      }
      invitations.add(
        GroupInvitation(
          id: nextId('invitation'),
          groupId: group.id,
          inviterName: group.organizerName,
          inviteeId: member.id,
          inviteeName: member.name,
          source: InvitationSource.demoList,
          status: InvitationStatus.pending,
          createdAt: DateTime.now(),
          expiresAt: group.endsAt,
        ),
      );
    }
  }

  InvitationAcceptResult acceptInvitation(
    GroupInvitation invitation, {
    String? displayName,
    String? avatarId,
  }) {
    if (displayName != null && displayName.trim().isEmpty) {
      return InvitationAcceptResult.notPending;
    }
    if (invitation.status != InvitationStatus.pending) {
      return InvitationAcceptResult.notPending;
    }
    final group = groupById(invitation.groupId);
    if (group == null) {
      return InvitationAcceptResult.missingGroup;
    }
    if (group.isFinished) {
      return InvitationAcceptResult.groupEnded;
    }
    GroupMember? member;
    for (final candidate in group.members) {
      if (candidate.id == invitation.inviteeId) {
        member = candidate;
        break;
      }
    }
    if (member != null && member.status == MembershipStatus.active) {
      return InvitationAcceptResult.alreadyMember;
    }

    final resolvedName = displayName == null
        ? invitation.inviteeName
        : displayName.trim();
    final resolvedAvatar = avatarId == null || avatarId.isEmpty
        ? defaultAvatarId
        : avatarId;
    invitation.status = InvitationStatus.accepted;
    final role = invitation.inviteeId == group.createdByUserId
        ? MemberRole.organizer
        : MemberRole.participant;
    final joinedMember = GroupMember(
      id: invitation.inviteeId,
      name: resolvedName,
      avatarId: resolvedAvatar,
      role: role,
      status: MembershipStatus.active,
      distanceMeters: member?.distanceMeters,
    );
    if (member == null) {
      group.members.add(joinedMember);
    } else if (member.status == MembershipStatus.invited) {
      final index = group.members.indexOf(member);
      group.members[index] = joinedMember;
    }
    _readRosterAfterJoin(group.id);
    return InvitationAcceptResult.joined;
  }

  /// Локальная строка нужна сразу. Если сервер доступен, состав заменяется
  /// строками memberships, включая роль организатора.
  void _readRosterAfterJoin(String groupId) {
    if (_useLocalGroupRepository || !_supabaseIsInitialized()) {
      return;
    }
    Future<void>(() async {
      try {
        await reloadGroup(groupId);
      } catch (_) {}
    });
  }

  void declineInvitation(GroupInvitation invitation) {
    if (invitation.status != InvitationStatus.pending) {
      return;
    }
    invitation.status = InvitationStatus.declined;
    final group = groupById(invitation.groupId);
    group?.members.removeWhere(
      (member) =>
          member.id == invitation.inviteeId &&
          member.status == MembershipStatus.invited,
    );
    group?._dropLocationsOfMissingMembers();
  }

  List<GeoGroup> createdGroups(GroupPeriod period) {
    final from = DateTime.now().subtract(period.duration);
    final result = groups
        .where(
          (group) =>
              group.createdByCurrentUser && !group.createdAt.isBefore(from),
        )
        .toList();
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return result;
  }
}

/// null — срок можно сохранить. Иначе текст, который нужно показать пользователю.
String? validateEndsAtUpdate({
  required DateTime? originalEndsAt,
  required DateTime? nextEndsAt,
  DateTime? now,
}) {
  final current = now ?? DateTime.now();
  if (originalEndsAt == null) {
    if (nextEndsAt == null) {
      return null;
    }
    if (!nextEndsAt.isAfter(current)) {
      return 'Нельзя выбрать дату и время в прошлом';
    }
    return null;
  }
  if (nextEndsAt == null) {
    return 'Нельзя сделать срочную группу бессрочной.';
  }
  if (nextEndsAt.isAfter(originalEndsAt)) {
    return 'Нельзя продлить срок группы: это потребует нового согласия участников.';
  }
  if (!nextEndsAt.isAfter(current)) {
    return 'Нельзя выбрать дату и время в прошлом';
  }
  return null;
}

/// null — расписание можно сохранить. Иначе текст, который нужно показать пользователю.
String? validateGroupSchedule({
  required DateTime originalStartsAt,
  required DateTime nextStartsAt,
  required DateTime? originalEndsAt,
  required DateTime? nextEndsAt,
  required bool upcoming,
  DateTime? now,
}) {
  final current = now ?? DateTime.now();
  if (upcoming) {
    if (!nextStartsAt.isAfter(current)) {
      return 'Начало группы должно быть в будущем';
    }
  } else if (nextStartsAt != originalStartsAt) {
    return 'Время начала активной группы нельзя изменить.';
  }
  if (nextEndsAt != null && !nextEndsAt.isAfter(nextStartsAt)) {
    return 'Окончание должно быть позже начала';
  }
  if (upcoming) {
    if (nextEndsAt != null && !nextEndsAt.isAfter(current)) {
      return 'Нельзя выбрать дату и время в прошлом';
    }
    return null;
  }
  return validateEndsAtUpdate(
    originalEndsAt: originalEndsAt,
    nextEndsAt: nextEndsAt,
    now: current,
  );
}

int compareActiveGroups(GeoGroup a, GeoGroup b) {
  final aEnd = a.endsAt;
  final bEnd = b.endsAt;
  if (aEnd == null && bEnd == null) {
    return a.startsAt.compareTo(b.startsAt);
  }
  if (aEnd == null) {
    return 1;
  }
  if (bEnd == null) {
    return -1;
  }
  return aEnd.compareTo(bEnd);
}

int compareUpcomingGroups(GeoGroup a, GeoGroup b) =>
    a.startsAt.compareTo(b.startsAt);

int compareFinishedGroups(GeoGroup a, GeoGroup b) =>
    _finishedSortKey(b).compareTo(_finishedSortKey(a));

DateTime _finishedSortKey(GeoGroup group) =>
    group.endedAt ?? group.endsAt ?? group.startsAt;

/// Универсальная ссылка приглашения. groupId в адрес не входит.
String groupInviteUrl(String token) {
  return Uri(
    scheme: 'https',
    host: 'qunora.pro',
    pathSegments: ['invite', token],
  ).toString();
}

String buildGroupInviteLink(GeoGroup group) {
  return groupInviteUrl(group.qrInviteToken);
}

/// @deprecated Используйте buildGroupInviteLink.
String buildGroupInvitePayload(GeoGroup group) {
  return buildGroupInviteLink(group);
}

class GroupInvitePayload {
  const GroupInvitePayload({required this.inviteToken});

  final String inviteToken;
}

enum QrInviteClaimResult {
  added,
  empty,
  unrecognized,
  unavailable,
  invalidToken,
  inactive,
  organizer,
  alreadyMember,
  alreadyPending,
}

class QrInviteInspection {
  const QrInviteInspection(this.result, [this.group]);

  final QrInviteClaimResult result;
  final GeoGroup? group;
}

String messageForQrInviteClaim(QrInviteClaimResult result) {
  return switch (result) {
    QrInviteClaimResult.added => 'Приглашение добавлено в список.',
    QrInviteClaimResult.empty => 'Вставьте данные приглашения',
    QrInviteClaimResult.unrecognized => 'Не удалось распознать приглашение',
    QrInviteClaimResult.unavailable =>
      'Приглашение недоступно на этом устройстве',
    QrInviteClaimResult.invalidToken => 'Приглашение недействительно',
    QrInviteClaimResult.inactive => 'Срок действия приглашения завершён',
    QrInviteClaimResult.organizer => 'Организатор уже участвует в этой группе',
    QrInviteClaimResult.alreadyMember => 'Вы уже участвуете в этой группе',
    QrInviteClaimResult.alreadyPending => 'Это приглашение уже есть в списке',
  };
}

/// Разбирает универсальную ссылку приглашения qunora.pro/invite.
GroupInvitePayload? parseGroupInvitePayload(String rawPayload) {
  final uri = Uri.tryParse(rawPayload.trim());
  if (uri == null || uri.scheme != 'https' || uri.host != 'qunora.pro') {
    return null;
  }
  if (uri.hasQuery || uri.fragment.isNotEmpty) {
    return null;
  }
  if (uri.pathSegments.length != 2 || uri.pathSegments.first != 'invite') {
    return null;
  }
  final token = uri.pathSegments[1];
  if (token.isEmpty) {
    return null;
  }
  return GroupInvitePayload(inviteToken: token);
}

String memberInitials(String name) {
  final parts = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) {
    return '';
  }
  if (parts.length == 1) {
    return parts.first.substring(0, 1).toUpperCase();
  }
  return '${parts.first.substring(0, 1)}${parts.last.substring(0, 1)}'
      .toUpperCase();
}

String formatGroupDateTime(DateTime value) {
  final local = value.toLocal();
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '${local.day} ${_months[local.month - 1]}, $hour:$minute';
}

/// Компактная точка расписания в местном времени: «25 нояб. 2026, 18:30».
String formatGroupSchedulePoint(DateTime value) {
  final local = value.toLocal();
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '${local.day} ${_shortMonths[local.month - 1]} ${local.year}, $hour:$minute';
}

/// Подпись окончания, когда у группы нет [GeoGroup.endsAt].
const groupScheduleOpenEnded = 'Без срока окончания';

String formatGroupDate(DateTime value) {
  final local = value.toLocal();
  return '${local.day} ${_months[local.month - 1]}';
}

String formatGroupTime(TimeOfDay time) {
  final hour = time.hour.toString().padLeft(2, '0');
  final minute = time.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

const _shortMonths = <String>[
  'янв.',
  'февр.',
  'мар.',
  'апр.',
  'мая',
  'июн.',
  'июл.',
  'авг.',
  'сент.',
  'окт.',
  'нояб.',
  'дек.',
];

const _months = <String>[
  'января',
  'февраля',
  'марта',
  'апреля',
  'мая',
  'июня',
  'июля',
  'августа',
  'сентября',
  'октября',
  'ноября',
  'декабря',
];

List<GroupMemberLocation> _memberLocationsFor(
  List<GroupMember> members,
  List<GroupMemberLocation> locations,
) {
  final memberIds = members.map((member) => member.id).toSet();
  final seen = <String>{};
  final copy = <GroupMemberLocation>[];
  for (final location in locations) {
    if (!memberIds.contains(location.memberId)) {
      throw ArgumentError.value(
        location.memberId,
        'memberLocations',
        'Позиция относится к участнику, которого нет в группе',
      );
    }
    if (!seen.add(location.memberId)) {
      throw ArgumentError.value(
        location.memberId,
        'memberLocations',
        'У участника может быть только одна позиция',
      );
    }
    copy.add(location);
  }
  return copy;
}

List<Map<String, dynamic>> _asRowMaps(Object? rows) {
  if (rows is! List) {
    return const [];
  }
  return [
    for (final row in rows)
      if (row is Map) Map<String, dynamic>.from(row),
  ];
}

Map<String, dynamic>? _firstRow(List<Map<String, dynamic>> rows) {
  if (rows.isEmpty) {
    return null;
  }
  return rows.first;
}

/// Пишет поля группы и состав in-place. Не атомарно: имя и даты могут
/// обновиться до обработки memberships; при пустых memberships members
/// не меняются, а расписание уже записано.
void _applyServerGroup(
  GeoGroup group,
  Map<String, dynamic> row,
  List<Map<String, dynamic>> memberships,
) {
  final name = row['name'];
  if (name is String && name.trim().isNotEmpty) {
    group.name = name.trim();
  }
  final startsAt = _serverDateTime(row['starts_at']);
  if (startsAt != null) {
    group.startsAt = startsAt;
  }
  group.endsAt = _serverDateTime(row['ends_at']);
  group.endedAt = _serverDateTime(row['ended_at']);
  group.endedByOrganizer = group.endedAt != null;
  if (memberships.isEmpty) {
    return;
  }
  final nextMembers = <GroupMember>[];
  for (final membership in memberships) {
    final id = membership['user_id'];
    if (id is! String || id.isEmpty) {
      continue;
    }
    GroupMember? previous;
    for (final member in group.members) {
      if (member.id == id) {
        previous = member;
        break;
      }
    }
    final displayName = membership['display_name'];
    final avatarId = membership['avatar_id'];
    nextMembers.add(
      GroupMember(
        id: id,
        name: displayName is String && displayName.trim().isNotEmpty
            ? displayName.trim()
            : previous?.name ?? 'Участник',
        avatarId: avatarId is String && avatarId.trim().isNotEmpty
            ? avatarId.trim()
            : previous?.avatarId ?? '',
        role: membership['role'] == 'organizer'
            ? MemberRole.organizer
            : MemberRole.participant,
        status: _serverMembershipStatus(membership['status']),
        distanceMeters: previous?.distanceMeters,
      ),
    );
  }
  if (nextMembers.isEmpty) {
    return;
  }
  group.members
    ..clear()
    ..addAll(nextMembers);
  group._dropLocationsOfMissingMembers();
}

MembershipStatus _serverMembershipStatus(Object? value) {
  return switch (value) {
    'invited' => MembershipStatus.invited,
    'left' => MembershipStatus.left,
    'removed' || 'removed_by_organizer' => MembershipStatus.removedByOrganizer,
    _ => MembershipStatus.active,
  };
}

DateTime? _serverDateTime(Object? value) {
  if (value is DateTime) {
    return value;
  }
  if (value is String && value.isNotEmpty) {
    return DateTime.tryParse(value);
  }
  return null;
}

void _logGroupRpc(Object error, StackTrace stackTrace) {
  if (!kDebugMode) {
    return;
  }
  if (error is PostgrestException) {
    debugPrint('end_group failed: code=${error.code} message=${error.message}');
    return;
  }
  debugPrint('end_group failed: ${error.runtimeType}: $error');
  debugPrintStack(stackTrace: stackTrace);
}

String _groupRpcMessage(Object error) {
  if (error is PostgrestException && error.message.trim().isNotEmpty) {
    return error.message.trim();
  }
  return 'Не удалось завершить группу. Попробуйте ещё раз.';
}

void _logLeaveGroupFailure(Object error, StackTrace stackTrace) {
  if (!kDebugMode) {
    return;
  }
  if (error is PostgrestException) {
    debugPrint(
      'leave_group failed: code=${error.code} message=${error.message}',
    );
    return;
  }
  if (error is AuthException) {
    debugPrint(
      'leave_group failed: code=${error.code} message=${error.message}',
    );
    return;
  }
  debugPrint('leave_group failed: ${error.runtimeType}: $error');
  debugPrintStack(stackTrace: stackTrace);
}

String _leaveFailureMessage(Object error) {
  if (error is PostgrestException) {
    return error.message;
  }
  if (error is AuthException) {
    return error.message;
  }
  return error.toString();
}
