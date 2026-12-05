import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:geo_groups/foreground_location_sharing.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/supabase_bootstrap.dart';

/// Чтение групп текущего пользователя и создание через выбранный источник.
abstract class GroupReadRepository {
  Future<List<GeoGroup>> loadMyGroups();

  /// Возвращает серверный uuid. Локальный id не подставляет.
  Future<String> createGroup({
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
    String? displayName,
    String? avatarId,
  });

  /// Подтверждённые сервером название, начало и срок. Память не меняет.
  Future<GroupDetailsUpdate> updateGroupDetails({
    required String groupId,
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
  });
}

/// Название и срок, которые сервер согласился записать.
class GroupDetailsUpdate {
  const GroupDetailsUpdate({
    required this.name,
    required this.startsAt,
    required this.endsAt,
  });

  final String name;
  final DateTime startsAt;
  final DateTime? endsAt;
}

/// Какой источник групп использовать.
enum GroupRepositoryKind { local, supabase }

/// Явный флаг сборки. По умолчанию включена настоящая реализация.
const useLocalGroupRepository = bool.fromEnvironment(
  'USE_LOCAL_GROUP_REPOSITORY',
);

GroupRepositoryKind groupRepositoryKindFor(SupabaseStartup startup) {
  // Состояние сессии и bootstrap источник не выбирают.
  if (useLocalGroupRepository) {
    return GroupRepositoryKind.local;
  }
  return switch (startup) {
    SupabaseStartup.local ||
    SupabaseStartup.failed ||
    SupabaseStartup.ready => GroupRepositoryKind.supabase,
  };
}

GroupReadRepository defaultGroupRepository() {
  return groupRepositoryFor(SupabaseStartup.local);
}

GroupReadRepository groupRepositoryFor(SupabaseStartup startup) {
  if (groupRepositoryKindFor(startup) == GroupRepositoryKind.supabase) {
    return SupabaseGroupRepository();
  }
  return LocalGroupRepository();
}

/// Записывает прочитанные группы в живое хранилище только после успешного входа.
///
/// Пустой список очищает демо-группы. В локальном режиме и при ошибке хранилище не трогается.
void publishLoadedGroups(
  SupabaseStartup startup,
  List<GeoGroup> groups, {
  String? currentUserId,
}) {
  if (startup != SupabaseStartup.ready) {
    return;
  }
  if (currentUserId != null && currentUserId.isNotEmpty) {
    loadedAccountUserId = currentUserId;
  }
  GroupsStore.instance.noteGroupsLoaded();
  GroupsStore.instance.replaceGroups(groups);
  notifySharingTargetsChanged();
}

/// Загрузка групп текущей сессии.
///
/// Смена UID очищает прежний список сразу. Ответ применяется, только если
/// номер загрузки и UID сессии всё ещё те, для которых запрос начинался.
///
/// true — список этого пользователя записан этим вызовом или более новой
/// загрузкой того же пользователя. false — результат не применён: сессии нет,
/// пользователь сменился или ответ устарел и преемника для него нет.
class AccountGroupLoader {
  AccountGroupLoader({
    required this.readUserId,
    required this.loadGroups,
    this.startup = SupabaseStartup.ready,
  });

  final String? Function() readUserId;
  final Future<List<GeoGroup>> Function() loadGroups;
  final SupabaseStartup startup;
  Future<bool>? _latestLoad;

  Future<bool> loadCurrent() {
    final userId = _sessionUserId(readUserId());
    final sameUser =
        userId != null && userId == _sessionUserId(loadedAccountUserId);
    if (!sameUser) {
      GroupsStore.instance.clear();
      notifySharingTargetsChanged();
    }
    if (userId == null) {
      return Future<bool>.value(false);
    }
    final generation = GroupsStore.instance.beginLoad();
    late final Future<bool> run;
    run = _load(generation, userId, () => run);
    _latestLoad = run;
    return run;
  }

