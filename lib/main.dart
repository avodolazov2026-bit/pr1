import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:geo_groups/app_link_handler.dart';
import 'package:geo_groups/created_groups_screen.dart';
import 'package:geo_groups/foreground_location_sharing.dart';
import 'package:geo_groups/geo_group.dart';
import 'package:geo_groups/group_invitation_repository.dart';
import 'package:geo_groups/group_repository.dart';
import 'package:geo_groups/invitations_screen.dart';
import 'package:geo_groups/join_group_route.dart';
import 'package:geo_groups/location_repository.dart';
import 'package:geo_groups/location_sharing_coordinator.dart';
import 'package:geo_groups/location_sharing_service.dart';
import 'package:geo_groups/my_groups_screen.dart';
import 'package:geo_groups/profile_screen.dart';
import 'package:geo_groups/service_availability.dart';
import 'package:geo_groups/service_unavailable_screen.dart';
import 'package:geo_groups/supabase_bootstrap.dart';
import 'package:geo_groups/theme/app_theme.dart';
import 'package:geo_groups/widgets/qunora_logo.dart';

final appNavigatorKey = GlobalKey<NavigatorState>();

/// Открытие внешней HTTPS-ссылки в системном браузере. Подменяется в тестах.
typedef OpenExternalUrl = Future<bool> Function(Uri uri);

const qunoraSiteUrl = 'https://qunora.pro';
const homeMapAsset = 'assets/images/home_map.png';

Future<bool> defaultOpenExternalUrl(Uri uri) {
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}

void main() {
  if (!supabaseConfigFromEnvironment().isConfigured) {
    runApp(const MyApp());
    return;
  }
  runApp(const _SupabaseStartupApp());
}

abstract class InviteLinkSource {
  Future<Uri?> initialLink();

  Stream<Uri> get uriStream;
}

class AppLinksInviteSource implements InviteLinkSource {
  AppLinksInviteSource({AppLinks? links}) : _links = links ?? AppLinks();

  final AppLinks _links;

  @override
  Future<Uri?> initialLink() => _links.getInitialLink();

  @override
  Stream<Uri> get uriStream => _links.uriLinkStream;
}

class _SupabaseStartupApp extends StatefulWidget {
  const _SupabaseStartupApp();

  @override
  State<_SupabaseStartupApp> createState() => _SupabaseStartupAppState();
}

class _SupabaseStartupAppState extends State<_SupabaseStartupApp> {
  late final ServiceAvailabilityController _availability;
  late final AccountGroupLoader _groups;
  StreamSubscription<AuthState>? _authSubscription;
  String? _observedSessionId;

  @override
  void initState() {
    super.initState();
    _groups = AccountGroupLoader(
      readUserId: () => Supabase.instance.client.auth.currentUser?.id,
      loadGroups: () =>
          groupRepositoryFor(SupabaseStartup.ready).loadMyGroups(),
    );
    _availability = ServiceAvailabilityController(check: _openWhenReachable);
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _availability.dispose();
    super.dispose();
  }

  void _listenToAuth() {
    if (_authSubscription != null) {
      return;
    }
    _authSubscription = Supabase.instance.client.auth.onAuthStateChange.listen((
      state,
    ) {
      final next = state.session?.user.id;
      if (next != _observedSessionId) {
        _observedSessionId = next;
        sessionEpoch.value++;
      }
      switch (state.event) {
        case AuthChangeEvent.signedOut:
          _groups.signOut();
          break;
        case AuthChangeEvent.signedIn:
        case AuthChangeEvent.tokenRefreshed:
          _reloadGroups();
          break;
        case AuthChangeEvent.initialSession:
          break;
        default:
          break;
      }
    });
  }

  Future<void> _reloadGroups() async {
    try {
      await _groups.loadCurrent();
    } catch (error, stack) {
      if (kDebugMode) {
        debugPrint('loadMyGroups failed: ${error.runtimeType}');
        debugPrintStack(stackTrace: stack);
      }
    }
  }

