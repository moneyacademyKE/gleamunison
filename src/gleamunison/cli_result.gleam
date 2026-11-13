//// One process-exit boundary for command results. Domain code returns data;
//// only the CLI decides whether the process has succeeded.
////
//// Exit codes are a contract a script reads: 0 success, 1 refused (the
//// command understood the request and declined it), 2 could-not-resolve (the
//// request named something absent). Errors go to stderr so stdout carries
//// only the result.

import gleam/io
import gleam/result

/// Exit the process with the failure code and no message of its own: the caller
/// has already said why. This is the raw form of `fail` below, for the commands
/// that print their own diagnostic first.
@external(erlang, "gleamunison_ffi", "halt_failure")
pub fn halt_failure() -> Nil

@external(erlang, "gleamunison_ffi", "halt_failure_code")
fn halt_failure_code(code: Int) -> Nil

pub const refused = 1

pub const unresolvable = 2

/// The constructor for a could-not-resolve failure: the request named
/// something absent. Owning the pairing here is what keeps an exit-code
/// renumber or a boundary change (logging, telemetry) a one-site edit
/// instead of a 16-site hunt.
pub fn unresolvable_error(message: String) -> #(Int, String) {
  #(unresolvable, message)
}

/// The constructor twin for refusals: the command understood the request
/// and declined it. Same ownership argument as `unresolvable_error`.
pub fn refused_error(message: String) -> #(Int, String) {
  #(refused, message)
}

pub fn finish(result: Result(Nil, String)) -> Nil {
  case result {
    Ok(Nil) -> Nil
    Error(message) -> fail(message)
  }
}

/// The same boundary for a command whose failure carries its own exit code:
/// "absent" and "refused" are different answers, and the code is how a script
/// reads the difference.
pub fn finish_coded(result: Result(Nil, #(Int, String))) -> Nil {
  case result {
    Ok(Nil) -> Nil
    Error(#(code, message)) -> fail_with_code(code, message)
  }
}

pub fn success(message: String) -> Result(Nil, String) {
  io.println(message)
  Ok(Nil)
}

/// Success at the coded boundary: the result still goes to stdout, only the
/// failure side carries a code.
pub fn success_coded(message: String) -> Result(Nil, #(Int, String)) {
  io.println(message)
  Ok(Nil)
}

pub fn print(result: Result(String, String)) -> Nil {
  case result {
    Ok(message) -> finish(success(message))
    Error(message) -> fail(message)
  }
}

/// Print a result while preserving the command's refusal or resolution code.
pub fn print_coded(outcome: Result(String, #(Int, String))) -> Nil {
  outcome |> result.try(success_coded) |> finish_coded
}

/// Fail on stderr. The doc comment above says stdout carries only the result,
/// and `fail_with_code` already honours it — this one did not, so every command
/// that declined through `fail` wrote its error to stdout: `replay ... | jq`
/// piped a message, not a result. One boundary, one stream.
pub fn fail(message: String) -> Nil {
  io.println_error(message)
  halt_failure()
}

/// Fail with an explicit exit code, on stderr. Used where the code carries
/// meaning: a caller can tell "refused" from "no such definition".
pub fn fail_with_code(code: Int, message: String) -> Nil {
  io.println_error(message)
  halt_failure_code(code)
}
