import 'package:geo_groups/geo_group.dart';

/// Статус группы относительно [now], без [DateTime.now] и без геттеров модели.
String groupStatusLine(GeoGroup group, DateTime now) {
  if (_isFinishedAt(group, now)) {
    return _finishedLine(group, now);
  }
  if (_isUpcomingAt(group, now)) {
    final left = group.startsAt.difference(now);
    if (left < const Duration(minutes: 1)) {
      return 'Начнётся с минуты на минуту';
    }
    return 'Начнётся через ${_formatDuration(left)}';
  }
  final endsAt = group.endsAt;
  if (endsAt == null) {
    return 'Активна · без срока окончания';
  }
  final left = endsAt.difference(now);
  if (left <= const Duration(minutes: 15)) {
    if (left < const Duration(minutes: 1)) {
      return 'Заканчивается с минуты на минуту';
    }
    return 'Заканчивается через ${_formatDuration(left)}';
  }
  return 'Активна · до ${_formatClock(endsAt)}';
}

/// Краткая подпись рядом с бейджем: без «Активна» / «Начнётся».
String groupStatusShort(GeoGroup group, DateTime now) {
  if (_isFinishedAt(group, now)) {
    return _finishedShort(group, now);
  }
  if (_isUpcomingAt(group, now)) {
    final left = group.startsAt.difference(now);
    if (left < const Duration(minutes: 1)) {
      return 'с минуты на минуту';
    }
    return 'через ${_formatDuration(left)}';
  }
  final endsAt = group.endsAt;
  if (endsAt == null) {
    return 'без срока окончания';
  }
  final left = endsAt.difference(now);
  if (left <= const Duration(minutes: 15)) {
    if (left < const Duration(minutes: 1)) {
      return 'с минуты на минуту';
    }
    return _formatDuration(left);
  }
  return 'до ${_formatClock(endsAt)}';
}

bool _isFinishedAt(GeoGroup group, DateTime now) {
  final endsAt = group.endsAt;
  return group.endedAt != null ||
      group.endedByOrganizer ||
      (endsAt != null && !now.isBefore(endsAt));
}

bool _isUpcomingAt(GeoGroup group, DateTime now) {
  return group.endedAt == null &&
      !group.endedByOrganizer &&
      now.isBefore(group.startsAt);
}

DateTime? _finishedAt(GeoGroup group) {
  return group.endedAt ?? group.endsAt;
}

String _finishedLine(GeoGroup group, DateTime now) {
  final at = _finishedAt(group);
  if (at == null) {
    return 'Завершена';
  }
  final day = _calendarDay(at);
  final today = _calendarDay(now);
  final yesterday = today.subtract(const Duration(days: 1));
  if (day == today) {
    return 'Завершена сегодня в ${_formatClock(at)}';
  }
  if (day == yesterday) {
    return 'Завершена вчера в ${_formatClock(at)}';
  }
  final daysAgo = today.difference(day).inDays;
  return 'Завершена ${_dayWord(daysAgo)} назад';
}

String _finishedShort(GeoGroup group, DateTime now) {
  final at = _finishedAt(group);
  if (at == null) {
    return 'завершена';
  }
  final day = _calendarDay(at);
  final today = _calendarDay(now);
  final yesterday = today.subtract(const Duration(days: 1));
  if (day == today) {
    return 'сегодня';
  }
  if (day == yesterday) {
    return 'вчера';
  }
  return _dayWord(today.difference(day).inDays);
}

DateTime _calendarDay(DateTime value) {
  final local = value.toLocal();
  return DateTime(local.year, local.month, local.day);
}

String _formatClock(DateTime value) {
  final local = value.toLocal();
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

String _formatDuration(Duration value) {
  final totalMinutes = value.inMinutes;
  if (totalMinutes < 60) {
    return '$totalMinutes мин';
  }
  if (value.inHours < 24) {
    final hours = value.inHours;
    final minutes = totalMinutes.remainder(60);
    if (minutes == 0) {
      return '$hours ч';
    }
    return '$hours ч $minutes мин';
  }
  return _dayWord(value.inDays);
}

String _dayWord(int days) {
  final n10 = days % 10;
  final n100 = days % 100;
  if (n10 == 1 && n100 != 11) {
    return '$days день';
  }
  if (n10 >= 2 && n10 <= 4 && (n100 < 12 || n100 > 14)) {
    return '$days дня';
  }
  return '$days дней';
}
