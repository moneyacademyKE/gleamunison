//// `gleamunison replay <file.lisp> <def> <tape.json>` — re-run a definition
//// against a recorded transcript. Playback serves recorded op results; the
//// real handlers never run. Divergence (wrong ability, wrong op, exhausted
//// tape) fails loudly. Verification, not vibes: a clean replay proves the
//// run the tape records is the run the code performs.

import gleam/list
import gleam/result
import gleamunison/cli_result
import gleamunison/compile
import gleamunison/identity
import gleamunison/transcript
import gleamunison/transcript_json
import gleamunison/verify
import simplifile

@external(erlang, "gleamunison_ffi", "rescue")
fn ffi_rescue(f: fn() -> a) -> Result(a, String)

/// Bare module evaluation: no default ability handlers, so caller-installed
/// frames (recording wraps, playback, capability gates) are the whole stack.
@external(erlang, "gleamunison_repl_ffi", "eval_module_bare")
fn eval_module_bare(mod_name: String) -> Result(String, String)

pub fn command(args: List(String)) -> Result(Nil, #(Int, String)) {
  case args {
    [path, name, tape_path] ->
      case replay_from_file(path, name, tape_path) {
        Ok(val) ->
          cli_result.success_coded("replay verified: " <> name <> " = " <> val)
        // The code comes from the site that knew which failure this was; the
        // sentence keeps its existing "replay failed: " prefix.
        Error(#(code, message)) -> Error(#(code, "replay failed: " <> message))
      }
    _ ->
      Error(#(
        cli_result.refused,
        "usage: gleam run -- replay <file.lisp> <def-name> <tape.json>",
      ))
  }
}

/// Replay a definition against a tape file. The tape must carry raw values
/// (v2 format); an audit-only tape cannot drive a replay.
pub fn replay_from_file(
  path: String,
  name: String,
  tape_path: String,
) -> Result(String, #(Int, String)) {
  use tape_text <- result.try(case simplifile.read(tape_path) {
    Ok(t) -> Ok(t)
    Error(e) ->
      Error(#(
        cli_result.unresolvable,
        "replay: cannot read tape: " <> simplifile.describe_error(e),
      ))
  })
  // The tape was read: a malformed one is understood and declined.
  use tape <- result.try(
    transcript_json.from_json(tape_text)
    |> result.map_error(fn(err) { #(cli_result.refused, err) }),
  )
  case transcript.is_replayable(tape) {
    False ->
      Error(#(
        cli_result.refused,
        "replay: tape is audit-only (no raw values recorded)",
      ))
    True -> {
      use mod_name <- result.try(
        load_and_compile(path, name)
        |> result.map_error(fn(err) { #(cli_result.unresolvable, err) }),
      )
      case
        ffi_rescue(fn() {
          transcript.run_with_playback(tape, fn() { eval_module_bare(mod_name) })
        })
      {
        Error(reason) ->
          Error(#(cli_result.refused, "replay diverged from tape: " <> reason))
        Ok(Error(err)) ->
          Error(#(cli_result.refused, "replay runtime error: " <> err))
        Ok(Ok(val)) -> Ok(val)
      }
    }
  }
}

/// Load a file and compile the named definition. Only `define` forms are
/// processed: evaluating a stray expression at load time would call real
/// handlers outside any replay/recording frame, which is exactly the
/// accident this tool exists to prevent. The loader itself lives in
/// verify.load_defs_file — one loader, shared by every CLI that loads code.
/// Public because the test-side recording harness (test/replay_support.gleam)
/// shares this one name→module authority (bk-f850).
pub fn load_and_compile(path: String, name: String) -> Result(String, String) {
  use #(_cache, defs) <- result.try(verify.load_defs_file(path))
  case list.any(defs, fn(pair) { pair.0 == name }) {
    False -> Error("replay: no definition named " <> name <> " in " <> path)
    True -> Ok(compile.module_name_for(identity.name_ref(name)))
  }
}
