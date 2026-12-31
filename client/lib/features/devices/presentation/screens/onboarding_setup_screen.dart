import 'dart:async';
import 'dart:math' as math;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/core/navigation/app_routes.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/conversation_sidebar_scope.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/home/presentation/widgets/home_shell_scaffold.dart';
import 'package:sanad_client/features/home/presentation/widgets/sidebar_drawer.dart';
import 'package:flutter/material.dart';
import 'package:sanad_client/features/devices/presentation/widgets/installation_terminal_view.dart';
import 'package:sanad_client/features/devices/presentation/widgets/onboarding_setup_choices.dart';
import 'package:sanad_client/features/devices/presentation/utils/device_ui_mapper.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/add_provider/add_provider_flow.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:go_router/go_router.dart';

class OnboardingSetupScreen extends StatefulWidget {
  const OnboardingSetupScreen({super.key});

  @override
  State<OnboardingSetupScreen> createState() => _OnboardingSetupScreenState();
}

class _OnboardingSetupScreenState extends State<OnboardingSetupScreen> {
  bool _showTerminal = false;
  bool _showProviderSetup = false;
  bool _providerChecked = false;
  bool _checkingProvider = false;
  String? _error;
  ProviderSetupCubit? _providerCubit;
  FirstStartCompletionOwner? _completer;
  int _providerFlowGeneration = 0;
  late final String _targetVersion; // The pinned release version tag

