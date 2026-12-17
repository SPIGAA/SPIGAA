import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/data/updates/update_manifest.dart';
import 'package:spigaa/data/updates/update_service.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/update_controller.dart';

Future<void> showUpdateDialog(BuildContext context, AppState state) async {
  final update = state.updateController;
  final manifest = update.manifest;
  if (manifest == null) return;

  appLog('showUpdateDialog: showing dialog, context=$context');
  await showDialog<void>(
    context: context,
    // Tapping the scrim must not discard an update the user is reviewing or
    // installing. Closing is only possible through the dialog's own actions.
    barrierDismissible: false,
    builder: (dialogContext) => _UpdateDialog(state: state, manifest: manifest),
  );
  appLog('showUpdateDialog: finished');
}

/// The update prompt. It stays open for the whole flow: permission request,
/// download progress, and the hand-off to the Android installer. The widgets
/// rebuild from [UpdateController] notifications so progress stays live.
class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog({required this.state, required this.manifest});

  final AppState state;
  final UpdateManifest manifest;

  @override
  Widget build(BuildContext context) {
    final update = state.updateController;
    final l10n = context.l10n;
    final apk =
        update.selectedApk ?? manifest.apkForAbi(UpdateService.defaultAbis);

    return ListenableBuilder(
      listenable: update,
      builder: (context, _) {
        final status = update.status;
        final flowActive =
            status == UpdateStatus.downloading ||
            status == UpdateStatus.installing;

        return PopScope(
          canPop: !flowActive,
          child: AlertDialog(
            title: Text(l10n.updateAvailableTitle),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.updateAvailableBody(
                      manifest.versionName,
                      apk.versionCode,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(l10n.updateDownloadSize(_formatBytes(apk.size))),
                  if ((manifest.notes ?? '').trim().isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      l10n.updateReleaseNotes,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(manifest.notes!.trim()),
                  ],
                  ..._statusContent(context, update, l10n),
                ],
              ),
            ),
            actions: _actions(context, update, l10n),
          ),
        );
      },
    );
  }

  List<Widget> _statusContent(
    BuildContext context,
    UpdateController update,
    AppLocalizations l10n,
  ) {
    final theme = Theme.of(context);
    switch (update.status) {
      case UpdateStatus.downloading:
        final progress = update.downloadProgress;
        return [
          const SizedBox(height: 16),
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 8),
          Text(
            progress == null
                ? l10n.updateDownloading
                : l10n.updateDownloadProgress(
                    (progress * 100).clamp(0, 100).round(),
                  ),
            style: theme.textTheme.bodySmall,
          ),
        ];
      case UpdateStatus.installing:
        return [
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(l10n.updateInstalling, style: theme.textTheme.bodySmall),
        ];
      case UpdateStatus.installPermissionRequired:
        return [
          const SizedBox(height: 16),
          Text(
            update.permissionIssue == InstallPermissionIssue.denied
                ? l10n.updatePermissionDenied
                : update.permissionIssue ==
                      InstallPermissionIssue.settingsUnavailable
                ? l10n.updatePermissionSettingsFailed
                : l10n.updatePermissionRequired,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ];
      case UpdateStatus.error:
        return [
          const SizedBox(height: 16),
          Text(
            _errorText(l10n, update.error),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ];
      default:
        return const [];
    }
  }

  List<Widget> _actions(
    BuildContext context,
    UpdateController update,
    AppLocalizations l10n,
  ) {
    final status = update.status;
    if (status == UpdateStatus.downloading) {
      return [
        OutlinedButton(
          onPressed: update.cancelDownload,
          child: Text(l10n.dialogCancel),
        ),
      ];
    }
    if (status == UpdateStatus.installing) {
      return const [];
    }
    if (status == UpdateStatus.installPermissionRequired) {
      return [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.updateLater),
        ),
        FilledButton.icon(
          onPressed: update.busy ? null : update.requestInstall,
          icon: const Icon(Icons.settings),
          label: Text(l10n.updateOpenSettings),
        ),
      ];
    }
    if (status == UpdateStatus.downloaded) {
      return [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.updateLater),
        ),
        FilledButton.icon(
          onPressed: update.busy ? null : update.requestInstall,
          icon: const Icon(Icons.install_mobile),
          label: Text(l10n.updateInstallButton),
        ),
      ];
    }
    if (status == UpdateStatus.error) {
      return [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.updateLater),
        ),
        FilledButton.icon(
          onPressed: () async {
            appLog('update_dialog: retry install pressed');
            await update.requestInstall();
          },
          icon: const Icon(Icons.refresh),
          label: Text(l10n.updateInstallNowButton),
        ),
      ];
    }
    return [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(l10n.updateLater),
      ),
      FilledButton(
        onPressed: () async {
          appLog('update_dialog: Install now pressed');
          // Keep the dialog open: requestInstall may open Android settings,
          // and the dialog reflects download progress and the install hand-off
          // when the user returns.
          await update.requestInstall();
        },
        child: Text(l10n.updateInstallNowButton),
      ),
    ];
  }

  String _errorText(AppLocalizations l10n, UpdateServiceError? error) {
    return switch (error) {
      UpdateServiceError.network => l10n.updateErrorNetwork,
      UpdateServiceError.invalidManifest => l10n.updateErrorInvalid,
      UpdateServiceError.checksum => l10n.updateErrorChecksum,
      UpdateServiceError.storage => l10n.updateErrorStorage,
      UpdateServiceError.installPermission => l10n.updatePermissionRequired,
      UpdateServiceError.installFailed => l10n.updateErrorInstall,
      _ => l10n.updateErrorGeneric,
    };
  }
}

String _formatBytes(int bytes) {
  const mb = 1024 * 1024;
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  const kb = 1024;
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(1)} KB';
  return '$bytes B';
}
