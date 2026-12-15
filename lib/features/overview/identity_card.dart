import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/models.dart';
import 'package:spigaa/features/overview/info_row.dart';

/// Card showing the signed-in student's identity and enrolment details.
class IdentityCard extends StatelessWidget {
  const IdentityCard({
    super.key,
    required this.userProfile,
    required this.enrollment,
  });

  final UserProfile? userProfile;
  final Enrollment? enrollment;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final mat = enrollment;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              userProfile?.fullName ?? '—',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              userProfile?.email ?? '',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const Divider(height: 24),
            InfoRow(
              l10n.labelEnrollment,
              mat?.enrollmentNumber.toString() ?? '—',
            ),
            InfoRow(l10n.labelCourse, mat?.course ?? '—'),
            InfoRow(
              l10n.labelPeriod,
              mat == null ? '—' : '${mat.year}.${mat.term}',
            ),
          ],
        ),
      ),
    );
  }
}
