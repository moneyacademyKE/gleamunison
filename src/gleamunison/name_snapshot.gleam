//// Name references resolved through one immutable selected-branch view.

import gleam/dict.{type Dict}
import gleam/list
import gleam/result
import gleamunison/identity.{type DefinitionRef}
import gleamunison/namespace
import gleamunison/storage

pub type Bindings =
  Dict(DefinitionRef, DefinitionRef)

pub fn read(
  adapter: storage.StorageAdapter,
  branch: String,
) -> Result(Bindings, String) {
  use ns <- result.try(namespace.load_current_or_empty(adapter, branch))
  Ok(from_namespace(ns))
}

/// Every name bound in this namespace with the ref it binds, in the sorted
/// order `namespace.names/1` produces.
///
/// The `let assert` is the invariant: a name from `namespace.names(ns)` is
/// always a key of `ns`, so the lookup cannot miss. This is the one place
/// that assumption is written down, so a change to `names/1` or `get/2` has
/// exactly one site to fix instead of two latent crashes.
pub fn pairs(ns: namespace.Namespace) -> List(#(String, DefinitionRef)) {
  list.map(namespace.names(ns), fn(name) {
    let assert Ok(ref) = namespace.get(ns, name)
    #(name, ref)
  })
}

pub fn from_namespace(ns: namespace.Namespace) -> Bindings {
  dict.from_list(
    list.map(pairs(ns), fn(pair) { #(identity.name_ref(pair.0), pair.1) }),
  )
}

/// Resolve a dependency ref through this branch's name bindings.
///
/// A dep that names nothing on this branch resolves to itself: content
/// refs are already absolute, so an unbound ref is a finished address.
pub fn resolve(bindings: Bindings, dep: DefinitionRef) -> DefinitionRef {
  dict.get(bindings, dep) |> result.unwrap(dep)
}
