// Moving private files out of Documents (PS-15).
//
// iOS shows the app's Documents folder in the Files app (UIFileSharingEnabled
// stays on: the automatic backups are meant to be found there). Files that
// hold health data the user never chose to export — the Garmin day cache,
// coach chats, the sync log — now live in Application Support, and older
// builds' copies in Documents are moved there once.

import 'dart:io';

/// Moves [legacy] to [target] when [legacy] exists.
///
/// Rename first; if that fails (another volume), copy to a temp sibling,
/// rename that into place and only then delete [legacy]. When [target]
/// already exists it wins and [legacy] is deleted: callers only ever write
/// [target] after this move ran, so the copy in Documents is the older one.
/// Throws on failure, with [legacy] left in place.
Future<void> moveLegacyFile(File legacy, File target) async {
  if (!await legacy.exists()) return;
  if (await target.exists()) {
    await legacy.delete();
    return;
  }
  await target.parent.create(recursive: true);
  try {
    await legacy.rename(target.path);
    return;
  } on FileSystemException {
    // Fall through to copy + delete.
  }
  final partial = File('${target.path}.moving');
  try {
    await legacy.copy(partial.path);
    await partial.rename(target.path);
  } catch (_) {
    try {
      if (await partial.exists()) await partial.delete();
    } catch (_) {}
    rethrow;
  }
  await legacy.delete();
}
