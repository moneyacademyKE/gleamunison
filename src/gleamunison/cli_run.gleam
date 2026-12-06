//// `gleamunison run <content-hash> [args...] [--store path]` — execute a
//// definition the store already holds. The hash is the identity: there is no
//// name to resolve and no source to paste. `publish` prints the hash this
//// command takes.
////
//// A function is a value: `run <hash> 2 3` applies a two-parameter function
//// one argument at a time. Arguments are Erlang terms (integers, floats,
//// true/false/nil, "quoted text"); anything that does not parse as one is
//// passed as raw text, so `run <hash> hello` reaches a text parameter.
////
//// The store comes from GLEAMUNISON_STORE_DIR (or --store), and the evidence
//// gate is on unless GLEAMUNISON_STORE_ALLOW_UNVERIFIED says otherwise.

import gleam/dynamic.{type Dynamic}
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleamunison/cli_lifecycle
import gleamunison/cli_output
import gleamunison/cli_result
import gleamunison/cli_store
import gleamunison/dynamic_ffi.{to_dynamic}
import gleamunison/identity.{type DefinitionRef}
import gleamunison/namespace
import gleamunison/run_error
import gleamunison/run_ref
import gleamunison/storage
import gleamunison/store_log

@external(erlang, "gleamunison_ffi", "parse_term_arg")
fn parse_term_arg(arg: String) -> Result(Dynamic, Nil)

pub fn command(args: List(String)) -> Nil {
  case run(args) {
    Ok(value) -> {
      io.println(value)
      Nil
    }
    Error(#(code, message)) -> cli_result.fail_with_code(code, message)
  }
}

/// The exit-code contract: 1 when the run gate refuses (the request was
/// understood and declined), 2 when the target cannot be resolved (absent from
/// the store, unreadable, or a store that disagrees with its own refs). A
/// script can tell "no such definition" from "you called it wrong".
pub fn run(args: List(String)) -> Result(String, #(Int, String)) {
  case args {
    ["--help"] | ["help"] -> Ok(usage())
    _ -> execute(args)
  }
}

fn execute(args: List(String)) -> Result(String, #(Int, String)) {
  use #(hash, call_args, store_override, branch_override, json, inspect) <- result.try(
    parse_args(
      args,
      None,
      [],
      cli_lifecycle.flag_tail(cli_lifecycle.default_branch),
      False,
      False,
      False,
    ),
  )
  use ref <- result.try(
    identity.parse_ref_hex(hash)
    |> result.map_error(cli_result.unresolvable_error),
  )
  use context <- result.try(
    cli_lifecycle.resolve_context(store_override)
    |> result.map_error(cli_result.unresolvable_error),
  )
  let store_path = cli_lifecycle.store_path(context)
  let branch = case branch_override {
    Some(value) -> value
    None -> cli_lifecycle.default_branch
  }
  use allow_unverified <- result.try(
    cli_lifecycle.resolve_allow_unverified()
    |> result.map_error(cli_result.unresolvable_error),
  )
  case allow_unverified {
    True ->
      io.println_error(
        "run: warning — GLEAMUNISON_STORE_ALLOW_UNVERIFIED is set;"
        <> " executing content whose evidence was not checked",
      )
    False -> Nil
  }
  use output <- result.try(cli_store.with_dets_mapped(
    store_path,
    fn(adapter) {
      use _ <- result.try(preflight_branch(adapter, branch_override, ref))
      render_output(
        adapter,
        cli_lifecycle.root_dir(context),
        ref,
        branch,
        call_args,
        allow_unverified,
        json,
        inspect,
      )
    },
    cli_result.unresolvable_error,
  ))
  Ok(output)
}

/// `--branch` names the namespace a run resolves dependency names through. An
/// explicit branch that nobody committed must not read as "no bindings": a typo
/// would select an empty namespace, and a definition needing no name refs would
/// run as though the branch had been applied. The default branch stays optional
/// because a fresh store has no namespace and a self-contained definition still
/// runs.
///
/// Stays public so test/cli_branch_scope_test.gleam can pin the data. run
/// folds a missing branch into a halted process, so that test cannot drive
/// this through the command.
pub fn preflight_branch(
  adapter: storage.StorageAdapter,
  branch: Option(String),
  ref: DefinitionRef,
) -> Result(Nil, #(Int, String)) {
  use note <- result.try(branch_scope_note(adapter, branch, ref))
  case note {
    Some(text) -> {
      io.println_error(text)
      Ok(Nil)
    }
    None -> Ok(Nil)
  }
}