  Future<bool> _load(
    int generation,
    String userId,
    Future<bool> Function() self,
  ) async {
    final List<GeoGroup> groups;
    try {
      groups = await loadGroups();
    } catch (_) {
      if (!GroupsStore.instance.isCurrentLoad(generation)) {
        return _appliedByNewerLoad(userId, self());
      }
      if (_sessionUserId(readUserId()) != userId) {
        await loadCurrent();
        return false;
      }
      rethrow;
    }
    if (!GroupsStore.instance.isCurrentLoad(generation)) {
      return _appliedByNewerLoad(userId, self());
    }
    if (_sessionUserId(readUserId()) != userId) {
      await loadCurrent();
      return false;
    }
    if (startup != SupabaseStartup.ready) {
      return false;
    }
    publishLoadedGroups(startup, groups, currentUserId: userId);
    return true;
  }

  /// Устаревший ответ не записывается. Если для того же пользователя уже есть
  /// более новая загрузка, результат берётся у неё.
  Future<bool> _appliedByNewerLoad(String userId, Future<bool> self) {
    if (_sessionUserId(readUserId()) != userId) {
      return Future<bool>.value(false);
    }
    final latest = _latestLoad;
    if (latest == null || identical(latest, self)) {
      return Future<bool>.value(false);
    }
    return latest;
  }

  void signOut() {
    GroupsStore.instance.clear();
    notifySharingTargetsChanged();
  }
}

String? _sessionUserId(String? userId) {
  if (userId == null || userId.isEmpty) {
    return null;
  }
  return userId;
}

/// Текущий локальный список. В рантайме не выбирается без флага сборки.
class LocalGroupRepository implements GroupReadRepository {
  @override
  Future<List<GeoGroup>> loadMyGroups() async {
    return GroupsStore.instance.myGroups;
  }

  @override
  Future<String> createGroup({
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
    String? displayName,
    String? avatarId,
  }) async {
    return GroupsStore.instance.nextId('group');
  }

  @override
  Future<GroupDetailsUpdate> updateGroupDetails({
    required String groupId,
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
  }) async {
    final group = GroupsStore.instance.groupById(groupId);
    if (group == null) {
      throw const GroupRequestException('Группа не найдена');
    }
    if (group.isFinished) {
      throw const GroupRequestException('Завершённую группу нельзя изменить.');
    }
    final issue = validateGroupSchedule(
      originalStartsAt: group.startsAt,
      nextStartsAt: startsAt,
      originalEndsAt: group.endsAt,
      nextEndsAt: endsAt,
      upcoming: group.isUpcoming,
    );
    if (issue != null) {
      throw GroupRequestException(issue);
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const GroupRequestException('Введите название группы');
    }
    return GroupDetailsUpdate(
      name: trimmed,
      startsAt: startsAt,
      endsAt: endsAt,
    );
  }
}

typedef MembershipRows = Future<List<Map<String, dynamic>>> Function(
  String userId,
);

typedef GroupRows = Future<List<Map<String, dynamic>>> Function(
  List<String> groupIds,
);

/// Видимые текущей сессии членства нескольких групп одним запросом.
typedef GroupMembershipRows = Future<List<Map<String, dynamic>>> Function(
  List<String> groupIds,
);

typedef CreateGroupCall = Future<Object?> Function({
  required String name,
  required DateTime startsAt,
  DateTime? endsAt,
  String? displayName,
  String? avatarId,
});

typedef UpdateGroupDetailsCall = Future<Object?> Function({
  required String groupId,
  required String name,
  required DateTime startsAt,
  DateTime? endsAt,
});

/// Группы пользователя: сначала его строки memberships, затем связанные groups.
class SupabaseGroupRepository implements GroupReadRepository {
  SupabaseGroupRepository({
    this.userId,
    MembershipRows? memberships,
    GroupRows? groups,
    GroupMembershipRows? groupMemberships,
    CreateGroupCall? createGroupCall,
    UpdateGroupDetailsCall? updateGroupDetailsCall,
  }) : _memberships = memberships ?? _membershipsFromSupabase,
       _groups = groups ?? _groupsFromSupabase,
       _groupMemberships = groupMemberships ?? _groupMembershipsFromSupabase,
       _createGroupCall = createGroupCall ?? _createGroupFromSupabase,
       _updateGroupDetailsCall =
           updateGroupDetailsCall ?? _updateGroupDetailsFromSupabase;

