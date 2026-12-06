import gleam/string
import gleamunison/cli_watch.{Changed, Missing, Unchanged, Unreadable}
import gleeunit/should
import simplifile

pub fn poll_detects_change_test() {
  let path = "/tmp/watch_poll_test.lisp"
  let assert Ok(Nil) = simplifile.write(path, "(define a 1)\n")
  // Never seen before: mtime 0 → Changed with the file's real mtime.
  let assert Changed(mtime) = cli_watch.poll(path, 0)
  let assert True = mtime > 0
  // Same mtime: unchanged.
  let assert Unchanged = cli_watch.poll(path, mtime)
  simplifile.delete(path)
}

pub fn poll_missing_file_test() {
  let assert Missing = cli_watch.poll("/tmp/watch_poll_nonexistent_xyz", 0)
}

/// A failure that is not "not found" is not a deletion. A path *under* a
/// regular file fails with ENOTDIR, which the watcher must report as
/// unreadable rather than claiming the file was deleted.
pub fn poll_unreadable_path_is_not_a_deletion_test() {
  let regular = "/tmp/watch_poll_regular_file"
  let assert Ok(Nil) = simplifile.write(regular, "not a directory\n")
  let assert Unreadable(reason) = cli_watch.poll(regular <> "/child.lisp", 0)
  string.contains(reason, "Not a directory") |> should.be_true
  simplifile.delete(regular)
}