/// The branch-scope decision as data, so the wording is testable: `Error` when
/// the named branch does not exist, `Ok(Some(warning))` when it exists but does
/// not bind this content, `Ok(None)` when there is nothing to say. Stays public
/// for the same reason as preflight_branch: run folds the warning into stderr
/// and the refusal into a halt, and the test pins the three values apart.
///
/// The target itself is content: its hash is the same on every branch, so a
/// branch that exists but does not bind it is legitimate — and worth saying out
/// loud, because the caller may believe `--branch` selected a version of the
/// target rather than the names around it.
pub fn branch_scope_note(
  adapter: storage.StorageAdapter,
  branch: Option(String),
  ref: DefinitionRef,
) -> Result(Option(String), #(Int, String)) {
  case branch {
    None -> Ok(None)
    Some(name) ->
      case namespace.branch_head(adapter, name) {
        Error(reason) -> Error(#(cli_result.unresolvable, "run: " <> reason))
        Ok(_) ->
          case namespace.load_current_or_empty(adapter, name) {
            Ok(ns) ->
              case namespace.binds(ns, ref) {
                True -> Ok(None)
                False ->
                  Ok(Some(
                    "run: warning — this content is not bound on branch "
                    <> name
                    <> "; --branch selects the names dependencies resolve"
                    <> " through, not a version of the target (the hash is"
                    <> " the content)",
                  ))
              }
            // branch_head already proved the pointer exists. A failure here is
            // the namespace chunk: missing, corrupt, or unreadable. The later
            // run would only report that as "definition unresolvable".
            Error(reason) ->
              Error(#(cli_result.unresolvable, "run: " <> reason))
          }
      }
  }
}

/// Text or JSON, from one execution path. `--inspect` is the only mode that
/// does not execute: it loads the module (dependencies first) to read the
/// export table but never applies `'$eval'`. `--json` always executes and
/// changes only how the result is rendered, so one flag cannot mean two
/// things.
fn render_output(
  adapter: storage.StorageAdapter,
  dir: String,
  ref: DefinitionRef,
  branch: String,
  call_args: List(Dynamic),
  allow_unverified: Bool,
  json: Bool,
  inspect: Bool,
) -> Result(String, #(Int, String)) {
  case inspect {
    True ->
      run_ref.inspect_function_on_branch(adapter, ref, branch)
      |> result.map(fn(info) {
        cli_output.function_json(
          identity.ref_hex(ref),
          info.module,
          info.arity,
          info.exports,
        )
      })
      |> result.map_error(classify)
    False ->
      case json {
        False -> {
          let outcome =
            run_ref.run_verified_on_branch(
              adapter,
              ref,
              branch,
              call_args,
              allow_unverified,
            )
          record(dir, ref, outcome)
          outcome |> result.map_error(classify)
        }
        True -> {
          let outcome =
            run_ref.run_verified_raw_on_branch(
              adapter,
              ref,
              branch,
              call_args,
              allow_unverified,
            )
          record(dir, ref, outcome)
          outcome
          |> result.map(fn(term) {
            cli_output.value_json(identity.ref_hex(ref), term)
          })
          |> result.map_error(classify)
        }
      }
  }
}

/// Best-effort log write. The log records the run; it is not a precondition for
/// it, so a store that cannot append still executes what it holds — the failure
/// goes to stderr rather than swallowing the result.
fn record(
  dir: String,
  ref: DefinitionRef,
  outcome: Result(a, run_error.RunError),
) -> Nil {
  let #(kind, reason) = case outcome {
    Ok(_) -> #("ok", "")
    Error(error) -> #("refused", run_error.describe(error))
  }
  case store_log.record_exec(dir, identity.ref_hex(ref), kind, reason, "cli") {
    Ok(_) -> Nil
    Error(problem) ->
      io.println_error("run: cannot write the exec log: " <> problem)
  }
}

/// Refused vs could-not-resolve: the two failures a caller scripts against.
fn classify(error: run_error.RunError) -> #(Int, String) {
  let message = run_error.describe(error)
  case error {
    run_error.Missing(_) -> #(cli_result.unresolvable, message)
    run_error.Unreadable(_, _) -> #(cli_result.unresolvable, message)
    run_error.Cycle(_) -> #(cli_result.unresolvable, message)
    run_error.ArityUnavailable(_, _, _) -> #(cli_result.refused, message)
    run_error.NoEvidence(_, _) -> #(cli_result.refused, message)
    run_error.NotExecutable(_, _) -> #(cli_result.refused, message)
    run_error.LoadFailed(_, _) -> #(cli_result.refused, message)
    run_error.EvaluationFailed(_, _) -> #(cli_result.refused, message)
  }
}

