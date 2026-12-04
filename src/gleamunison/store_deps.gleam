//// Checked retraction decisions: the branch-binding queries the retraction
//// commands share. Mutation callers build ONE verified snapshot
//// (dependency_snapshot.read) and reuse it for all checks — the one-shot
//// `*_checked` wrappers that used to live here re-read the whole store per
//// question, existed only for tests, and are deleted (bk-f7ea); tests now
//// use the production shape directly.
////
//// The error is a plain String because that is the only thing any producer
//// here can report: branch_scope.branches_binding fails with a namespace
//// reason and nothing else. The old three-variant error type carried storage
//// and corrupt-definition cases, neither of which any function in this module
//// could construct (bk-ef72).

import gleam/list
import gleam/result
import gleam/string
import gleamunison/branch_scope
import gleamunison/identity.{type DefinitionRef}
import gleamunison/storage

/// Content is shared by every branch, so a retraction decision needs to know
/// whether a branch other than the selected one still binds the ref: deleting
/// bytes another branch resolves to leaves a binding nobody can load.
pub fn branches_binding_elsewhere(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
  selected: String,
) -> Result(List(#(String, String)), String) {
  use known <- result.try(branch_scope.branches(adapter))
  branches_binding_elsewhere_in(adapter, known, ref, selected)
}

/// The same question against an already-discovered branch set, for a caller
/// asking it about many refs at once.
pub fn branches_binding_elsewhere_in(
  adapter: storage.StorageAdapter,
  known: List(String),
  ref: DefinitionRef,
  selected: String,
) -> Result(List(#(String, String)), String) {
  branch_scope.branches_binding_in(adapter, known, ref)
  |> result.map(fn(found) {
    list.filter(found, fn(pair) { pair.0 != selected })
  })
}

/// `dev (a), feature (b)`: which branch holds it, and under what names.
/// One spelling of the refusal, so both retraction commands name the same
/// thing the same way.
pub fn describe_branch_bindings(held: List(#(String, String))) -> String {
  held
  |> list.fold([], fn(acc: List(#(String, String)), pair) {
    case list.find(acc, fn(entry) { entry.0 == pair.0 }) {
      Ok(_) ->
        list.map(acc, fn(entry) {
          case entry.0 == pair.0 {
            True -> #(entry.0, entry.1 <> ", " <> pair.1)
            False -> entry
          }
        })
      Error(_) -> list.append(acc, [pair])
    }
  })
  |> list.map(fn(entry) { entry.0 <> " (" <> entry.1 <> ")" })
  |> string.join(", ")
}
