// Where the app's SQLite files live (PS-15).
//
// sqflite's `getDatabasesPath()` is the app's Documents folder on iOS. The app
// sets UIFileSharingEnabled (the automatic backups are meant to be visible in
// the Files app), so the whole health database was visible and copyable
// there too. On iOS the databases now live in Library/Application Support,
// which the Files app never shows. Android keeps `getDatabasesPath()`: it is
// already app-private.
//
// EVERY place that builds a database path goes through [appDatabasesDir], so
// the one-time move below has always finished before anything opens a file.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' show getDatabasesPath;

import 'db.dart' show LocalDb;

/// The SQLite sidecars that belong to a database file and must move with it.
/// A -wal left behind holds committed transactions the main file does not;
/// one left beside a different file corrupts it.
const List<String> kSqliteSidecarSuffixes = ['-wal', '-shm', '-journal'];

/// Test seam: forces the iOS branch (or the other one) on a desktop host.
@visibleForTesting
bool? debugUseIosDatabaseLocation;

Future<String>? _resolved;

/// The directory every app database lives in. On iOS this is Application
/// Support, and the first call moves an existing database out of Documents
/// before returning (see [migrateDatabaseFiles]). Elsewhere it is
/// `getDatabasesPath()`, unchanged.
Future<String> appDatabasesDir() {
  final useIos = debugUseIosDatabaseLocation ?? Platform.isIOS;
  if (!useIos) return getDatabasesPath();
  return _resolved ??= _resolveIos().catchError((Object e) {
    // A failed resolve must not stick: the next open tries again.
    _resolved = null;
    throw e;
  });
}

/// Forget the resolved directory, so the next [appDatabasesDir] runs the
/// move again (tests point path_provider at a new temp tree each time).
@visibleForTesting
void debugResetAppDatabasesDir() => _resolved = null;

Future<String> _resolveIos() async {
  final support = await getApplicationSupportDirectory();
  final target = p.join(support.path, 'databases');
  await Directory(target).create(recursive: true);
  final legacy = await getDatabasesPath();
  final name = LocalDb.dbName;
  final report = await migrateDatabaseFiles(
    from: legacy,
    to: target,
    dbName: name,
  );
  if (report.keptBecauseTargetExists.isNotEmpty) {
    debugPrint('[db-location] legacy database files retained');
  }
  // A partial move may have separated the WAL from its main file.
  // Never open either location until the group is complete.
  if (!p.equals(legacy, target) &&
      await File(p.join(legacy, name)).exists() &&
      !await File(p.join(target, name)).exists()) {
    throw const FileSystemException('Database migration incomplete');
  }
  return target;
}

/// What [migrateDatabaseFiles] did: the files it moved, and the ones it left
/// where they were because the target already existed.
class DatabaseMoveReport {
  DatabaseMoveReport(this.moved, this.keptBecauseTargetExists, this.log);
  final List<String> moved;
  final List<String> keptBecauseTargetExists;
  final List<String> log;
}

