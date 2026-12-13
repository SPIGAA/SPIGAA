// Attachment download flow: chip → ClassicApi (fake source) → saved file →
// system viewer. The storage/viewer seams hold an in-memory map, so no
// platform channels or real I/O run inside the widget-test zone.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:student_portal/data/classic/classic.dart';
import 'package:student_portal/features/classic/attachment_downloader.dart';
import 'package:student_portal/features/courses/attachment_chip.dart';
import 'package:student_portal/models.dart';

import 'classic_fixtures.dart';
import 'localized_app.dart';

/// Fake whose byte responses wait on [gate] — lets a test observe the
/// chip's busy state.
class SlowFakeSource extends FakeClassicSource {
  final gate = Completer<void>();

  @override
  Future<Uint8List> postBytes(Uri action, Map<String, String> fields) async {
    await gate.future;
    return super.postBytes(action, fields);
  }
}

final attachmentFile = Attachment(
  name: 'synthetic-attachment.pdf',
  command: JsfForm(
    action: Uri.parse(
      'https://sigaa.ifsc.edu.br/sigaa/ensino/turma/aula_virtual.jsf',
    ),
    fields: const {'javax.faces.ViewState': 'j_id9'},
  ),
);

void main() {
  final pdfBytes = Uint8List.fromList('%PDF-1.4 conteúdo de teste'.codeUnits);
  late Directory tempDir;
  late Map<String, List<int>> saved;
  late Map<String, List<int>> published;
  late int publishCount;
  late String? opened;
  late AttachmentOpenResult openForm;
  late bool publishFails;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('anexo_test');
    saved = {};
    published = {};
    publishCount = 0;
    opened = null;
    openForm = AttachmentOpenResult.opened;
    publishFails = false;
    AttachmentDownloader.prepare = (name) async => '${tempDir.path}/$name';
    AttachmentDownloader.read = (path) async {
      final bytes = saved[path];
      return bytes == null ? null : (path: path, bytes: bytes);
    };
    AttachmentDownloader.write = (path, bytes) async {
      saved[path] = bytes;
    };
    AttachmentDownloader.publish = (name, bytes) async {
      publishCount++;
      if (publishFails) throw Exception('MediaStore unavailable');
      published[name] = bytes;
    };
    AttachmentDownloader.open = (path) async {
      opened = path;
      return openForm;
    };
  });

  group('sanitizeAttachmentName', () {
    test('strips path separators and hidden-file tricks', () {
      expect(
        sanitizeAttachmentName('a/b\\c:d*e?f"g<h>i|j'),
        'a_b_c_d_e_f_g_h_i_j',
      );
      expect(sanitizeAttachmentName('  ..planilha.xlsx'), 'planilha.xlsx');
      expect(sanitizeAttachmentName('   '), 'attachment');
      expect(
        sanitizeAttachmentName('Relatório final.pdf'),
        'Relatório final.pdf',
      );
    });
  });

  group('sniffedMate', () {
    test('finds the copy that gained an extension', () {
      expect(
        sniffedMate('/d/relatorio', ['relatorio.pdf', 'outros.txt']),
        'relatorio.pdf',
      );
      expect(sniffedMate('/d/relatorio', ['relatorios.pdf']), isNull);
      expect(sniffedMate('/d/relatorio.pdf', ['relatorio.pdf']), isNull);
    });
  });

  group('guessAttachmentExtension', () {
    Uint8List bytes(List<int> sig, [int pad = 0]) =>
        Uint8List.fromList([...sig, ...List.filled(pad, 0)]);

    test('recognizes common document signatures', () {
      expect(
        guessAttachmentExtension(bytes([0x25, 0x50, 0x44, 0x46])),
        'pdf',
      ); // %PDF
      expect(guessAttachmentExtension(bytes([0x89, 0x50, 0x4E, 0x47])), 'png');
      expect(guessAttachmentExtension(bytes([0xFF, 0xD8, 0xFF])), 'jpg');
      expect(guessAttachmentExtension(bytes([0x47, 0x49, 0x46, 0x38])), 'gif');
      expect(guessAttachmentExtension(bytes([0x50, 0x4B])), 'zip');
      expect(
        guessAttachmentExtension(
          bytes([0, 0, 0, 0, 0, 0, 0, 0, 0x66, 0x74, 0x79, 0x70]),
        ),
        'mp4',
      );
      expect(guessAttachmentExtension(bytes([1, 2, 3, 4])), isNull);
      expect(guessAttachmentExtension(Uint8List(0)), isNull);
    });
  });

  group('AttachmentChip', () {
    FakeClassicSource fakeComBytes() =>
        FakeClassicSource()
          ..onPostBytes('/sigaa/ensino/turma/aula_virtual.jsf', pdfBytes);

    testWidgets('downloads the file and offers an explicit open action', (
      tester,
    ) async {
      final api = ClassicApi(fakeComBytes());
      await pumpLocalized(
        tester,
        Scaffold(
          body: AttachmentChip(api: api, attachment: attachmentFile, runner: testRunner()),
        ),
      );

      await tester.tap(find.text('synthetic-attachment.pdf'));
      await tester.pumpAndSettle();

      expect(opened, isNull);
      expect(saved, {'${tempDir.path}/synthetic-attachment.pdf': pdfBytes});
      expect(published, {'synthetic-attachment.pdf': pdfBytes});
      expect(publishCount, 1);
      expect(
        find.text('Download concluído: synthetic-attachment.pdf.'),
        findsOneWidget,
      );
      expect(find.text('Abrir'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();
      expect(opened!.split('/').last, 'synthetic-attachment.pdf');
      expect(saved[opened], pdfBytes);
      expect(
        find.text('Não foi possível abrir o arquivo baixado.'),
        findsNothing,
      );
    });

    testWidgets('shows the busy spinner while the download runs', (
      tester,
    ) async {
      final fake = SlowFakeSource()
        ..onPostBytes('/sigaa/ensino/turma/aula_virtual.jsf', pdfBytes);
      final api = ClassicApi(fake);
      await pumpLocalized(
        tester,
        Scaffold(
          body: AttachmentChip(api: api, attachment: attachmentFile, runner: testRunner()),
        ),
      );

      await tester.tap(find.text('synthetic-attachment.pdf'));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      fake.gate.complete();
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(saved.values.single, pdfBytes);
      expect(opened, isNull);
    });

    testWidgets('a viewer that refuses the file raises the l10n message', (
      tester,
    ) async {
      openForm = AttachmentOpenResult.failed;
      final api = ClassicApi(fakeComBytes());
      await pumpLocalized(
        tester,
        Scaffold(
          body: AttachmentChip(api: api, attachment: attachmentFile, runner: testRunner()),
        ),
      );

      await tester.tap(find.text('synthetic-attachment.pdf'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      expect(
        find.text('Não foi possível abrir o arquivo baixado.'),
        findsOneWidget,
      );
    });

    testWidgets('a device with no reader says so and points at Downloads', (
      tester,
    ) async {
      openForm = AttachmentOpenResult.noHandlerAvailable;
      final api = ClassicApi(fakeComBytes());
      await pumpLocalized(
        tester,
        Scaffold(
          body: AttachmentChip(api: api, attachment: attachmentFile, runner: testRunner()),
        ),
      );

      await tester.tap(find.text('synthetic-attachment.pdf'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Arquivo salvo na pasta Downloads, mas nenhum app do aparelho '
          'pode abrir PDF. Instale um leitor e tente novamente.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('no reader and a failed Downloads save still explains', (
      tester,
    ) async {
      openForm = AttachmentOpenResult.noHandlerAvailable;
      publishFails = true;
      final api = ClassicApi(fakeComBytes());
      await pumpLocalized(
        tester,
        Scaffold(
          body: AttachmentChip(api: api, attachment: attachmentFile, runner: testRunner()),
        ),
      );

      await tester.tap(find.text('synthetic-attachment.pdf'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Nenhum app do aparelho pode abrir PDF. '
          'Instale um leitor e tente novamente.',
        ),
        findsOneWidget,
      );
      expect(published, isEmpty);
      expect(opened, isNotNull); // the private twin still got the open attempt
    });

    testWidgets('a second tap reuses the saved copy (no re-download)', (
      tester,
    ) async {
      final fake = fakeComBytes();
      final api = ClassicApi(fake);
      await pumpLocalized(
        tester,
        Scaffold(
          body: AttachmentChip(api: api, attachment: attachmentFile, runner: testRunner()),
        ),
      );

      await tester.tap(find.text('synthetic-attachment.pdf'));
      await tester.pumpAndSettle();
      expect(opened, isNull);
      final existingFiles = Map<String, List<int>>.from(saved);

      await tester.tap(find.text('synthetic-attachment.pdf'));
      await tester.pumpAndSettle();

      expect(opened, isNull);
      expect(fake.log.where((l) => l.startsWith('POST_BYTES')), hasLength(1));
      expect(saved, hasLength(1));
      expect(saved, existingFiles);
      expect(publishCount, 1); // the Downloads copy is never duplicated
    });

    testWidgets('name-only attachments render as a plain label', (
      tester,
    ) async {
      final api = ClassicApi(FakeClassicSource());
      const nameOnlyAttachment = Attachment(name: 'Synthetic resource');
      await pumpLocalized(
        tester,
        Scaffold(
          body: AttachmentChip(api: api, attachment: nameOnlyAttachment, runner: testRunner()),
        ),
      );

      expect(find.byType(ActionChip), findsNothing);
      expect(find.byType(Chip), findsOneWidget);
      expect(find.text('Synthetic resource'), findsOneWidget);
    });
  });
}
