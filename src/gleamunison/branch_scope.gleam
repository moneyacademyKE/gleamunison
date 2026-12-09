//// Read-only questions that span branches: which branches this store knows, and
//// which of them bind a given piece of content.
////
//// The name layer answers branch-local questions (namespace.gleam owns the
//// pointers and the commit); this module is the read model over all of them. It
//// exists because content is shared and names are not: a retraction scoped to
//// one namespace cannot see that another branch still resolves to the ref, so it
//// would delete bytes a different branch still loads.
////
//// Branch pointers are the registry. Each is a chunk keyed by its branch name
//// whose bytes carry that name back, so a scan of the store recovers the set
//// without a second index to keep in sync.

import gleam/list
import gleam/option
import gleam/result
import gleam/string
import gleamunison/identity.{type DefinitionRef, ref_hex}
import gleamunison/namespace
import gleamunison/storage

/// Every branch this store knows about, sorted, plus the pointer refs the index
/// lists that the store cannot produce.
///
/// A vanished pointer is a naming-layer gap, not an I/O failure: the caller
/// that must report damage (`fsck`) gets it as data, so one missing chunk does
/// not hide every other finding. Only a genuine store failure is an Error.
pub fn branches_with_absent(
  adapter: storage.StorageAdapter,
) -> Result(#(List(String), List(DefinitionRef)), String) {
  use refs <- result.try(
    adapter.list_refs()
    |> result.map_error(storage.describe_error),
  )
  use #(found, absent) <- result.try(
    list.try_fold(refs, #([], []), fn(acc, ref) {
      let #(names, gone) = acc
      use bytes <- result.try(
        adapter.lookup(ref)
        |> result.map_error(storage.describe_error),
      )
      case bytes {
        // A listed pointer the store cannot produce cannot prove that no branch
        // binds the content, so it is reported rather than swallowed.
        option.None -> Ok(#(names, [ref, ..gone]))
        option.Some(b) ->
          // The pointer bytes are read, not assumed from the key: a chunk under a
          // branch-shaped key that does not carry that branch is not a branch.
          case namespace.branch_name_of(ref, b) {
            option.Some(branch) -> Ok(#([branch, ..names], gone))
            option.None -> Ok(#(names, gone))
          }
      }
    }),
  )
  Ok(#(
    list.sort(found, string.compare),
    list.sort(absent, fn(a, b) { string.compare(ref_hex(a), ref_hex(b)) }),
  ))
}

/// Every branch this store knows about, sorted.
///
/// A vanished pointer is skipped: without its chunk the branch has no namespace
/// to load, so it cannot bind anything. A caller that must report the gap uses
/// `branches_with_absent`.
pub fn branches(
  adapter: storage.StorageAdapter,
) -> Result(List(String), String) {
  use #(found, _absent) <- result.try(branches_with_absent(adapter))
  Ok(found)
}

/// Every (branch, name) pair that binds this content, across all branches.
pub fn branches_binding(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
) -> Result(List(#(String, String)), String) {
  use known <- result.try(branches(adapter))
  branches_binding_in(adapter, known, ref)
}

/// The same question against an already-discovered branch set.
///
/// A caller that asks it about many refs at once (a purge removal set)
/// discovers `branches` once and reuses it: the branch set cannot change
/// inside that decision, and discovery is a full store scan.
pub fn branches_binding_in(
  adapter: storage.StorageAdapter,
  known: List(String),
  ref: DefinitionRef,
) -> Result(List(#(String, String)), String) {
  use found <- result.try(
    list.try_fold(known, [], fn(acc, branch) {
      use ns <- result.try(namespace.load_current_or_empty(adapter, branch))
      let hits =
        ns
        |> namespace.names_for_ref(ref)
        |> list.map(fn(name) { #(branch, name) })
      Ok(list.append(acc, hits))
    }),
  )
  Ok(found)
}
