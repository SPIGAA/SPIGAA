import 'package:material_ui/material_ui.dart';

import 'package:spigaa/app/l10n.dart';
import 'package:spigaa/models.dart';

/// Card listing the account details (user, enrolment, course, term).
class AccountCard extends StatelessWidget {
  const AccountCard({
    super.key,
    required this.userProfile,
    required this.enrollment,
  });

  final UserProfile? userProfile;
  final Enrollment? enrollment;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mat = enrollment;

    return Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.person),
            title: Text(l10n.labelUser),
            trailing: Text(userProfile?.username ?? '—'),
          ),
          if (mat != null) ...[
            ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: Text(l10n.labelEnrollment),
              trailing: Text(mat.enrollmentNumber.toString()),
            ),
            ListTile(
              leading: const Icon(Icons.school_outlined),
              title: Text(l10n.labelCourse),
              subtitle: Text(mat.course),
            ),
            ListTile(
              leading: const Icon(Icons.calendar_month_outlined),
              title: Text(l10n.labelPeriod),
              trailing: Text('${mat.year}.${mat.term}'),
            ),
          ],
        ],
      ),
    );
  }
}