/// Each argument is a term when it parses as one, raw text otherwise. The
/// fallback is deliberate: `hello` is a text argument, `3x` is text too, and
/// the type error at the call site is the honest report.
fn to_call_args(args: List(String)) -> List(Dynamic) {
  list.map(args, fn(arg) {
    case parse_term_arg(arg) {
      Ok(term) -> term
      Error(_) -> to_dynamic(arg)
    }
  })
}

fn parse_args(
  args: List(String),
  hash: Option(String),
  call_args: List(String),
  tail: cli_lifecycle.FlagTail,
  branch_explicit: Bool,
  json: Bool,
  inspect: Bool,
) -> Result(
  #(String, List(Dynamic), Option(String), Option(String), Bool, Bool),
  #(Int, String),
) {
  case cli_lifecycle.take_flag(args, tail) {
    cli_lifecycle.Taken(next, rest) ->
      parse_args(
        rest,
        hash,
        call_args,
        next,
        branch_explicit || named_a_branch(args),
        json,
        inspect,
      )
    // The coded missing-value owner (cli_lifecycle.missing_store_value)
    // spells these without the "run: " prefix this command's errors have
    // always carried, so the bytes stay local while the tail spelling and
    // the exit-code shape come from the shared owner.
    cli_lifecycle.MissingValue("--store") ->
      Error(#(cli_result.refused, "run: --store needs a path\n" <> usage()))
    cli_lifecycle.MissingValue(_) ->
      Error(#(cli_result.refused, "run: --branch needs a name\n" <> usage()))
    cli_lifecycle.NotTailFlag ->
      case args {
        [] ->
          case hash {
            Some(value) ->
              Ok(#(
                value,
                to_call_args(list.reverse(call_args)),
                tail.store,
                branch_override(tail, branch_explicit),
                json,
                inspect,
              ))
            None -> Error(#(cli_result.refused, usage()))
          }
        ["--json", ..rest] ->
          parse_args(
            rest,
            hash,
            call_args,
            tail,
            branch_explicit,
            True,
            inspect,
          )
        ["--inspect", ..rest] ->
          parse_args(rest, hash, call_args, tail, branch_explicit, json, True)
        [value, ..rest] ->
          case hash {
            Some(_) ->
              parse_args(
                rest,
                hash,
                [value, ..call_args],
                tail,
                branch_explicit,
                json,
                inspect,
              )
            None ->
              parse_args(
                rest,
                Some(value),
                call_args,
                tail,
                branch_explicit,
                json,
                inspect,
              )
          }
      }
  }
}

/// Whether the head of `args` names a branch. take_flag owns consuming the
/// flag; this only records that the user asked for a branch at all, because
/// preflight_branch refuses an explicitly named branch nobody committed
/// while leaving the default optional.
fn named_a_branch(args: List(String)) -> Bool {
  case args {
    ["--branch", _, ..] -> True
    _ -> False
  }
}

/// The branch the user explicitly named, if any. The tail carries the
/// default from the start, so explicitness is what preflight needs, not
/// the value alone.
fn branch_override(
  tail: cli_lifecycle.FlagTail,
  branch_explicit: Bool,
) -> Option(String) {
  case branch_explicit {
    True -> Some(tail.branch)
    False -> None
  }
}

fn usage() -> String {
  "usage: gleam run -- run <content-hash> [args...] [--json] [--inspect] [--store path] [--branch name]\n"
  <> "\n"
  <> "Runs the definition the store holds under that hash, loading its\n"
  <> "dependencies first. The hash is the content hash printed by publish.\n"
  <> cli_lifecycle.branch_line()
  <> "\n"
  <> "\n"
  <> "A value takes no arguments. A function of arity N takes N: each is\n"
  <> "read as an Erlang term (42, 1.5, true, nil, \"text\") and passed as raw\n"
  <> "text when it does not parse as one.\n"
  <> "\n"
  <> "  --json     execute, and print the result as one JSON object\n"
  <> "  --inspect  report the module, declared arity and export table WITHOUT\n"
  <> "             calling it; this is the only mode that does not execute\n"
  <> "\n"
  <> "The store is verified content by default. Set GLEAMUNISON_STORE_DIR to\n"
  <> "use another store directory, and GLEAMUNISON_STORE_ALLOW_UNVERIFIED=1\n"
  <> "to execute content whose evidence does not check out (local work only).\n"
  <> "Default store: "
  <> cli_lifecycle.default_store_dir()
  <> "/store.dets"
}
