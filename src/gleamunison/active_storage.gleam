//// Access to the one storage backend opened by this node.

import gleam/dynamic.{type Dynamic}
import gleam/result
import gleamunison/cli_lifecycle
import gleamunison/dynamic_ffi.{from_dynamic}
import gleamunison/storage.{type StorageAdapter}
import simplifile

@external(erlang, "gleamunison_storage", "active")
fn active_ffi() -> Result(Dynamic, String)

pub type StorageBackend {
  Ets(BitArray)
  Dets(BitArray)
  PartitionedDets(BitArray)
  Mnesia(BitArray)
}

/// Reuse the active backend; absent active storage, resolve the configured
/// default exactly as the HTTP server does. Shared backends are not closed here.
pub fn active_or_open() -> Result(StorageAdapter, String) {
  case active_ffi() {
    Ok(backend) -> Ok(adapter(from_dynamic(backend)))
    Error(_) -> {
      use path <- result.try(cli_lifecycle.resolve_store_path())
      use _ <- result.try(
        simplifile.create_directory_all(storage.directory_of(path))
        |> result.map_error(simplifile.describe_error),
      )
      storage.dets(path) |> result.map_error(storage.describe_error)
    }
  }
}

fn adapter(backend: StorageBackend) -> StorageAdapter {
  case backend {
    Ets(table) ->
      storage.make(
        fn(ref, bytes) {
          storage.ffi_ets_insert(table, storage.ref_bytes(ref), bytes)
        },
        fn(ref) { storage.ffi_ets_lookup(table, storage.ref_bytes(ref)) },
        fn(ref) { storage.ffi_ets_delete(table, storage.ref_bytes(ref)) },
        fn() {
          storage.ffi_ets_list_refs(table)
          |> result.map(storage.refs_from_bytes)
        },
        fn() { Ok(Nil) },
      )
    Dets(table) ->
      storage.make(
        fn(ref, bytes) {
          storage.ffi_dets_insert(table, storage.ref_bytes(ref), bytes)
        },
        fn(ref) { storage.ffi_dets_lookup(table, storage.ref_bytes(ref)) },
        fn(ref) { storage.ffi_dets_delete(table, storage.ref_bytes(ref)) },
        fn() {
          storage.ffi_dets_list_refs(table)
          |> result.map(storage.refs_from_bytes)
        },
        fn() { Ok(Nil) },
      )
    PartitionedDets(directory) ->
      storage.make(
        fn(ref, bytes) {
          storage.ffi_partitioned_dets_insert(
            directory,
            storage.ref_bytes(ref),
            bytes,
          )
        },
        fn(ref) {
          storage.ffi_partitioned_dets_lookup(directory, storage.ref_bytes(ref))
        },
        fn(ref) {
          storage.ffi_partitioned_dets_delete(directory, storage.ref_bytes(ref))
        },
        fn() {
          storage.ffi_partitioned_dets_list_refs(directory)
          |> result.map(storage.refs_from_bytes)
        },
        fn() { Ok(Nil) },
      )
    Mnesia(table) ->
      storage.make(
        fn(ref, bytes) {
          storage.ffi_mnesia_insert(table, storage.ref_bytes(ref), bytes)
        },
        fn(ref) { storage.ffi_mnesia_lookup(table, storage.ref_bytes(ref)) },
        fn(ref) { storage.ffi_mnesia_delete(table, storage.ref_bytes(ref)) },
        fn() {
          storage.ffi_mnesia_list_refs(table)
          |> result.map(storage.refs_from_bytes)
        },
        fn() { Ok(Nil) },
      )
  }
}
