import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the package ships only the basic map, never the published design', () {
    final styles = Directory('assets')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList();
    expect(styles, hasLength(5));
    for (final file in styles) {
      final style = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      expect(style['layers'], hasLength(lessThanOrEqualTo(8)),
          reason: file.path);
      expect(file.lengthSync(), lessThan(8000), reason: file.path);
    }
  });
}