/// Move [dbName] (and every quarantined `$dbName.unopenable-*` copy the
/// rebuild path left) plus their -wal/-shm/-journal sidecars from [from] to
/// [to].
///
/// - Idempotent: nothing in [from] means nothing to do.
/// - Never overwrites: a database whose main file already exists in [to] is
///   left in [from] untouched, sidecars included, and logged. Its sidecars
///   must not join a different main file.
/// - Crash-safe: each file is a rename on the same volume. Sidecars move
///   before the main file, so a crash part-way leaves the main file in [from]
///   and the next launch finishes the group (a sidecar that already reached
///   [to] is not moved again). Only once every sidecar is in [to] does the
///   main file follow; until then [to] has no main file and nothing opens
///   there with half a journal.
/// - Never stuck: a sidecar in BOTH folders while the main file is still in
///   [from] means the one in [to] is an orphan (its main file never
///   arrived). It is renamed to `<name>.orphan-<ms>` and the group moves, so
///   no launch fails on it forever.
/// - Never deletes: a rename that fails falls back to copy, and the source
///   is removed only after the copy is complete and flushed.
Future<DatabaseMoveReport> migrateDatabaseFiles({
  required String from,
  required String to,
  required String dbName,
}) async {
  final moved = <String>[];
  final kept = <String>[];
  final log = <String>[];
  if (p.equals(p.normalize(from), p.normalize(to))) {
    return DatabaseMoveReport(moved, kept, log);
  }
  final src = Directory(from);
  if (!await src.exists()) return DatabaseMoveReport(moved, kept, log);

  // The main database plus any quarantined copy: both are the user's data.
  final mains = <String>{};
  await for (final e in src.list(followLinks: false)) {
    final name = p.basename(e.path);
    final isQuarantine = name.startsWith('$dbName.unopenable-');
    if (e is! File) continue;
    if (name != dbName && !isQuarantine) continue;
    final base = kSqliteSidecarSuffixes.fold<String>(
      name,
      (n, s) => n.endsWith(s) ? n.substring(0, n.length - s.length) : n,
    );
    mains.add(base);
  }
  if (mains.isEmpty) return DatabaseMoveReport(moved, kept, log);
  await Directory(to).create(recursive: true);

  for (final base in mains.toList()..sort()) {
    final targetMain = File(p.join(to, base));
    if (await targetMain.exists()) {
      // Something already lives there. Which copy is newer is not ours to
      // guess, so neither is touched.
      kept.add(base);
      log.add('kept $base in place: a database of that name already exists '
          'in the new folder');
      continue;
    }
    var groupOk = true;
    final mainInLegacy = await File(p.join(from, base)).exists();
    for (final suffix in kSqliteSidecarSuffixes) {
      final source = File(p.join(from, '$base$suffix'));
      if (!await source.exists()) continue;
      final dest = File(p.join(to, '$base$suffix'));
      if (await dest.exists()) {
        // Left by an earlier move that stopped before its main file. It is
        // this database's sidecar only if the source is gone; with both
        // present, the one in [to] has no main file beside it and the main
        // file is still in [from] with its own sidecar. Stopping here would
        // fail every launch for good, so the orphan in [to] is set aside
        // under a new name (kept, never deleted) and the group moves.
        if (!mainInLegacy || !await _setAsideOrphan(dest, log)) {
          groupOk = false;
          log.add('kept $base in place: $base$suffix exists in both folders');
          break;
        }
      }
      if (!await _moveFile(source, dest, log)) {
        groupOk = false;
        break;
      }
      moved.add('$base$suffix');
    }
    if (!groupOk) {
      kept.add(base);
      continue;
    }
    final mainSource = File(p.join(from, base));
    if (await mainSource.exists()) {
      if (await _moveFile(mainSource, targetMain, log)) {
        moved.add(base);
      } else {
        kept.add(base);
      }
    }
  }
  if (moved.isNotEmpty) log.add('moved ${moved.join(', ')}');
  return DatabaseMoveReport(moved, kept, log);
}

/// Renames [orphan] to `<name>.orphan-<ms>` in its folder. False if that
/// fails; nothing is deleted either way.
Future<bool> _setAsideOrphan(File orphan, List<String> log) async {
  final name = p.basename(orphan.path);
  final aside = '${orphan.path}.orphan-${DateTime.now().millisecondsSinceEpoch}';
  try {
    await orphan.rename(aside);
    log.add('set aside $name without its main file as ${p.basename(aside)}');
    return true;
  } on FileSystemException {
    return false;
  }
}

/// Rename, or copy then delete. Never leaves [dest] half-written under its
/// real name, and never deletes [source] before [dest] is complete.
Future<bool> _moveFile(File source, File dest, List<String> log) async {
  try {
    await source.rename(dest.path);
    return true;
  } on FileSystemException catch (e) {
    log.add('rename of ${p.basename(source.path)} failed (${e.message}); '
        'copying');
  }
  final partial = File('${dest.path}.moving');
  try {
    if (await partial.exists()) await partial.delete();
    await source.copy(partial.path);
    if (await partial.length() != await source.length()) {
      throw const FileSystemException('copy is incomplete');
    }
    await partial.rename(dest.path);
  } catch (e) {
    log.add('database copy failed; left in place');
    try {
      if (await partial.exists()) await partial.delete();
    } catch (_) {}
    return false;
  }
  try {
    await source.delete();
  } catch (e) {
    // The data is safe in both places; the stale source is the lesser harm.
    log.add('could not remove old database file');
  }
  return true;
}
