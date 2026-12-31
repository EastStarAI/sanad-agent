import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/presentation/widgets/app_progress_indicator.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_setup_header.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_setup_step_scaffold.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

class LoopbackAuthView extends StatelessWidget {
  const LoopbackAuthView({super.key, this.onClose});

  /// Task 1282 relink host: Back and Cancel close the host dialog instead
  /// of navigating a setup flow that no longer surrounds this view.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
      builder: (context, state) {
        final l10n = AppLocalizations.of(context)!;
        final displayName =
            state.selectedInstance?.displayName ??
            state.selectedTemplate?.displayName ??
            l10n.providerSetupProviderFallback;
        final session = state.authSession;
        final waiting = state.authPollStatus == null || state.authPollStatus == AuthPollStatus.pending;
        return ProviderSetupStepScaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ProviderSetupHeader(
                title: l10n.providerSetupSignInWith(displayName),
                subtitle: l10n.providerSetupLoopbackSubtitle,
                icon: Icons.login,
              ),
              const SizedBox(height: 28),
              if (session?.hasError ?? false)
                Text(
                  state.error ?? l10n.providerSetupSignInStartFailed,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                  ),
                )
              else ...[
                Icon(
                  Icons.travel_explore_outlined,
                  size: 48,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 16),
                if (session?.verificationUri != null)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: Text(l10n.providerSetupOpenAuthorizationPage),
                    onPressed: () => unawaited(_open(session)),
                  )
                else
                  Text(
                    l10n.providerSetupWaitingForBrowserAuthorization,
                    textAlign: TextAlign.center,
                  ),
                if (waiting) ...[
                  const SizedBox(height: 24),
                  const Center(child: AppProgressIndicator()),
                ],
              ],
            ],
          ),
          footer: Row(
            children: [
              TextButton(
                onPressed: onClose ?? () => context.read<ProviderSetupCubit>().backToProviderDetails(),
                child: Text(l10n.providerSetupBack),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: onClose ?? () => _cancel(context),
                icon: const Icon(Icons.close),
                label: Text(l10n.cancel),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _cancel(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    final cubit = context.read<ProviderSetupCubit>();
    if (cubit.state.provisionalInstanceId == null) {
      await cubit.cancelAuth();
      return;
    }
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.providerSetupDiscardSetupTitle),
        content: Text(l10n.providerSetupDiscardAuthBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.providerSetupKeepSetup),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.providerSetupDiscard),
          ),
        ],
      ),
    );
    if (discard == true) await cubit.cancelAuth();
  }

  Future<void> _open(AuthSessionDto? session) async {
    final url = session?.verificationUriComplete ?? session?.verificationUri;
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }
}