  Future<bool> _openWhenReachable() async {
    if (kDebugMode) {
      final config = supabaseConfigFromEnvironment();
      final host = Uri.tryParse(config.url)?.host ?? '';
      debugPrint(
        'bootstrap start: url=$host keyLength=${config.publishableKey.length}',
      );
    }
    final result = await bootstrapSupabase();
    if (kDebugMode) {
      debugPrint('bootstrap result: $result');
    }
    if (result != SupabaseStartup.ready) {
      return false;
    }
    final reachable = await const SupabaseServiceAvailabilityCheck().check();
    if (!reachable) {
      return false;
    }
    _listenToAuth();
    try {
      await _groups.loadCurrent();
    } catch (error, stack) {
      if (isConnectivityFailure(error)) {
        return false;
      }
      if (kDebugMode) {
        debugPrint('loadMyGroups failed: ${error.runtimeType}');
        debugPrintStack(stackTrace: stack);
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return ServiceAvailabilityShell(
      controller: _availability,
      child: MyApp(
        locations: locationRepositoryFor(SupabaseStartup.ready),
        reloadGroups: _groups.loadCurrent,
      ),
    );
  }
}

class MyApp extends StatefulWidget {
  const MyApp({
    super.key,
    this.inviteLinks,
    this.invitations,
    this.locations = const LocalLocationRepository(),
    this.reloadGroups,
    this.openExternalUrl = defaultOpenExternalUrl,
  });

  final InviteLinkSource? inviteLinks;
  final GroupInvitationRepository? invitations;
  final LocationRepository locations;

  /// Повторная загрузка групп текущей сессии. В рабочем приложении это
  /// [AccountGroupLoader.loadCurrent].
  final Future<bool> Function()? reloadGroups;
  final OpenExternalUrl openExternalUrl;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  StreamSubscription<Uri>? _linkSubscription;
  String? _openInvitePayload;
  late final LocationSharingCoordinator _locationSharing;
  late final ForegroundLocationSharing _foregroundSharing;

  @override
  void initState() {
    super.initState();
    _locationSharing = LocationSharingCoordinator(
      sharing: LocationSharingService(repository: widget.locations),
    );
    _foregroundSharing = ForegroundLocationSharing(
      coordinator: _locationSharing,
    );
    _foregroundSharing.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _startInviteLinks();
    });
  }

  @override
  void dispose() {
    _foregroundSharing.dispose();
    _locationSharing.dispose();
    _linkSubscription?.cancel();
    super.dispose();
  }

  Future<void> _startInviteLinks() async {
    if (!mounted) {
      return;
    }
    final source = widget.inviteLinks ?? AppLinksInviteSource();
    try {
      _linkSubscription = source.uriStream.listen(
        _openInviteLink,
        onError: (_) {},
      );
    } catch (_) {}
    if (!mounted) {
      return;
    }
    try {
      final initial = await source.initialLink();
      if (!mounted) {
        return;
      }
      if (initial != null) {
        await _openInviteLink(initial);
      }
    } catch (_) {}
  }

  Future<void> _openInviteLink(Uri uri) async {
    if (!mounted || appNavigatorKey.currentState == null) {
      return;
    }
    final token = groupInviteTokenFromUri(uri);
    if (token == null) {
      if (isMalformedGroupInviteLink(uri)) {
        _showInviteMessage('Не удалось распознать приглашение');
      }
      return;
    }
    if (_openInvitePayload != null) {
      return;
    }
    _openInvitePayload = token;
    final startedAs = sessionUserId;
    final generation = sessionEpoch.value;
    final repository = widget.invitations ?? defaultGroupInvitationRepository();
    try {
      final result = await saveResolvedGroupInvite(
        repository: repository,
        token: token,
        stillCurrent: () =>
            mounted &&
            appNavigatorKey.currentState != null &&
            sessionUserId == startedAs &&
            sessionEpoch.value == generation,
      );
      if (result.status == SavedInviteStatus.stale) {
        return;
      }
      final message = result.isSaved
          ? 'Приглашение добавлено в список.'
          : result.message;
      if (message != null) {
        _showInviteMessage(message);
      }
    } finally {
      if (_openInvitePayload == token) {
        _openInvitePayload = null;
      }
    }
  }

