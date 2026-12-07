//// `gleamunison fsck` — check the whole store, not just the ref you touched.
////
//// Read-only by construction: it opens the store, reads every blob, and
//// reasons. Nothing is repaired, deleted, or rewritten, so running it on a
//// damaged store cannot make the damage worse.
////
//// Exit codes follow the CLI's one vocabulary: 0 intact, 1 damage found. A
//// damage report that exits 0 is a report nobody's script can act on.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleamunison/branch_scope
import gleamunison/cli_lifecycle
import gleamunison/cli_result
import gleamunison/cli_store
import gleamunison/identity.{type DefinitionRef}
import gleamunison/name_snapshot
import gleamunison/namespace
import gleamunison/storage
import gleamunison/store_report

pub fn command(args: List(String)) -> Nil {
  cli_result.print_coded(run(args))
}

fn run(args: List(String)) -> Result(String, #(Int, String)) {
  case args {
    [] -> check(None)
    ["--store", path] -> check(Some(path))
    ["--store"] -> Error(cli_lifecycle.flag_missing_error("--store", usage()))
    [extra, ..] ->
      Error(#(
        cli_result.refused,
        "fsck: unexpected argument '" <> extra <> "'\n" <> usage(),
      ))
  }
}

fn usage() -> String {
  "usage: gleam run -- fsck [--store PATH]\n"
  <> "\n"
  <> "Read-only. Verifies every blob against its content hash, decodes each\n"
  <> "definition, and names the intact blobs no branch can reach.\n"
  <> "Exit 0 when intact, 1 when damage was found."
}

fn check(store_override: Option(String)) -> Result(String, #(Int, String)) {
  use context <- result.try(
    cli_lifecycle.resolve_context(store_override)
    |> result.map_error(cli_result.unresolvable_error),
  )
  let store_path = cli_lifecycle.store_path(context)
  use report <- result.try(cli_store.with_dets_mapped(
    store_path,
    analyse,
    cli_result.unresolvable_error,
  ))
  let rendered = store_report.render(report)
  case store_report.is_intact(report) {
    True -> Ok(rendered)
    False -> Error(#(cli_result.refused, rendered))
  }
}

fn analyse(
  adapter: storage.StorageAdapter,
) -> Result(store_report.Report, #(Int, String)) {
  use refs <- result.try(
    adapter.list_refs()
    |> result.map_error(fn(error) {
      cli_result.unresolvable_error(storage.describe_error(error))
    }),
  )
  use #(blobs, absent) <- result.try(read_all(adapter, refs, [], []))
  use branches <- result.try(
    branch_scope.branches(adapter)
    |> result.map_error(cli_result.unresolvable_error),
  )
  use scopes <- result.try(
    list.try_map(branches, fn(branch) { name_snapshot.read(adapter, branch) })
    |> result.map_error(cli_result.unresolvable_error),
  )
  let pointers =
    list.map(branches, fn(branch) { namespace.branch_pointer_ref(branch) })
  Ok(store_report.analyse(blobs, absent, scopes, pointers))
}

/// One pass over the index. A ref the index names but the store cannot produce
/// is its own kind of damage, so it is collected rather than aborting the scan:
/// one missing blob must not hide the other four hundred findings.
fn read_all(
  adapter: storage.StorageAdapter,
  refs: List(DefinitionRef),
  blobs: List(#(DefinitionRef, BitArray)),
  absent: List(DefinitionRef),
) -> Result(
  #(List(#(DefinitionRef, BitArray)), List(DefinitionRef)),
  #(Int, String),
) {
  case refs {
    [] -> Ok(#(blobs, absent))
    [ref, ..rest] -> {
      use found <- result.try(
        adapter.lookup(ref)
        |> result.map_error(fn(error) {
          cli_result.unresolvable_error(storage.describe_error(error))
        }),
      )
      case found {
        option.Some(bytes) ->
          read_all(adapter, rest, [#(ref, bytes), ..blobs], absent)
        option.None -> read_all(adapter, rest, blobs, [ref, ..absent])
      }
    }
  }
}
