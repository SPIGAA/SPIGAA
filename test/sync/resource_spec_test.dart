// Tests for the Tier 1 resource registry (plan §1.1, §1.3, §7.1).

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/sync/resource_spec.dart';

void main() {
  group('ResourceCatalog', () {
    test('declares every Tier 1 resource exactly once', () {
      final ids = ResourceCatalog.tier1.map((spec) => spec.id).toList();
      expect(ids.toSet(), hasLength(ids.length));
      expect(
        ids,
        containsAll(<String>[
          'profile',
          'enrollments',
          'schedule',
          'courses',
          'grades',
          'attendance',
          'portal_news',
          'activities',
          'academic_summary',
        ]),
      );
    });

    test('each codec writes under its own resource id', () {
      for (final spec in ResourceCatalog.tier1) {
        expect(spec.codec.resource, spec.id);
      }
    });

    test('keeps the plan time policies distinct from retention', () {
      expect(ResourceCatalog.profile.softTtl, const Duration(days: 7));
      expect(ResourceCatalog.profile.maxTrustedAge, const Duration(days: 30));
      expect(ResourceCatalog.enrollments.softTtl, const Duration(hours: 24));
      expect(ResourceCatalog.schedule.softTtl, const Duration(hours: 12));
      expect(ResourceCatalog.courses.softTtl, const Duration(hours: 6));
      expect(ResourceCatalog.grades.softTtl, const Duration(minutes: 30));
      expect(ResourceCatalog.grades.maxTrustedAge, const Duration(days: 14));
      expect(ResourceCatalog.attendance.softTtl, const Duration(minutes: 30));
      expect(
        ResourceCatalog.academicSummary.softTtl,
        const Duration(hours: 24),
      );
      expect(ResourceCatalog.portalNews.softTtl, const Duration(minutes: 30));
      expect(ResourceCatalog.activities.softTtl, const Duration(minutes: 15));
    });

    test('orders dependencies before dependents and keeps input order', () {
      final ordered = ResourceCatalog.orderByDependencies(
        <ResourceSpec<Object?>>[
          ResourceCatalog.attendance,
          ResourceCatalog.grades,
          ResourceCatalog.schedule,
          ResourceCatalog.courses,
          ResourceCatalog.enrollments,
          ResourceCatalog.profile,
        ],
      );
      final positions = <String, int>{
        for (var i = 0; i < ordered.length; i++) ordered[i].id: i,
      };
      for (final spec in ordered) {
        for (final dependency in spec.dependencies) {
          final dependencyPosition = positions[dependency];
          if (dependencyPosition == null) continue;
          expect(
            dependencyPosition,
            lessThan(positions[spec.id]!),
            reason: '${spec.id} must follow $dependency',
          );
        }
      }
    });

    test('byId returns the declared spec and null otherwise', () {
      expect(ResourceCatalog.byId('grades'), same(ResourceCatalog.grades));
      expect(ResourceCatalog.byId('lessons'), isNull);
    });
  });
}