  final String? userId;
  final MembershipRows _memberships;
  final GroupRows _groups;
  final GroupMembershipRows _groupMemberships;
  final CreateGroupCall _createGroupCall;
  final UpdateGroupDetailsCall _updateGroupDetailsCall;

  @override
  Future<List<GeoGroup>> loadMyGroups() async {
    final userId = this.userId ?? Supabase.instance.client.auth.currentUser?.id;
    if (userId == null || userId.isEmpty) {
      return const [];
    }
    final memberships = _activeMemberships(await _memberships(userId));
    final groupIds = <String>[];
    for (final row in memberships) {
      final groupId = row['group_id'];
      if (groupId is String &&
          groupId.isNotEmpty &&
          !groupIds.contains(groupId)) {
        groupIds.add(groupId);
      }
    }
    if (groupIds.isEmpty) {
      return const [];
    }
    final groups = await _groups(groupIds);
    // Ошибка здесь прерывает всю загрузку: неполный состав не публикуется.
    final visibleMemberships = await _groupMemberships(groupIds);
    return mapSupabaseGroups(
      currentUserId: userId,
      memberships: memberships,
      groups: groups,
      visibleMemberships: visibleMemberships,
    );
  }

  @override
  Future<String> createGroup({
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
    String? displayName,
    String? avatarId,
  }) async {
    final created = await _createGroupCall(
      name: name,
      startsAt: startsAt,
      endsAt: endsAt,
      displayName: displayName,
      avatarId: avatarId,
    );
    if (created is! String || created.isEmpty) {
      throw const PostgrestException(
        message: 'Сервер не вернул идентификатор группы',
      );
    }
    return created;
  }

  @override
  Future<GroupDetailsUpdate> updateGroupDetails({
    required String groupId,
    required String name,
    required DateTime startsAt,
    DateTime? endsAt,
  }) async {
    final Object? response;
    try {
      response = await _updateGroupDetailsCall(
        groupId: groupId,
        name: name,
        startsAt: startsAt,
        endsAt: endsAt,
      );
    } on PostgrestException catch (error, stackTrace) {
      _logGroupDetails(error, stackTrace);
      throw GroupRequestException(error.message);
    } on AuthException catch (error, stackTrace) {
      _logGroupDetails(error, stackTrace);
      throw GroupRequestException(error.message);
    }
    final row = _leaveGroupRow(response);
    final confirmedName = row?['name'];
    final confirmedStart = _dateTime(row?['starts_at']);
    if (row == null || confirmedName is! String || confirmedStart == null) {
      throw const GroupRequestException(
        'Сервер не подтвердил изменение группы',
      );
    }
    return GroupDetailsUpdate(
      name: confirmedName,
      startsAt: confirmedStart,
      endsAt: _dateTime(row['ends_at']),
    );
  }

  /// Выход текущего пользователя через public.leave_group.
  Future<void> leaveGroup(String groupId) async {
    final Object? response;
    try {
      response = await Supabase.instance.client.rpc(
        'leave_group',
        params: {'p_group_id': groupId},
      );
    } on PostgrestException catch (error, stackTrace) {
      _logLeaveGroup(error, stackTrace);
      throw GroupRequestException(error.message);
    } on AuthException catch (error, stackTrace) {
      _logLeaveGroup(error, stackTrace);
      throw GroupRequestException(error.message);
    }
    final row = _leaveGroupRow(response);
    final outcome = row?['outcome'];
    if (row == null || outcome is! String || outcome.isEmpty) {
      throw const GroupRequestException('Сервер не подтвердил выход из группы');
    }
  }
}

