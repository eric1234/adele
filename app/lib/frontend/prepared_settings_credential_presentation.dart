part of 'application_frontend_bootstrap.dart';

final class _SavedCredentialContext
    implements SettingsCredentialPresentationContext {
  const _SavedCredentialContext(
    this.recordId,
    this.registration,
    this.isActive,
    this.retirement,
    this.saved,
    this.onMutationAdmitted,
  );

  @override
  final String recordId;
  final ExtensionBinding<SettingsCredentialPresentationContribution>
  registration;
  final bool Function() isActive;
  final Listenable retirement;
  final ValueListenable<bool> saved;
  final VoidCallback? onMutationAdmitted;
}

extension on InstalledFrontendActivation {
  void _registerCredentialPresentation(
    PreparedFrontend generation,
    PreparedSettingsCredentialPresentation descriptor,
  ) {
    late final ExtensionRegistration registration;
    registration = _register(
      point: settingsCredentialPresentationContributions,
      id: descriptor.extensionId,
      contribution: (isRegistered) => SettingsCredentialPresentationContribution(
        createPresentation: (context) {
          if (context is! _SavedCredentialContext ||
              !registration.owns(context.registration)) {
            throw StateError('Credential presentation context is not owned.');
          }
          void validate() {
            if (!generation.acceptsPresentations ||
                !isRegistered() ||
                !context.isActive()) {
              throw StateError('Credential presentation is unavailable.');
            }
          }

          validate();
          // Capture the route before constructing the widget, never on a later
          // build or in response to a callback from interpreted code.
          final owner = _backends?.backendForInstallation(installation);
          if (owner == null) throw StateError('Owning backend unavailable.');
          // A missing Settings entrypoint must not take down the installation's
          // independent activity presentations. Validate this ABI at selection.
          generation.validateOperation(
            library: descriptor.library,
            entrypoint: descriptor.entrypoint,
          );
          final channel = owner.openCredentialPresentationChannel(
            descriptor: descriptor,
            recordId: context.recordId,
            validatePresentation: validate,
            validateSavedRecord: () {
              if (!context.saved.value) {
                throw StateError('Saved record is stale.');
              }
            },
            onMutationAdmitted: context.onMutationAdmitted,
          );
          return PreparedFrontendFallback(
            fallback: const Text('Credential presentation unavailable.'),
            child: generation.createPresentation(
              key: ObjectKey(context),
              library: descriptor.library,
              entrypoint: descriptor.entrypoint,
              arguments: [$String(context.recordId)],
              createBridge: () {
                channel.validate();
                return _CredentialPresentationBridge(
                  OwningBackendBridge.channel(
                    channel,
                    validateBinding: validate,
                  ),
                  owner,
                  context,
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// No second transport or native context API: expose only the scoped owning
/// bridge, and withdraw even an idle stream as soon as any captured owner ends.
final class _CredentialPresentationBridge extends OwningBackendDeclarations
    implements PreparedFrontendBridge, PreparedFrontendFailureSource {
  _CredentialPresentationBridge(
    this._owning,
    InstalledBackendActivation backend,
    _SavedCredentialContext context,
  ) {
    try {
      _detach.add(backend.onRetire(_retire));
      _detach.add(context.registration.onRetire(_retire));
      context.retirement.addListener(_retire);
      _detach.add(() => context.retirement.removeListener(_retire));
      void baselineRetired() {
        // Stop ordinary observations even if there is a separate, already
        // admitted mutation. That one may still deliver its terminal outcome.
        if (!_owning.retireSavedBaseline()) _retire();
      }

      context.saved.addListener(baselineRetired);
      _detach.add(() => context.saved.removeListener(baselineRetired));
    } on Object {
      invalidate();
      rethrow;
    }
  }

  final OwningBackendBridge _owning;
  final _detach = <VoidCallback>[];
  @override
  VoidCallback? onFailure;

  @override
  void configureForRuntime(Runtime runtime) =>
      _owning.configureForRuntime(runtime);

  void _retire() {
    final notify = onFailure;
    invalidate();
    notify?.call();
  }

  @override
  void invalidate() {
    onFailure = null;
    _owning.invalidate();
    for (final detach in _detach) {
      detach();
    }
    _detach.clear();
  }
}