  @override
  void initState() {
    super.initState();
    final expectedVersion = getIt<DeviceConnectionCoordinator>().expectedVersion;
    _targetVersion = 'v$expectedVersion';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (context.read<AuthCubit>().state is AuthAuthenticated) {
        unawaited(_routeAfterCloudAuth());
      }
      final gatewayStatus = context.read<GatewayConnectionCubit>().state;
      if (gatewayStatus.isDesktop &&
          gatewayStatus.localGateway == LocalGatewayStatus.connected &&
          !_showProviderSetup) {
        unawaited(_checkProviderReadiness());
      }
    });
  }

  @override
  void dispose() {
    final cubit = _providerCubit;
    if (cubit != null && !cubit.isClosed) {
      // A sign-in still running when this screen goes away is ended and
      // its provisional connection removed before the cubit closes.
      unawaited(_cleanupProviderCubit(cubit));
    }
    super.dispose();
  }

  Future<void> _cleanupProviderCubit(ProviderSetupCubit cubit) async {
    await cubit.cleanupProvisional();
    await cubit.close();
  }

  /// The steps leave only through here: Done, Use-then-close and plain
  /// close all land alike, and home opens only once a chat provider is
  /// ready. An authoritative not-ready restarts the steps at the pick
  /// step — closing them can neither enter the app without a provider
  /// nor dead-end. No answer (1283) keeps the finished step instead: the
  /// reconnect or its Done button asks again, never a second connection.
  Future<void> _onProviderStepsClosed() async {
    final completer = _completer;
    if (completer == null || !mounted) return;
    _applyVerdict(await completer.verify());
  }

  Future<void> _retryPendingAnswer() async {
    final verdict = await _completer?.retryIfAwaitingAnswer();
    if (verdict != null) _applyVerdict(verdict);
  }

  void _applyVerdict(FirstStartChatVerdict verdict) {
    if (!mounted) return;
    switch (verdict.outcome) {
      case FirstStartChatOutcome.ready:
        if (_isTopRoute()) {
          context.go(AppRoutes.home);
          return;
        }
        setState(() => _providerFlowGeneration++);
      case FirstStartChatOutcome.notReady:
        setState(() => _providerFlowGeneration++);
      case FirstStartChatOutcome.noAnswer:
        break;
    }
  }

  String _providerDeviceName(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final state = context.read<DeviceCubit>().state;
    final agent = state is DeviceActive ? state.activeAgent : null;
    return agent?.displayName(l10n) ?? l10n.devicesThisDevice;
  }

  void _onInstallSuccess() {
    unawaited(_checkProviderReadiness());
  }

  void _onInstallFailure(String errorMsg) {
    setState(() {
      _error = errorMsg;
      _showTerminal = false;
    });
  }

  /// Plan 19 onboarding gate: a connected local daemon is not enough to enter
  /// home — the agent must also report `provider.runtime_check` ready. When
  /// not ready, the provider setup UI is shown instead of the chat screen.
  Future<void> _checkProviderReadiness() async {
    if (_providerChecked || _checkingProvider) return;
    setState(() => _checkingProvider = true);
    try {
      final readiness = await getIt<ProviderSetupClient>().runtimeCheck();
      if (!mounted) return;
      _providerChecked = true;
      if (readiness.runtimeReady) {
        context.go(AppRoutes.home);
      } else {
        _providerCubit ??= ProviderSetupCubit(
          client: getIt<ProviderSetupClient>(),
          addFlow: true,
        );
        _completer ??= FirstStartCompletionOwner(
          client: getIt<ProviderSetupClient>(),
        );
        setState(() => _showProviderSetup = true);
      }
    } catch (e) {
      if (!mounted) return;
      // Do not trap into _showProviderSetup on connection/timeout error.
      // Allow retryable error display without false setup assumption.
      setState(() {
        _error = 'Could not verify provider readiness: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _checkingProvider = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final listeners = <BlocListener>[
      BlocListener<AuthCubit, AuthState>(
        listener: (context, state) {
          if (state is AuthAuthenticated) {
            unawaited(_routeAfterCloudAuth());
          }
        },
      ),
      BlocListener<GatewayConnectionCubit, GatewayConnectionStatus>(
        listener: (context, status) {
          if (!status.isDesktop || status.localGateway != LocalGatewayStatus.connected) {
            return;
          }
          if (!_showProviderSetup) {
            unawaited(_checkProviderReadiness());
          } else {
            // A finished step waiting for a readiness answer asks again
            // now that the connection is back (1283).
            unawaited(_retryPendingAnswer());
          }
        },
      ),
      BlocListener<DeviceCubit, DeviceState>(
        listener: (context, state) {
          // Only the surface the user is actually looking at may move the route:
          // a screen underneath a pushed route must never steal navigation.
          if (!_isTopRoute()) return;
          final devices = _registeredDevicesFromState(state);
          if (devices.isNotEmpty) {
            context.go(AppRoutes.home);
          }
        },
      ),
    ];

    final content = SafeArea(child: Center(child: _buildCard(context, theme)));

    if (AppPlatform.isDesktop) {
      return MultiBlocListener(
        listeners: listeners,
        child: Scaffold(
          backgroundColor: theme.scaffoldBackgroundColor,
          body: content,
        ),
      );
    }

    // A phone or tablet has no local install path, so this is the first surface
    // a new account sees. It carries the same side drawer as Home, which is how
    // Settings, Profile, and Sign out stay reachable with zero devices.
    return MultiBlocListener(
      listeners: listeners,
      child: ConversationSidebarScope(
        child: HomeShellScaffold(
          showMenuButton: true,
          drawer: const SidebarDrawer(),
          body: content,
        ),
      ),
    );
  }

  Widget _buildCard(BuildContext context, ThemeData theme) {
    final viewport = MediaQuery.sizeOf(context);
    final compact = viewport.width < 600;
    return Container(
      width: math.min(650, viewport.width - (compact ? 24 : 0)),
      constraints: const BoxConstraints(maxHeight: 680),
      padding: EdgeInsets.all(compact ? 20 : 40),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.2),
            blurRadius: 30,
            spreadRadius: 2,
          ),
        ],
      ),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: _checkingProvider
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const AppProgressIndicator(),
                    const SizedBox(height: 16),
                    Text(
                      AppLocalizations.of(context)!.checkingProviderReadiness,
                    ),
                  ],
                ),
              )
            : _showProviderSetup
            ? AddProviderFlow(
                key: ValueKey('first_start_flow_$_providerFlowGeneration'),
                cubit: _providerCubit!,
                deviceName: _providerDeviceName(context),
                tasks: const [],
                onClose: _onProviderStepsClosed,
                // 1282 review: no close on the pick step — it would lead
                // nowhere; later steps keep the step header's close.
                hidePickClose: true,
              )
            : _showTerminal
            ? InstallationTerminalView(
                versionTag: _targetVersion,
                onComplete: _onInstallSuccess,
                onFailure: _onInstallFailure,
              )
            : _buildSelectionView(),
      ),
    );
  }

  Widget _buildSelectionView() {
    return BlocBuilder<AuthCubit, AuthState>(
      builder: (context, authState) {
        return BlocBuilder<DeviceCubit, DeviceState>(
          builder: (context, deviceState) {
            final isAuthenticated = authState is AuthAuthenticated;
            final hasRegisteredDevices = _registeredDevicesFromState(deviceState).isNotEmpty;
            final noActive = deviceState is DeviceNoActive ? deviceState : null;
            // `loading` is the only phase that means "fetch in flight with no
            // authoritative result yet"; stale/error/readyEmpty keep cached data.
            final isLoadingDevices = deviceState is DeviceLoading || (noActive?.phase == DevicesPhase.loading);
            final deviceError = noActive != null && noActive.phase == DevicesPhase.error ? noActive.errorMessage : null;

            return OnboardingSetupChoices(
              isDesktop: AppPlatform.isDesktop,
              isAuthenticated: isAuthenticated,
              hasRegisteredDevices: hasRegisteredDevices,
              isLoadingDevices: isLoadingDevices,
              error: deviceError ?? _error,
              onRetry: () => unawaited(_refreshDevices()),
              onRunLocally: () {
                setState(() {
                  _showTerminal = true;
                  _error = null;
                });
              },
              onRemoteAction: () {
                if (!isAuthenticated) {
                  unawaited(context.read<AuthCubit>().login());
                  return;
                }
                if (hasRegisteredDevices) {
                  context.go(AppRoutes.home);
                } else {
                  unawaited(context.push(AppRoutes.addAgent));
                }
              },
            );
          },
        );
      },
    );
  }

  /// Retries the device inventory fetch after a failure. [DeviceCubit] records
  /// any failure as a typed error (it never rethrows), and this screen's
  /// BlocListener routes home only when a registered device becomes
  /// authoritative. Keeping the explicit route here also covers the non-cloud
  /// fetch path that returns the cached list without a stream event.
  Future<void> _refreshDevices() async {
    await context.read<DeviceCubit>().fetchAgents();
    if (!mounted || !_isTopRoute()) return;
    final state = context.read<DeviceCubit>().state;
    if (_registeredDevicesFromState(state).isNotEmpty) {
      context.go(AppRoutes.home);
    }
  }

  /// Whether this screen is the live top route.
  ///
  /// A screen underneath a pushed route (for example `/devices/add`) must never
  /// move navigation on its own: doing so destroyed the post-create install page
  /// the moment the created device entered the inventory. `push` does not change
  /// the router's reported location, so the hosting route's own currency is the
  /// authority for "is the user actually looking at this screen".
  bool _isTopRoute() {
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    return GoRouter.of(context).routeInformationProvider.value.uri.path == AppRoutes.onboarding;
  }

  Future<void> _routeAfterCloudAuth() async {
    final deviceCubit = context.read<DeviceCubit>();
    List<DeviceConfig> fetchedDevices = const [];
    try {
      fetchedDevices = await deviceCubit.fetchAgents();
    } catch (_) {}
    if (!mounted || !_isTopRoute()) return;

    final state = deviceCubit.state;
    final devices = fetchedDevices.isNotEmpty ? fetchedDevices : _registeredDevicesFromState(state);
    final hasRegisteredDevice = devices.any(
      (device) => device.accountDeviceId != null,
    );
    if (hasRegisteredDevice) {
      context.go(AppRoutes.home);
    }
  }

  List<DeviceConfig> _registeredDevicesFromState(DeviceState state) {
    final devices = state is DeviceActive
        ? state.agents
        : (state is DeviceNoActive ? state.agents : const <DeviceConfig>[]);
    return devices.where((device) => device.accountDeviceId != null).toList();
  }
}