  void _showInviteMessage(String message) {
    final context = appNavigatorKey.currentState?.overlay?.context;
    if (context == null || !context.mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: appNavigatorKey,
      title: 'Qunora',
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      home: HomeScreen(
        invitations: widget.invitations ?? defaultGroupInvitationRepository(),
        reloadGroups: widget.reloadGroups,
        openExternalUrl: widget.openExternalUrl,
      ),
      builder: (context, child) {
        return LocationRepositoryScope(
          repository: widget.locations,
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.invitations,
    this.reloadGroups,
    this.openExternalUrl = defaultOpenExternalUrl,
  });

  final GroupInvitationRepository? invitations;
  final Future<bool> Function()? reloadGroups;
  final OpenExternalUrl openExternalUrl;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int? _serverUnseen;

  @override
  void initState() {
    super.initState();
    groupFlowRevision.addListener(_onGroupFlowChanged);
    _refreshUnseen();
  }

  @override
  void dispose() {
    groupFlowRevision.removeListener(_onGroupFlowChanged);
    super.dispose();
  }

  void _onGroupFlowChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _refreshUnseen() async {
    final invitations = widget.invitations;
    if (invitations == null) {
      return;
    }
    try {
      final count = await invitations.countUnseen();
      if (mounted) {
        setState(() => _serverUnseen = count);
      }
    } catch (_) {
      // Счётчик на кнопке остаётся прежним, пока сервер не ответил.
    }
  }

  Future<void> _openScreen(Widget screen) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (context) => screen));
    if (!mounted) {
      return;
    }
    setState(() {});
    await _refreshUnseen();
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        actions: [
          IconButton(
            tooltip: 'Мой профиль',
            onPressed: groupActorUserId.isEmpty
                ? null
                : () {
                    _openScreen(
                      ProfileScreen(
                        userId: groupActorUserId,
                        fallbackName: groupActorName,
                      ),
                    );
                  },
            icon: const Icon(Icons.account_circle_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final bottomInset =
                  MediaQuery.viewPaddingOf(context).bottom + 16;
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Padding(
                    padding: EdgeInsets.only(bottom: bottomInset),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Center(
                          child: QunoraLogo(
                            variant: QunoraLogoVariant.lockup,
                            size: 122,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Text(
                          'Всегда находите друг друга',
                          style: textTheme.titleLarge,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Карта для тех, кому доверяете',
                          style: textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),
                        Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: 280,
                              maxHeight: 280,
                            ),
                            child: ExcludeSemantics(
                              child: Image.asset(
                                homeMapAsset,
                                fit: BoxFit.contain,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 32),
                        FilledButton(
                          onPressed: () =>
                              _openScreen(const CreatedGroupsScreen()),
                          child: const Text('Создать группу'),
                        ),
                        const SizedBox(height: 12),
                        TextButton(
                          onPressed: () => _openScreen(
                            InvitationsScreen(
                              invitations: widget.invitations,
                              onInvitationsChanged: _refreshUnseen,
                              reloadGroups: widget.reloadGroups,
                            ),
                          ),
                          child: _JoinInvitationLabel(
                            count:
                                _serverUnseen ??
                                (sessionUserId == null
                                    ? 0
                                    : GroupsStore.instance
                                          .pendingInvitationCountFor(
                                            sessionUserId!,
                                          )),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextButton(
                          onPressed: () =>
                              _openScreen(const MyGroupsScreen()),
                          child: const Text('Мои группы'),
                        ),
                        const SizedBox(height: 32),
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: colorScheme.outlineVariant,
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: () async {
                            final messenger = ScaffoldMessenger.of(context);
                            var opened = false;
                            try {
                              opened = await widget.openExternalUrl(
                                Uri.parse(qunoraSiteUrl),
                              );
                            } catch (_) {
                              opened = false;
                            }
                            if (!mounted) {
                              return;
                            }
                            if (!opened) {
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text('Не удалось открыть сайт'),
                                ),
                              );
                            }
                          },
                          style: TextButton.styleFrom(
                            foregroundColor: colorScheme.onSurfaceVariant,
                            textStyle: textTheme.bodyMedium,
                          ),
                          child: const Text('Сайт Qunora'),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _JoinInvitationLabel extends StatelessWidget {
  const _JoinInvitationLabel({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final label = count > 99 ? '99+' : '$count';

    return Row(
      children: [
        const Expanded(
          child: Text(
            'Присоединиться по приглашению',
            textAlign: TextAlign.center,
          ),
        ),
        if (count > 0)
          DecoratedBox(
            decoration: BoxDecoration(
              color: colorScheme.error,
              borderRadius: BorderRadius.circular(12),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Center(
                  child: Text(
                    label,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colorScheme.onError,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
