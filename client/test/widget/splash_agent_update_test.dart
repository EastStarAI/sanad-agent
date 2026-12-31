import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_cubit.dart';
import 'package:sanad_client/features/auth/presentation/bloc/auth_state.dart';
import 'package:sanad_client/features/auth/presentation/screens/splash_screen.dart';
import 'package:sanad_client/features/devices/domain/models/gateway_connection_status.dart';
import 'package:sanad_client/features/devices/presentation/bloc/gateway_connection_cubit.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

class _MockAuthCubit extends Fake implements AuthCubit {
  final _controller = StreamController<AuthState>.broadcast();
  final AuthState _state = AuthUnauthenticated();

  @override
  AuthState get state => _state;

  @override
  Stream<AuthState> get stream => _controller.stream;
}

class _MockGatewayConnectionCubit extends Fake implements GatewayConnectionCubit {
  final _controller = StreamController<GatewayConnectionStatus>.broadcast();
  final _route = Completer<String>();
  GatewayConnectionStatus _state = const GatewayConnectionStatus.initial();

  @override
  GatewayConnectionStatus get state => _state;

  @override
  Stream<GatewayConnectionStatus> get stream => _controller.stream;

  @override
  Future<String> resolveInitialRoute({String? requestedLocation}) => _route.future;

  void emitState(GatewayConnectionStatus state) {
    _state = state;
    _controller.add(state);
  }
}

void main() {
  late _MockAuthCubit authCubit;
  late _MockGatewayConnectionCubit gatewayCubit;

  setUp(() {
    authCubit = _MockAuthCubit();
    gatewayCubit = _MockGatewayConnectionCubit();
  });

  Widget subject(Locale locale) => MultiBlocProvider(
    providers: [
      BlocProvider<AuthCubit>.value(value: authCubit),
      BlocProvider<GatewayConnectionCubit>.value(value: gatewayCubit),
    ],
    child: MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData.dark(),
      home: const SplashScreen(),
    ),
  );

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('shows the gateway check text while no agent update runs ($locale)', (tester) async {
      await tester.pumpWidget(subject(locale));
      await tester.pump();

      final l10n = await AppLocalizations.delegate.load(locale);
      expect(find.text(l10n.splashCheckingGateway), findsOneWidget);
    });

    testWidgets('names the target version while the local agent updates ($locale)', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(subject(locale));
      gatewayCubit.emitState(
        const GatewayConnectionStatus(
          localGateway: LocalGatewayStatus.connecting,
          sanadGateway: SanadGatewayStatus.disconnected,
          actions: [],
          recommendedRoute: '/',
          isDesktop: true,
          localAgentUpdateTargetVersion: '1.0.23',
        ),
      );
      await tester.pump();

      final l10n = await AppLocalizations.delegate.load(locale);
      expect(find.text(l10n.splashUpdatingAgentToVersion('1.0.23')), findsOneWidget);
      expect(find.text(l10n.splashCheckingGateway), findsNothing);
    });
  }
}
