import 'package:flutter_test/flutter_test.dart';
import 'package:pars_gui/services/pass_entry_parser.dart';

void main() {
  group('PassEntryParser', () {
    test('uses the first line as password', () {
      final content = PassEntryParser.parse('hunter2');

      expect(content.password, 'hunter2');
      expect(content.fields, isEmpty);
      expect(content.rawNotes, isEmpty);
    });

    test('parses common metadata fields after first line', () {
      final content = PassEntryParser.parse(
        'hunter2\nusername: alice\nurl: https://github.com\nemail: alice@example.com',
      );

      expect(content.password, 'hunter2');
      expect(content.fieldValue('username'), 'alice');
      expect(content.fieldValue('url'), 'https://github.com');
      expect(content.fieldValue('email'), 'alice@example.com');
      expect(content.rawNotes, isEmpty);
    });

    test(
      'all editable fields and both Android spellings round-trip as metadata',
      () {
        final keys = [...PassEntryParser.fieldKeys, 'android_package'];
        expect(
          keys,
          containsAll(['service', 'android-package', 'login', 'url']),
        );
        final content = PassEntryParser.parse(
          ['secret', for (final key in keys) '$key: value'].join('\n'),
        );
        expect(content.fields.map((field) => field.key), keys);
        expect(content.rawNotes, isEmpty);
      },
    );

    test('preserves unknown metadata as raw notes', () {
      final content = PassEntryParser.parse(
        'hunter2\nsecurity question answer\nproject=demo',
      );

      expect(content.password, 'hunter2');
      expect(content.fields, isEmpty);
      expect(content.rawNotes, 'security question answer\nproject=demo');
    });

    test('keeps mixed known and unknown lines', () {
      final content = PassEntryParser.parse(
        'hunter2\nlogin: alice\ncreated by hand\nwebsite: https://example.com',
      );

      expect(content.fieldValue('login'), 'alice');
      expect(content.fieldValue('website'), 'https://example.com');
      expect(content.rawNotes, 'created by hand');
    });

    test('matches Rust core parser edge cases', () {
      final content = PassEntryParser.parse(
        'hunter2\r\n USERNAME :  alice  \r\nusername:\r\nunknown: value\r\n\r\nnote: keep',
      );

      expect(content.password, 'hunter2');
      expect(content.fieldValue('username'), 'alice');
      expect(content.fieldValue('note'), 'keep');
      expect(content.rawNotes, 'username:\nunknown: value');
    });
  });
}
