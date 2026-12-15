import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/data/updates/update_service.dart';
import 'package:spigaa/state/app_state.dart';
import 'package:spigaa/state/update_controller.dart';
import 'package:spigaa/features/profile/update_dialog.dart';

class UpdateCard extends StatelessWidget {
  const UpdateCard({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final update = state.updateController;
    if (!update.supported) return const SizedBox.shrink();

    final l10n = context.l10n;
    final theme = Theme.of(context);
    final installed = update.installed;
    final status = update.status;

    final subtitle = switch (status) {
      UpdateStatus.checking => l10n.updateChecking,
      UpdateStatus.upToDate => l10n.updateUpToDate,
      UpdateStatus.available when update.manifest != null =>
        l10n.updateAvailableVersion(update.manifest!.versionName),
      UpdateStatus.downloading => l10n.updateDownloading,
      UpdateStatus.downloaded ||
      UpdateStatus.installing => l10n.updateInstallReady,
      UpdateStatus.installPermissionRequired => l10n.updatePermissionRequired,
      UpdateStatus.error => _errorText(l10n, update.error),
      _ =>
        installed == null
            ? l10n.updateCurrentVersionUnknown
            : l10n.updateCurrentVersion(
                installed.versionName,
                installed.versionCode,
              ),
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.updateTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(subtitle, style: theme.textTheme.bodyMedium),
            if (installed != null) ...[
              const SizedBox(height: 4),
              Text(
                l10n.updateCurrentVersion(
                  installed.versionName,
                  installed.versionCode,
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (status == UpdateStatus.downloading) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: update.downloadProgress),
              const SizedBox(height: 8),
              Text(
                update.downloadProgress == null
                    ? l10n.updateDownloading
                    : l10n.updateDownloadProgress(
                        (update.downloadProgress! * 100).clamp(0, 100).round(),
                      ),
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (status == UpdateStatus.available)
                  FilledButton.icon(
                    onPressed: () => showUpdateDialog(context, state),
                    icon: const Icon(Icons.system_update),
                    label: Text(l10n.updateReviewButton),
                  ),
                if (status == UpdateStatus.installPermissionRequired)
                  FilledButton.icon(
                    onPressed: update.requestInstall,
                    icon: const Icon(Icons.settings),
                    label: Text(l10n.updateOpenSettings),
                  ),
                if (status == UpdateStatus.downloaded)
                  FilledButton.icon(
                    onPressed: update.busy ? null : update.requestInstall,
                    icon: const Icon(Icons.install_mobile),
                    label: Text(l10n.updateInstallButton),
                  ),
                if (status == UpdateStatus.downloading)
                  OutlinedButton(
                    onPressed: update.cancelDownload,
                    child: Text(l10n.dialogCancel),
                  ),
                OutlinedButton.icon(
                  onPressed: update.busy
                      ? null
                      : () => update.check(manual: true),
                  icon: update.status == UpdateStatus.checking
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                  label: Text(l10n.updateCheckButton),
                ),
              ],
            ),
            if (kDebugMode && update.errorDetail != null) ...[
              const SizedBox(height: 8),
              Text(
                update.errorDetail!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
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
