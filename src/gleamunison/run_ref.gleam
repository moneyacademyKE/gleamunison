//// Run a definition by content hash: the store is the program.
////
//// Resolve the dependency closure first, then load it, then execute. A ref
//// whose module is already in the runtime as a genesis builtin needs no store
//// entry, so a stored definition that adds two numbers does not have to carry
//// the definition of `+`.

import gleam/dynamic.{type Dynamic}
import gleam/list
import gleam/result
import gleamunison/ast
import gleamunison/codebase
import gleamunison/effect_evidence
import gleamunison/evidence
import gleamunison/identity.{
  type DefinitionRef, ref_hex as hex, runtime_module_name,
}
import gleamunison/loader
import gleamunison/name_snapshot
import gleamunison/repl_eval
import gleamunison/run_closure
import gleamunison/run_error.{
  type RunError, ArityUnavailable, EvaluationFailed, LoadFailed, NoEvidence,
  NotExecutable, Unreadable, read_error,
}
import gleamunison/storage
import gleamunison/trust
import gleamunison/turnstile
import gleamunison/types
import gleamunison/verify

@external(erlang, "gleamunison_repl_ffi", "call_eval")
fn call_eval_ffi(
  mod_name: String,
  args: List(Dynamic),
) -> Result(Dynamic, String)

@external(erlang, "gleamunison_ffi", "render_term")
fn render_term_ffi(term: Dynamic) -> String

/// The branch selected when a caller has no explicit release branch.
pub const default_branch = "main"

/// The execution authority: settle existence, check evidence, then execute.
///
/// A definition runs only when a verified Test record covers its content hash —
/// the same turnstile `publish` passes, checked again at the moment of execution
/// because a store can be filled by `sync` or `pkg install` long after admission.
/// `allow_unverified` is the explicit escape hatch for local stores; the caller
/// warns on stderr.
///
/// Existence is settled first: an absent definition is absent, not unverified,
/// and a caller reading exit codes must be able to tell the two apart.
pub fn run_verified_raw_on_branch(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
  branch: String,
  args: List(Dynamic),
  allow_unverified: Bool,
) -> Result(Dynamic, RunError) {
  use _ <- result.try(preflight(adapter, ref))
  use _ <- result.try(evidence_gate(adapter, ref, allow_unverified))
  execute(adapter, ref, branch, args)
}

/// The CLI-facing text form: run through the same authority, then render the
/// resulting term the way the REPL does.
pub fn run_verified_on_branch(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
  branch: String,
  args: List(Dynamic),
  allow_unverified: Bool,
) -> Result(String, RunError) {
  use term <- result.try(run_verified_raw_on_branch(
    adapter,
    ref,
    branch,
    args,
    allow_unverified,
  ))
  Ok(render_term_ffi(term))
}

fn preflight(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
) -> Result(Nil, RunError) {
  let cb = codebase.with_adapter(adapter)
  codebase.get(cb, ref)
  |> result.map(fn(_) { Nil })
  |> result.map_error(fn(error) { read_error(ref, error) })
}

fn evidence_gate(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
  allow_unverified: Bool,
) -> Result(Nil, RunError) {
  case allow_unverified {
    True -> Ok(Nil)
    False ->
      case trust.production_policy() {
        Error(reason) -> Error(NoEvidence(ref, reason))
        Ok(policy) ->
          case evidence.snapshot(adapter) {
            Error(_) -> Error(NoEvidence(ref, "evidence_unreadable"))
            Ok(snapshot) ->
              // The rule is the turnstile's, not a second opinion. `publish`
              // admits an effectful definition on a human `io` attestation,
              // because a suite cannot drive real IO. Asking only for `test`
              // here meant such a definition was admitted and then refused at
              // the moment it was run: the gate that lets content in and the
              // gate that executes it have to be the same rule.
              case
                turnstile.admits(
                  snapshot,
                  hex(ref),
                  definition_is_effectful(adapter, ref),
                  policy,
                )
              {
                True -> Ok(Nil)
                False ->
                  Error(NoEvidence(ref, refusal_for(snapshot, ref, policy)))
              }
          }
      }
  }
}

/// Name the refusal the way an operator can act on: which evidence is missing.
fn refusal_for(
  snapshot: evidence.Snapshot,
  ref: DefinitionRef,
  policy: trust.TrustPolicy,
) -> String {
  case trust.verified_in(snapshot, hex(ref), evidence.Test, policy) {
    Error(refusal) -> trust.refusal_name(refusal)
    Ok(_) -> "no_record:io"
  }
}

