//// The branch-binding resolution rule, pinned at its owner.
////
//// `resolve` is the one place the rule lives: a dep bound on this branch
//// resolves to its content ref, and a dep that names nothing on this branch
//// resolves to itself, because content refs are already absolute. Both
//// `dependency_snapshot` and `store_report` build the same graph over one
//// store, so a drift between the two would be silent without this pin.

import gleam/dict
import gleam/list
import gleamunison/identity.{type DefinitionRef, Ref, hash_bytes}
import gleamunison/name_snapshot
import gleamunison/namespace
import gleeunit/should

fn ref(byte: Int) -> DefinitionRef {
  Ref(hash_bytes(<<byte>>))
}

pub fn bound_dep_resolves_to_its_content_ref_test() {
  let name = ref(1)
  let content = ref(2)
  let bindings = dict.from_list([#(name, content)])
  name_snapshot.resolve(bindings, name) |> should.equal(content)
}

pub fn unbound_dep_resolves_to_itself_test() {
  let content = ref(3)
  name_snapshot.resolve(dict.new(), content) |> should.equal(content)
}

/// `pairs` is the one owner of the names -> bindings walk, so it carries a
/// direct contract instead of being covered only through `from_namespace`:
/// the order `namespace.names/1` produces, and each name paired with
/// exactly the ref it binds.
pub fn pairs_follow_names_order_and_round_trip_test() {
  let ns =
    namespace.empty()
    |> namespace.set("b", ref(2))
    |> namespace.set("a", ref(1))
  let pairs = name_snapshot.pairs(ns)
  list.map(pairs, fn(pair) { pair.0 }) |> should.equal(namespace.names(ns))
  pairs |> should.equal([#("a", ref(1)), #("b", ref(2))])
}
