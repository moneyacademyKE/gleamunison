//// Retraction is scoped to a branch; content is not. `unpublish` and `purge`
//// remove bytes from the store, which every branch shares, while their safety
//// scan reads one branch's namespace. So a name bound on `dev` looked absent
//// from `main`, and retracting it on `main` deleted content `dev` still
//// resolved to — leaving a binding to a ref nobody can load, which is the exact
//// lie these commands exist to prevent.

import gleam/bit_array
import gleam/int
import gleam/option.{None, Some}
import gleam/string
import gleamunison/ast
import gleamunison/branch_scope
import gleamunison/cli_purge
import gleamunison/cli_result
import gleamunison/cli_unpublish
import gleamunison/codebase
import gleamunison/identity.{Ref, hash_from_bytes, ref_hex}
import gleamunison/namespace
import gleamunison/publication_index
import gleamunison/storage
import gleeunit/should
import simplifile
import test_ffi.{pd_counter_get, pd_counter_inc, unique_integer}

fn seeded() {
  let adapter = storage.inmemory()
  let definition = ast.TermDef(ast.Int(7), ast.Builtin(ast.IntType))
  let ref = Ref(codebase.hash_of_definition(definition))
  let assert Ok(_) =
    codebase.insert(
      codebase.with_adapter(adapter),
      ast.Unit(ref, [#(ref, definition)]),
    )
  #(adapter, ref)
}

fn index_text(name: String, ref) -> String {
  name <> " " <> ref_hex(ref) <> "\n"
}

/// The lines the CLI would have read from `index_file`'s bytes, parsed by the
/// same owner the command uses — so this test cannot drift from the format.
fn index_lines(name: String, ref) -> List(publication_index.Line) {
  publication_index.parse(index_text(name, ref))
}

fn index_file(name: String, ref) -> String {
  let path = "/tmp/retraction-scope-" <> int.to_string(unique_integer())
  let assert Ok(_) = simplifile.write(index_text(name, ref), to: path)
  path
}

/// The store knows which branches exist; nothing had asked it.
pub fn branches_are_discoverable_from_the_store_test() {
  let #(adapter, ref) = seeded()
  let assert Ok(_) = namespace.commit(adapter, "main", namespace.empty())
  let assert Ok(_) =
    namespace.commit(adapter, "dev", namespace.set(namespace.empty(), "x", ref))
  branch_scope.branches(adapter)
  |> should.equal(Ok(["dev", "main"]))
}

fn vanished_branch() {
  let adapter = storage.inmemory()
  let pointer = namespace.branch_pointer_ref("vanished")
  let assert Ok(Nil) = adapter.insert(pointer, <<>>)
  let assert Ok(refs) = adapter.list_refs()
  let assert True = refs == [pointer]
  let assert Ok(Nil) = adapter.delete(pointer)
  storage.StorageAdapter(..adapter, list_refs: fn() { Ok(refs) })
}

pub fn branches_skip_a_listed_but_missing_chunk_test() {
  branch_scope.branches(vanished_branch())
  |> should.equal(Ok([]))
}

/// The gap is data, not an abort: fsck reports it and keeps scanning.
pub fn branches_with_absent_report_a_listed_but_missing_chunk_test() {
  let adapter = vanished_branch()
  branch_scope.branches_with_absent(adapter)
  |> should.equal(Ok(#([], [namespace.branch_pointer_ref("vanished")])))
}

pub fn branch_bindings_skip_a_listed_but_missing_chunk_test() {
  branch_scope.branches_binding(vanished_branch(), Ref(hash_from_bytes(<<>>)))
  |> should.equal(Ok([]))
}

/// Names bound to this content, on every branch, not just the selected one.
pub fn bindings_span_branches_test() {
  let #(adapter, ref) = seeded()
  let assert Ok(_) =
    namespace.commit(
      adapter,
      "main",
      namespace.set(namespace.empty(), "a", ref),
    )
  let assert Ok(_) =
    namespace.commit(adapter, "dev", namespace.set(namespace.empty(), "b", ref))
  branch_scope.branches_binding(adapter, ref)
  |> should.equal(Ok([#("dev", "b"), #("main", "a")]))
}

/// Two branches binding the same content cannot both retract first, so a
/// refusal here is a deadlock. The name is branch-scoped and goes; the bytes are
/// shared and stay, because another branch still resolves to them. Deleting them
/// would leave that branch's binding pointing at nothing.
pub fn unpublish_retracts_the_name_and_keeps_shared_bytes_test() {
  let #(adapter, ref) = seeded()
  let assert Ok(_) =
    namespace.commit(
      adapter,
      "main",
      namespace.set(namespace.empty(), "a", ref),
    )
  let assert Ok(_) =
    namespace.commit(adapter, "dev", namespace.set(namespace.empty(), "a", ref))
  let path = index_file("a", ref)
  let lines = index_lines("a", ref)
  let assert Ok(message) =
    cli_unpublish.retract(adapter, path, "a", ref_hex(ref), ref, "main", lines)
  // The name is gone from main; dev still holds it, and the bytes survive.
  string.contains(message, "dev") |> should.be_true
  namespace.load_current(adapter, "main")
  |> should.equal(Ok(namespace.empty()))
  namespace.load_current(adapter, "dev")
  |> should.equal(Ok(namespace.set(namespace.empty(), "a", ref)))
  let assert Ok(Some(_)) = adapter.lookup(ref)
  let assert Ok(_) = simplifile.delete(path)
}

/// The same refusal for purge, whose removal set is larger.
pub fn purge_refuses_while_another_branch_binds_it_test() {
  let #(adapter, ref) = seeded()
  let assert Ok(_) =
    namespace.commit(
      adapter,
      "main",
      namespace.set(namespace.empty(), "a", ref),
    )
  let assert Ok(_) =
    namespace.commit(adapter, "dev", namespace.set(namespace.empty(), "a", ref))
  let path = index_file("a", ref)
  case cli_purge.purge(adapter, path, ref, "main", True) {
    Ok(_) -> panic as "purged content another branch still binds"
    Error(#(_, message)) -> {
      string.contains(message, "dev") |> should.be_true
      let assert Ok(Some(_)) = adapter.lookup(ref)
      let assert Ok(_) = simplifile.delete(path)
      Nil
    }
  }
}

/// Once the other branch lets go, the retraction proceeds: the refusal is a
/// state, not a permanent veto.
pub fn unpublish_proceeds_once_no_other_branch_binds_it_test() {
  let #(adapter, ref) = seeded()
  let assert Ok(_) =
    namespace.commit(
      adapter,
      "main",
      namespace.set(namespace.empty(), "a", ref),
    )
  let assert Ok(_) = namespace.commit(adapter, "dev", namespace.empty())
  let path = index_file("a", ref)
  let lines = index_lines("a", ref)
  let assert Ok(message) =
    cli_unpublish.retract(adapter, path, "a", ref_hex(ref), ref, "main", lines)
  string.contains(message, "unpublished") |> should.be_true
  adapter.lookup(ref) |> should.equal(Ok(None))
  let assert Ok(_) = simplifile.delete(path)
}

/// The published index is store-wide; a binding is per-branch. Retracting on
/// one branch removes the index line, so the other branch's binding had no
/// index line left to find and could never be retracted — the name stayed bound
/// forever. The branch namespace is the authority for its own bindings.
pub fn a_branch_binding_survives_losing_the_index_line_test() {
  let #(adapter, ref) = seeded()
  let assert Ok(_) =
    namespace.commit(
      adapter,
      "main",
      namespace.set(namespace.empty(), "a", ref),
    )
  let assert Ok(_) =
    namespace.commit(adapter, "dev", namespace.set(namespace.empty(), "a", ref))
  // The index line is already gone: main retracted it first.
  case cli_unpublish.resolve_target(adapter, [], "a", "dev") {
    Error(_) -> panic as "a bound name was reported unpublished"
    Ok(#(hash, found)) -> {
      hash |> should.equal(ref_hex(ref))
      found |> should.equal(ref)
    }
  }
}

/// A name nobody binds, on a branch with no index line, is still nothing to
/// retract.
pub fn an_unbound_name_is_still_refused_test() {
  let #(adapter, ref) = seeded()
  let assert Ok(_) =
    namespace.commit(adapter, "dev", namespace.set(namespace.empty(), "a", ref))
  case cli_unpublish.resolve_target(adapter, [], "nobody", "dev") {
    Ok(_) -> panic as "retracted a name nobody binds"
    Error(#(code, message)) -> {
      code |> should.equal(cli_result.refused)
      string.contains(message, "not published") |> should.be_true
    }
  }
}

fn pair() {
  let adapter = storage.inmemory()
  let leaf = ast.TermDef(ast.Int(1), ast.Builtin(ast.IntType))
  let leaf_ref = Ref(codebase.hash_of_definition(leaf))
  let root = ast.TermDef(ast.RefTo(leaf_ref), ast.Builtin(ast.IntType))
  let root_ref = Ref(codebase.hash_of_definition(root))
  let assert Ok(_) =
    codebase.insert(
      codebase.with_adapter(adapter),
      ast.Unit(root_ref, [#(leaf_ref, leaf), #(root_ref, root)]),
    )
  #(adapter, root_ref, leaf_ref)
}

fn bind(adapter, branch: String, name: String, ref) -> Nil {
  let assert Ok(_) =
    namespace.commit(
      adapter,
      branch,
      namespace.set(namespace.empty(), name, ref),
    )
  Nil
}

fn held_leaf() {
  let #(adapter, root_ref, leaf_ref) = pair()
  bind(adapter, "main", "root", root_ref)
  bind(adapter, "dev", "shared_leaf", leaf_ref)
  #(adapter, root_ref, leaf_ref)
}

/// A dry run reports the whole removal set. A leaf bound on another branch
/// belongs in that report as a refusal, not as something purge would delete.
pub fn purge_dry_run_refuses_a_held_exclusive_leaf_test() {
  let #(adapter, root_ref, _) = held_leaf()
  let path = index_file("root", root_ref)
  case cli_purge.purge(adapter, path, root_ref, "main", False) {
    Ok(_) -> panic as "dry run offered to remove a leaf another branch binds"
    Error(#(code, message)) -> {
      code |> should.equal(cli_result.refused)
      string.contains(message, "dev") |> should.be_true
      string.contains(message, "shared_leaf") |> should.be_true
      let assert Ok(_) = simplifile.delete(path)
    }
  }
}

/// Confirmation does not widen the decision: the same held leaf refuses before
/// main, dev, the index, or either definition changes.
pub fn purge_confirmation_preserves_a_held_exclusive_leaf_test() {
  let #(adapter, root_ref, leaf_ref) = held_leaf()
  let path = index_file("root", root_ref)
  let assert Ok(index) = simplifile.read(path)
  let assert Ok(main) = namespace.load_current(adapter, "main")
  let assert Ok(dev) = namespace.load_current(adapter, "dev")
  let assert Ok(refs) = adapter.list_refs()
  case cli_purge.purge(adapter, path, root_ref, "main", True) {
    Ok(_) -> panic as "confirmed purge removed a leaf another branch binds"
    Error(#(code, message)) -> {
      code |> should.equal(cli_result.refused)
      string.contains(message, "dev") |> should.be_true
      string.contains(message, "shared_leaf") |> should.be_true
    }
  }
  simplifile.read(path) |> should.equal(Ok(index))
  namespace.load_current(adapter, "main") |> should.equal(Ok(main))
  namespace.load_current(adapter, "dev") |> should.equal(Ok(dev))
  adapter.list_refs() |> should.equal(Ok(refs))
  let assert Ok(Some(_)) = adapter.lookup(root_ref)
  let assert Ok(Some(_)) = adapter.lookup(leaf_ref)
  let assert Ok(_) = simplifile.delete(path)
}

/// Releasing the other branch changes the answer. The same root and leaf can
/// then leave together.
pub fn purge_proceeds_after_the_other_branch_releases_the_leaf_test() {
  let #(adapter, root_ref, leaf_ref) = held_leaf()
  let assert Ok(_) = namespace.commit(adapter, "dev", namespace.empty())
  let path = index_file("root", root_ref)
  let assert Ok(message) =
    cli_purge.purge(adapter, path, root_ref, "main", True)
  string.contains(message, "removed") |> should.be_true
  adapter.lookup(root_ref) |> should.equal(Ok(None))
  adapter.lookup(leaf_ref) |> should.equal(Ok(None))
  let assert Ok(_) = simplifile.delete(path)
}

/// A branch scan that fails while checking the removal set is a refusal. It
/// is not permission to print or perform the deletion.
pub fn purge_refuses_when_a_removal_member_binding_scan_fails_test() {
  let #(adapter, root_ref, leaf_ref) = held_leaf()
  let path = index_file("root", root_ref)
  let failed =
    storage.StorageAdapter(..adapter, list_refs: fn() {
      Error(storage.IoError("branch scan failed"))
    })
  case cli_purge.purge(failed, path, root_ref, "main", False) {
    Ok(_) -> panic as "a failed branch scan became a dry-run deletion"
    Error(#(code, message)) -> {
      code |> should.equal(cli_result.refused)
      string.contains(message, "branch scan failed") |> should.be_true
    }
  }
  let assert Ok(Some(_)) = adapter.lookup(root_ref)
  let assert Ok(Some(_)) = adapter.lookup(leaf_ref)
  let assert Ok(_) = simplifile.delete(path)
}

/// A missing branch is an empty namespace for unpublish, not a prose-shaped
/// namespace error.
pub fn missing_branch_is_not_published_test() {
  let adapter = storage.inmemory()
  case cli_unpublish.resolve_target(adapter, [], "nobody", "dev") {
    Ok(_) -> panic as "retracted a name from a missing branch"
    Error(#(code, message)) -> {
      code |> should.equal(cli_result.refused)
      string.contains(message, "not published") |> should.be_true
    }
  }
}

/// A branch read failure must remain a refusal rather than becoming
/// "not published" through an error-message prefix.
pub fn branch_read_failure_is_refused_test() {
  let adapter =
    storage.StorageAdapter(..storage.inmemory(), lookup: fn(_) {
      Error(storage.IoError("disk offline"))
    })
  case cli_unpublish.resolve_target(adapter, [], "nobody", "dev") {
    Ok(_) -> panic as "retracted a name without reading the branch"
    Error(#(code, message)) -> {
      code |> should.equal(cli_result.refused)
      message
      |> should.equal(
        "unpublish: cannot read branch dev: io error: disk offline",
      )
    }
  }
}

/// The branch set is discovered once for the whole removal set, not once per
/// member. Discovery scans the store for branch pointers, so a per-member
/// discovery makes the cost of a purge grow with the size of its closure.
pub fn purge_discovers_the_branch_set_once_for_the_removal_set_test() {
  let #(adapter, root_ref, _) = pair()
  bind(adapter, "main", "root", root_ref)
  let path = index_file("root", root_ref)
  let key = bit_array.from_string("purge-branch-discovery")
  let counting =
    storage.StorageAdapter(..adapter, list_refs: fn() {
      let _ = pd_counter_inc(key)
      adapter.list_refs()
    })
  let before = pd_counter_get(key)
  let assert Ok(report) =
    cli_purge.purge(counting, path, root_ref, "main", False)
  // The closure has two members, so a per-member discovery would scan the
  // store three times instead of twice. The first scan is the dependency
  // snapshot's; the second is the branch set.
  string.contains(report, "would remove 2 definition(s)") |> should.be_true
  pd_counter_get(key) - before |> should.equal(2)
  let assert Ok(_) = simplifile.delete(path)
}
