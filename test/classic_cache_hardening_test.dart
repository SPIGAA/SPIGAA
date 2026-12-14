// Cache hardening tests for ClassicDataController's GET cache seam.
// Exercises the @visibleForTesting cache API without depending on the WebView.

import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic_errors.dart';
import 'package:student_portal/features/classic/classic_data_controller.dart';

void main() {
  group('ClassicDataController cache seam', () {
    late ClassicDataController controller;

    setUp(() {
      controller = ClassicDataController();
    });

    tearDown(() {
      controller.dispose();
    });

    test('containsJsfViewState returns true for HTML with ViewState input', () {
      const htmlWithViewState = '''
        <html>
          <input type="hidden" name="javax.faces.ViewState" value="j_id123" />
        </html>
      ''';
      const htmlWithoutViewState = '<html><body>No state here</body></html>';

      expect(
        ClassicDataController.containsJsfViewState(htmlWithViewState),
        isTrue,
      );
      expect(
        ClassicDataController.containsJsfViewState(htmlWithoutViewState),
        isFalse,
      );
    });

    test('isCacheableHtml is inverse of containsJsfViewState', () {
      const htmlWithViewState =
          '<input name="javax.faces.ViewState" value="x" />';
      const htmlWithoutViewState = '<div>Clean content</div>';

      expect(ClassicDataController.isCacheableHtml(htmlWithViewState), isFalse);
      expect(
        ClassicDataController.isCacheableHtml(htmlWithoutViewState),
        isTrue,
      );
      // Explicit inverse relationship
      expect(
        ClassicDataController.isCacheableHtml(htmlWithViewState),
        isNot(ClassicDataController.containsJsfViewState(htmlWithViewState)),
      );
      expect(
        ClassicDataController.isCacheableHtml(htmlWithoutViewState),
        isNot(ClassicDataController.containsJsfViewState(htmlWithoutViewState)),
      );
    });

    test('seedCacheForTest JSF entry -> cachedResponseFor returns null and entry is evicted', () async {
      const path = '/sigaa/test.jsf';
      const jsfHtml = '<input name="javax.faces.ViewState" value="j_id1" />';
      final at = DateTime.now();

      controller.seedCacheForTest(path, jsfHtml, at);
      expect(controller.hasCachedEntry(path), isTrue);

      final result = controller.cachedResponseFor(path, at);

      expect(result, isNull);
      expect(
        controller.hasCachedEntry(path),
        isFalse,
        reason: 'JSF entry should be evicted on access',
      );
    });

    test('seedCacheForTest fresh non-JSF entry -> cachedResponseFor returns it; entry remains', () async {
      const path = '/sigaa/portal.jsf';
      const cleanHtml = '<html><body>Clean portal page</body></html>';
      final at = DateTime.now();

      controller.seedCacheForTest(path, cleanHtml, at);
      expect(controller.hasCachedEntry(path), isTrue);

      final result = controller.cachedResponseFor(path, at);

      expect(result, cleanHtml);
      expect(
        controller.hasCachedEntry(path),
        isTrue,
        reason: 'Fresh non-JSF entry should remain cached',
      );
    });

    test('expired non-JSF entry -> cachedResponseFor returns null', () async {
      const path = '/sigaa/portal.jsf';
      const cleanHtml = '<html><body>Clean portal page</body></html>';
      final past = DateTime.now().subtract(
        const Duration(seconds: 120),
      ); // TTL is 60s

      controller.seedCacheForTest(path, cleanHtml, past);
      expect(controller.hasCachedEntry(path), isTrue);

      final result = controller.cachedResponseFor(path, DateTime.now());

      expect(result, isNull);
      expect(
        controller.hasCachedEntry(path),
        isFalse,
        reason: 'Expired entry should be evicted',
      );
    });

    test('invalidateCache removes a seeded entry', () async {
      const path = '/sigaa/portal.jsf';
      const cleanHtml = '<html><body>Clean portal page</body></html>';
      final at = DateTime.now();

      controller.seedCacheForTest(path, cleanHtml, at);
      expect(controller.hasCachedEntry(path), isTrue);

      controller.invalidateCache(path);

      expect(controller.hasCachedEntry(path), isFalse);
      expect(controller.cachedResponseFor(path, at), isNull);
    });

    test('portal session transition clears responses and gates requests', () async {
      const path = '/sigaa/portal.jsf';
      controller.seedCacheForTest(
        path,
        '<html>previous account</html>',
        DateTime.now(),
      );

      await controller.clearPortalCookies();

      expect(controller.hasCachedEntry(path), isFalse);
      expect(controller.portalSessionTrusted, isFalse);
      await expectLater(controller.get(path), throwsA(isA<ClassicNeedsRelinkException>()));
      controller.confirmExplicitRelink();
      expect(controller.portalSessionTrusted, isTrue);
    });

    test('cookie cleanup failure leaves portal requests untrusted', () async {
      controller.dispose();
      controller = ClassicDataController(
        clearCookies: () async => throw StateError('cleanup failed'),
      );
      controller.seedCacheForTest(
        '/sigaa/portal.jsf',
        '<html>previous account</html>',
        DateTime.now(),
      );

      expect(await controller.clearPortalCookies(), isFalse);
      expect(controller.hasCachedEntry('/sigaa/portal.jsf'), isFalse);
      await expectLater(
        controller.get('/sigaa/portal.jsf'),
        throwsA(isA<ClassicNeedsRelinkException>()),
      );
    });
  });
}