Future<Object?> _updateGroupDetailsFromSupabase({
  required String groupId,
  required String name,
  required DateTime startsAt,
  DateTime? endsAt,
}) {
  return Supabase.instance.client.rpc(
    'update_group_details',
    params: {
      'p_group_id': groupId,
      'p_name': name,
      'p_starts_at': startsAt.toUtc().toIso8601String(),
      'p_ends_at': endsAt?.toUtc().toIso8601String(),
    },
  );
}

Future<Object?> _createGroupFromSupabase({
  required String name,
  required DateTime startsAt,
  DateTime? endsAt,
  String? displayName,
  String? avatarId,
}) {
  return Supabase.instance.client.rpc(
    'create_group',
    params: {
      'p_name': name,
      'p_starts_at': startsAt.toUtc().toIso8601String(),
      'p_ends_at': endsAt?.toUtc().toIso8601String(),
      'p_display_name': displayName,
      'p_avatar_id': avatarId,
    },
  );
}

Future<List<Map<String, dynamic>>> _membershipsFromSupabase(
  String userId,
) async {
  final rows = await Supabase.instance.client
      .from('memberships')
      .select('group_id,user_id,role,status,display_name,avatar_id')
      .eq('user_id', userId);
  return _rowMaps(rows);
}

Future<List<Map<String, dynamic>>> _groupMembershipsFromSupabase(
  List<String> groupIds,
) async {
  if (groupIds.isEmpty) {
    return const [];
  }
  final rows = await Supabase.instance.client
      .from('memberships')
      .select('group_id,user_id,role,status,display_name,avatar_id')
      .inFilter('group_id', groupIds);
  return _rowMaps(rows);
}

Future<List<Map<String, dynamic>>> _groupsFromSupabase(
  List<String> groupIds,
) async {
  final rows = await Supabase.instance.client
      .from('groups')
      .select(
        'id,name,creator_id,created_at,starts_at,ends_at,ended_at,ended_by_user_id',
      )
      .inFilter('id', groupIds);
  return _rowMaps(rows);
}

List<Map<String, dynamic>> _rowMaps(Object? rows) {
  if (rows is! List) {
    return const [];
  }
  return [
    for (final row in rows)
      if (row is Map) Map<String, dynamic>.from(row),
  ];
}

/// Собирает модели приложения из уже прочитанных строк. Пустой вход даёт пустой список.
///
/// [memberships] — собственные строки: по ним выбираются доступные группы.
/// [visibleMemberships] — членства этих групп, которые сессия реально увидела.
/// Без них состав строится из [memberships], как в прежних вызовах.
List<GeoGroup> mapSupabaseGroups({
  required String currentUserId,
  required List<Map<String, dynamic>> memberships,
  required List<Map<String, dynamic>> groups,
  List<Map<String, dynamic>>? visibleMemberships,
}) {
  final byId = <String, Map<String, dynamic>>{};
  for (final row in groups) {
    final id = row['id'];
    if (id is String && id.isNotEmpty) {
      byId[id] = row;
    }
  }
  final visible = visibleMemberships ?? memberships;
  final result = <GeoGroup>[];
  final seen = <String>{};
  for (final membership in _activeMemberships(memberships)) {
    final groupId = membership['group_id'];
    if (groupId is! String || !seen.add(groupId)) {
      continue;
    }
    final group = byId[groupId];
    if (group == null) {
      continue;
    }
    final mapped = _groupFromRows(
      currentUserId: currentUserId,
      group: group,
      membership: membership,
      visibleMemberships: visible,
    );
    if (mapped != null) {
      result.add(mapped);
    }
  }
  return result;
}

GeoGroup? _groupFromRows({
  required String currentUserId,
  required Map<String, dynamic> group,
  required Map<String, dynamic> membership,
  required List<Map<String, dynamic>> visibleMemberships,
}) {
  final id = group['id'];
  final name = group['name'];
  final startsAt = _dateTime(group['starts_at']);
  if (id is! String || id.isEmpty || name is! String || startsAt == null) {
    return null;
  }
  final creatorId = group['creator_id'];
  final mapped = GeoGroup(
    id: id,
    name: name,
    createdAt: _dateTime(group['created_at']) ?? startsAt,
    startsAt: startsAt,
    endsAt: _dateTime(group['ends_at']),
    createdByUserId: creatorId is String ? creatorId : null,
    members: _membersForGroup(
      groupId: id,
      currentUserId: currentUserId,
      ownMembership: membership,
      visibleMemberships: visibleMemberships,
    ),
  );
  mapped.endedAt = _dateTime(group['ended_at']);
  return mapped;
}

