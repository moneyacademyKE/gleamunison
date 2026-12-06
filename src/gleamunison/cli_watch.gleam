//// `gleamunison watch <file.lisp>` — re-verify on every save.
////
//// Unison's `run>` watch expressions, adapted to our scratch-file workflow:
//// poll the file's mtime, and when it moves, re-run the verify pipeline and
//// print the result. The decision (poll) is separate from the action (verify)
//// so the decision is unit-testable with real files.

import gleam/io
import gleam/result
import gleamunison/time_ffi.{sleep}
import gleamunison/verify
import simplifile

pub type Poll {
  Changed(mtime: Int)
  Unchanged
  Missing
  /// The path exists as far as the code can tell, but could not be read:
  /// a permission change, an I/O error, a path through a non-directory.
  /// This is not evidence of deletion, so the loop must not claim one.
  Unreadable(reason: String)
}

/// One read of the file's mtime. `poll` and `mtime_or_zero` both ask this,
/// so the module reads the file's info in exactly one place.
fn file_mtime(path: String) -> Result(Int, simplifile.FileError) {
  simplifile.file_info(path)
  |> result.map(fn(info) { info.mtime_seconds })
}

/// One watch decision: has the file changed since `last_mtime`?
pub fn poll(path: String, last_mtime: Int) -> Poll {
  case file_mtime(path) {
    Error(simplifile.Enoent) -> Missing
    Error(error) -> Unreadable(simplifile.describe_error(error))
    Ok(mtime) ->
      case mtime > last_mtime {
        True -> Changed(mtime)
        False -> Unchanged
      }
  }
}

/// Watch loop: verify once, then re-verify on every mtime bump, forever.
pub fn command(path: String) -> Nil {
  io.println("watching " <> path <> " — Ctrl-C to stop")
  run_and_report(path)
  loop(path, mtime_or_zero(path))
}

fn loop(path: String, last_mtime: Int) -> Nil {
  sleep(500)
  case poll(path, last_mtime) {
    Changed(mtime) -> {
      run_and_report(path)
      loop(path, mtime)
    }
    Unchanged -> loop(path, last_mtime)
    Missing -> {
      io.println("watch: " <> path <> " was deleted — still watching")
      loop(path, last_mtime)
    }
    Unreadable(reason) -> {
      io.println(
        "watch: " <> path <> " is unreadable: " <> reason <> " — still watching",
      )
      loop(path, last_mtime)
    }
  }
}

fn run_and_report(path: String) -> Nil {
  case verify.verify_file(path) {
    Ok(msg) -> io.println("✓ " <> msg)
    Error(err) -> io.println("✗ " <> err)
  }
}

fn mtime_or_zero(path: String) -> Int {
  case file_mtime(path) {
    Ok(mtime) -> mtime
    Error(_) -> 0
  }
}

/// Help text for the CLI banner.
pub fn usage() -> String {
  "  watch <file.lisp> — re-verify the file on every save"
}
