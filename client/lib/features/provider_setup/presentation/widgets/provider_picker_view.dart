import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_setup_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/utils/provider_search_filter.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/app_search_field.dart';

/// Lists every supported provider from the agent's `ProviderRegistry`.
/// Shows configured/authenticated/current badges and routes to the right
/// sub-flow on tap. No provider list is hardcoded here.
///
/// The picker also offers a local search field. Filtering is presentation-only:
/// it narrows the rendered catalog through [ProviderSearchFilter] without
/// adding cubit state, changing the daemon protocol, or reordering providers.
/// The list is flat, so search simply hides non-matching cards instead of
/// filtering groups.
class ProviderPickerView extends StatefulWidget {
  const ProviderPickerView({super.key});

  @override
  State<ProviderPickerView> createState() => _ProviderPickerViewState();
}

class _ProviderPickerViewState extends State<ProviderPickerView> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    setState(() => _query = value);
  }

  void _clearQuery() {
    _searchController.clear();
    setState(() => _query = '');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return BlocBuilder<ProviderSetupCubit, ProviderSetupState>(
      builder: (context, state) {
        if (state.providers.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                state.error ?? l10n.providerSetupNoProviders,
                style: TextStyle(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
                textAlign: TextAlign.center,
              ),
            ),
          );
        }
        final visibleProviders = ProviderSearchFilter.apply(state.providers, _query);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.providerSetupChooseProvider,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: theme.colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.providerSetupChooseProviderBody,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 16),
            AppSearchField(
              textFieldKey: const Key('provider_picker_search_field'),
              clearButtonKey: const Key('provider_picker_search_clear'),
              controller: _searchController,
              query: _query,
              hintText: l10n.providerPickerSearchHint,
              onChanged: _onQueryChanged,
              onClear: _clearQuery,
            ),
            const SizedBox(height: 12),
            if (visibleProviders.isEmpty)
              _EmptyResults(message: l10n.providerPickerEmptyResults)
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: visibleProviders.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final provider = visibleProviders[index];
                  return _ProviderCard(
                    key: Key('provider_card_item_${provider.id}'),
                    provider: provider,
                    onTap: () {
                      final template = state.templates.where((t) => t.name == provider.id).firstOrNull;
                      if (template != null) {
                        context.read<ProviderSetupCubit>().selectTemplate(
                          template,
                        );
                      }
                    },
                  );
                },
              ),
            if (state.error != null) ...[
              const SizedBox(height: 12),
              Text(
                state.error!,
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        );
      },
    );
  }
}

class _EmptyResults extends StatelessWidget {
  final String message;
  const _EmptyResults({required this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: const Key('provider_picker_empty_results'),
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 12),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 13,
          height: 1.5,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
        ),
      ),
    );
  }
}

class _ProviderCard extends StatelessWidget {
  final ProviderDto provider;
  final VoidCallback onTap;

  const _ProviderCard({
    super.key,
    required this.provider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('provider_card_${provider.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            border: Border.all(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.1),
            ),
            borderRadius: BorderRadius.circular(14),
            color: provider.isCurrent
                ? theme.colorScheme.primary.withValues(alpha: 0.06)
                : theme.colorScheme.onSurface.withValues(alpha: 0.02),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Icon(
                  provider.isOAuth ? Icons.key_outlined : Icons.vpn_key_outlined,
                  color: theme.colorScheme.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            provider.displayName,
                            key: Key('provider_name_${provider.id}'),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (provider.isCurrent)
                          _Badge(
                            label: l10n.providerSetupPickerActive,
                            color: theme.colorScheme.primary,
                          ),
                        if (provider.configured && !provider.isCurrent)
                          _Badge(
                            label: l10n.providerSetupPickerConfigured,
                            color: theme.colorScheme.tertiary,
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      provider.description.isEmpty ? _authFlowLabel(provider) : provider.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.3),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _authFlowLabel(ProviderDto p) {
    switch (p.authFlow) {
      case 'device_code':
        return 'Sign in with a device code';
      case 'loopback':
        return 'Sign in via browser';
      case 'external':
        return 'External sign-in';
      case 'custom_endpoint':
        return 'Custom or local endpoint';
      default:
        return 'API key';
    }
  }
}

class _Badge extends StatelessWidget {
  final String label;
  final Color color;
  const _Badge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }
}
