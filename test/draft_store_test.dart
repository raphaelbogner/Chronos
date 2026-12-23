import 'dart:convert';
import 'dart:io';

import 'package:chronos/services/draft_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory folder;
  late DraftStore store;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('chronos_store');
    store = DraftStore(File('${folder.path}/neu/stand.dat'));
  });
  tearDown(() => folder.deleteSync(recursive: true));

  test('keeps the last state and removes it', () {
    expect(store.read(), isNull);
    store.write({'titel': 'Gehaltsgespräch'});
    store.write({'titel': 'Jahresgespräch'});
    expect(store.read(), {'titel': 'Jahresgespräch'});
    expect(store.file.parent.listSync(), hasLength(1));
    store.delete();
    store.delete();
    expect(store.read(), isNull);
  });

  test('is not readable as plain text on Windows', () {
    store.write({'titel': 'Gehaltsrunde'});
    expect(latin1.decode(store.file.readAsBytesSync()), isNot(contains('Gehaltsrunde')));
  }, skip: !Platform.isWindows);

  test('a damaged file counts as no state', () {
    store.write({'a': 1});
    store.file.writeAsStringSync('kaputt');
    expect(store.read(), isNull);
  });
}