fn definition_is_effectful(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
) -> Bool {
  case codebase.get(codebase.with_adapter(adapter), ref) {
    Ok(definition) -> effect_evidence.definition_is_effectful(definition)
    // Unreadable content is already refused by preflight; if it reaches here the
    // conservative answer is "pure", which demands test evidence.
    Error(_) -> False
  }
}

fn execute(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
  branch: String,
  args: List(Dynamic),
) -> Result(Dynamic, RunError) {
  use #(definition, typ) <- result.try(term_type(adapter, ref))
  // A function is a value: arity comes from the declared type, and calling
  // it is one apply per argument. Supplying the wrong count is refused
  // here, before any dependency work, so a value cannot be "called".
  let expected = arity_of(typ)
  let supplied = list.length(args)
  case expected == supplied {
    False -> Error(ArityUnavailable(ref, expected, supplied))
    True -> {
      use _ <- result.try(
        resolve_closure(adapter, ref, branch, definition, fn(reason) {
          EvaluationFailed(ref, reason)
        }),
      )
      call_eval_ffi(runtime_module_name(ref), args)
      |> result.map_error(fn(reason) { EvaluationFailed(ref, reason) })
    }
  }
}

/// A definition's declared arity: parameters along the curried function chain.
/// The surface language curries `(define (f a b) ...)` into nested one-arg
/// lambdas, so `fn a b -> ...` types as `Fn([Int], Fn([Int], Int))`: arity is
/// the sum along the chain, not the top-level parameter count. Anything that
/// is not a function is a value, which takes no arguments.
pub fn arity_of(typ: ast.Type) -> Int {
  case typ {
    ast.Fn(params:, result:, ..) -> list.length(params) + arity_of(result)
    _ -> 0
  }
}

pub type FunctionInfo {
  FunctionInfo(module: String, arity: Int, exports: List(#(String, Int)))
}

/// What a stored function is, without calling it: the compiled module, the
/// declared arity, and the export table it actually loaded with. The closure
/// is loaded (dependencies first) because the export table only exists once
/// the module is in the runtime — but `'$eval'` is never applied, so this is
/// inspection, not execution.
pub fn inspect_function_on_branch(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
  branch: String,
) -> Result(FunctionInfo, RunError) {
  use #(definition, typ) <- result.try(term_type(adapter, ref))
  use _ <- result.try(
    resolve_closure(adapter, ref, branch, definition, fn(reason) {
      Unreadable(ref, reason)
    }),
  )
  use exports <- result.try(
    loader.exports(ref)
    |> result.map_error(fn(reason) { LoadFailed(ref, reason) }),
  )
  Ok(FunctionInfo(
    module: runtime_module_name(ref),
    arity: arity_of(typ),
    exports: exports,
  ))
}

/// Steps one and two of the load prelude, shared by `execute` and
/// `inspect_function_on_branch`: read the definition and keep only a term.
/// A type definition or an ability declaration is not executable, whichever
/// caller asked.
fn term_type(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
) -> Result(#(ast.Definition, ast.Type), RunError) {
  use definition <- result.try(
    codebase.get(codebase.with_adapter(adapter), ref)
    |> result.map_error(fn(error) { read_error(ref, error) }),
  )
  case definition {
    ast.TermDef(typ: typ, ..) -> Ok(#(definition, typ))
    ast.TypeDef(_) -> Error(NotExecutable(ref, "a type definition"))
    ast.AbilityDecl(_) -> Error(NotExecutable(ref, "an ability declaration"))
  }
}

/// Steps three to five of the same prelude: the baseline environment, the
/// branch's name snapshot, then the dependency closure. The baseline is
/// ability declarations and the builtin names (`+`, `eq?`, ...) as forwarding
/// modules the elaborator references by name, exactly as the REPL and `verify`
/// establish them; without it a stored definition that adds two numbers looks
/// like it depends on a missing definition.
///
/// `bootstrap_failed` is the one step the two callers report differently:
/// `execute` as a failed evaluation, inspection as unreadable.
fn resolve_closure(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
  branch: String,
  definition: ast.Definition,
  bootstrap_failed: fn(String) -> RunError,
) -> Result(Nil, RunError) {
  use _ <- result.try(
    repl_eval.bootstrap_defs(verify.get_init_defs(), types.empty_cache())
    |> result.map_error(fn(reason) {
      bootstrap_failed("bootstrap failed: " <> reason)
    }),
  )
  use names <- result.try(
    name_snapshot.read(adapter, branch)
    |> result.map_error(fn(reason) { Unreadable(ref, reason) }),
  )
  use _ <- result.try(run_closure.resolve_definition(
    loader.new_loader(),
    codebase.with_adapter(adapter),
    ref,
    definition,
    [],
    names,
  ))
  Ok(Nil)
}