/// Один человек — одна запись. Активная строка важнее повторной.
List<GroupMember> _membersForGroup({
  required String groupId,
  required String currentUserId,
  required Map<String, dynamic> ownMembership,
  required List<Map<String, dynamic>> visibleMemberships,
}) {
  final byUser = <String, Map<String, dynamic>>{};
  void take(Map<String, dynamic> row) {
    final userId = row['user_id'];
    if (userId is! String || userId.isEmpty) {
      return;
    }
    final previous = byUser[userId];
    if (previous == null ||
        (row['status'] == 'active' && previous['status'] != 'active')) {
      byUser[userId] = row;
    }
  }

  for (final row in visibleMemberships) {
    if (row['group_id'] == groupId) {
      take(row);
    }
  }
  final ownId = ownMembership['user_id'];
  final resolvedOwnId = ownId is String && ownId.isNotEmpty
      ? ownId
      : currentUserId;
  if (!byUser.containsKey(resolvedOwnId)) {
    take({...ownMembership, 'user_id': resolvedOwnId, 'group_id': groupId});
  }
  final userIds = byUser.keys.toList()..sort();
  return [
    for (final userId in userIds)
      _memberFromRow(byUser[userId]!, fallbackId: userId),
  ];
}

GroupMember _memberFromRow(
  Map<String, dynamic> row, {
  required String fallbackId,
}) {
  final memberId = row['user_id'];
  final displayName = row['display_name'];
  final avatarId = row['avatar_id'];
  return GroupMember(
    id: memberId is String && memberId.isNotEmpty ? memberId : fallbackId,
    name: displayName is String && displayName.trim().isNotEmpty
        ? displayName.trim()
        : 'Участник',
    avatarId: avatarId is String && avatarId.trim().isNotEmpty
        ? avatarId.trim()
        : '',
    role: row['role'] == 'organizer'
        ? MemberRole.organizer
        : MemberRole.participant,
    status: _membershipStatus(row['status']),
  );
}

List<Map<String, dynamic>> _activeMemberships(
  List<Map<String, dynamic>> memberships,
) {
  return [
    for (final membership in memberships)
      if (membership['status'] == 'active') membership,
  ];
}

MembershipStatus _membershipStatus(Object? value) {
  return switch (value) {
    'invited' => MembershipStatus.invited,
    'left' => MembershipStatus.left,
    'removed' || 'removed_by_organizer' => MembershipStatus.removedByOrganizer,
    _ => MembershipStatus.active,
  };
}

DateTime? _dateTime(Object? value) {
  if (value is DateTime) {
    return value;
  }
  if (value is String && value.isNotEmpty) {
    return DateTime.tryParse(value);
  }
  return null;
}

Map<String, dynamic>? _leaveGroupRow(Object? response) {
  if (response is List) {
    if (response.isEmpty) {
      return null;
    }
    final first = response.first;
    if (first is Map) {
      return Map<String, dynamic>.from(first);
    }
    return null;
  }
  if (response is Map) {
    return Map<String, dynamic>.from(response);
  }
  return null;
}

void _logGroupDetails(Object error, StackTrace stackTrace) {
  if (!kDebugMode) {
    return;
  }
  if (error is PostgrestException) {
    debugPrint(
      'update_group_details failed: code=${error.code} message=${error.message}',
    );
    return;
  }
  if (error is AuthException) {
    debugPrint(
      'update_group_details failed: code=${error.code} message=${error.message}',
    );
    return;
  }
  debugPrint('update_group_details failed: ${error.runtimeType}: $error');
  debugPrintStack(stackTrace: stackTrace);
}

void _logLeaveGroup(Object error, StackTrace stackTrace) {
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
