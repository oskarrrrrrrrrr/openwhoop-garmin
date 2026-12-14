import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openstrap_edge/sync/file_log.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Documents and Application Support apart, as on iOS, each answering late.
class _SlowPaths extends PathProviderPlatform {
  _SlowPaths(this.docs, this.support);
  final String docs;
  final String support;
  @override
  Future<String?> getApplicationDocumentsPath() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return docs;
  }

  @override
  Future<String?> getApplicationSupportPath() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return support;
  }
}

void main() {
  test('lines written while the log dir resolves are not dropped; an old log '
      'in Documents moves to Application Support (PS-15)', () async {
    final root = await Directory.systemTemp.createTemp('openstrap_filelog_');
    addTearDown(() => root.delete(recursive: true));
    final docs = await Directory('${root.path}/Documents').create();
    final support = '${root.path}/Application Support';
    // What an older build left in the Files-visible folder.
    await File('${docs.path}/openstrap_sync.log').writeAsString('old 0\n');
    await File('${docs.path}/openstrap_sync.log.1').writeAsString('older\n');
    PathProviderPlatform.instance = _SlowPaths(docs.path, support);

    await Future.wait([for (var i = 0; i < 20; i++) FileLog.write('line $i')]);

    expect(await FileLog.path(), '$support/openstrap_sync.log');
    final lines = await File('$support/openstrap_sync.log').readAsLines();
    expect(lines, ['old 0', for (var i = 0; i < 20; i++) 'line $i']);
    expect(await File('$support/openstrap_sync.log.1').readAsString(),
        'older\n');
    expect(docs.listSync(), isEmpty);
  });
}
