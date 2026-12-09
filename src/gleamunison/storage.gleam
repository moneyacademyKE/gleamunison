import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleamunison/identity.{
  type DefinitionRef, Ref, hash_from_bytes, hash_to_bytes,
}

pub type StorageError {
  StorageError(message: String)
  NotFound
  IoError(reason: String)
}

pub fn directory_of(path: String) -> String {
  case list.reverse(string.split(path, "/")) {
    [_, ..reversed_parent] ->
      case list.reverse(reversed_parent) |> string.join("/") {
        "" -> "/"
        dir -> dir
      }
    [] -> "."
  }
}

pub fn describe_error(error: StorageError) -> String {
  case error {
    StorageError(message) -> message
    NotFound -> "not found"
    IoError(reason) -> "io error: " <> reason
  }
}

/// Trusted key/value primitives, including mutable branch pointers.
/// Untrusted immutable content must use insert_content, not insert directly.
pub type StorageAdapter {
  StorageAdapter(
    insert: fn(DefinitionRef, BitArray) -> Result(Nil, StorageError),
    lookup: fn(DefinitionRef) -> Result(Option(BitArray), StorageError),
    /// Remove one binding by ref. There is no bulk wipe: retraction names
    /// what it removes, so a typo cannot empty a store.
    delete: fn(DefinitionRef) -> Result(Nil, StorageError),
    list_refs: fn() -> Result(List(DefinitionRef), StorageError),
    close: fn() -> Result(Nil, StorageError),
  )
}

/// The one place a `StorageAdapter` is constructed. Every backend differs
/// only in which primitives it closes over.
pub fn make(
  insert: fn(DefinitionRef, BitArray) -> Result(Nil, StorageError),
  lookup: fn(DefinitionRef) -> Result(Option(BitArray), StorageError),
  delete: fn(DefinitionRef) -> Result(Nil, StorageError),
  list_refs: fn() -> Result(List(DefinitionRef), StorageError),
  close: fn() -> Result(Nil, StorageError),
) -> StorageAdapter {
  StorageAdapter(insert:, lookup:, delete:, list_refs:, close:)
}

/// A ref's address bytes. `Ref` is opaque, so this is its one accessor for
/// the FFI boundary.
pub fn ref_bytes(ref: DefinitionRef) -> BitArray {
  let Ref(hash) = ref
  hash_to_bytes(hash)
}

/// The inverse: stored address bytes back to refs.
pub fn refs_from_bytes(values: List(BitArray)) -> List(DefinitionRef) {
  list.map(values, fn(bytes) { Ref(hash_from_bytes(bytes)) })
}

@external(erlang, "gleamunison_storage", "new")
fn ffi_new() -> BitArray

@external(erlang, "gleamunison_storage", "insert")
pub fn ffi_ets_insert(
  tab: BitArray,
  ref: BitArray,
  bytes: BitArray,
) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "lookup")
pub fn ffi_ets_lookup(
  tab: BitArray,
  ref: BitArray,
) -> Result(Option(BitArray), StorageError)

@external(erlang, "gleamunison_storage", "delete")
pub fn ffi_ets_delete(tab: BitArray, ref: BitArray) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "dets_delete")
pub fn ffi_dets_delete(
  tab: BitArray,
  ref: BitArray,
) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "partitioned_dets_delete")
pub fn ffi_partitioned_dets_delete(
  tab: BitArray,
  ref: BitArray,
) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "mnesia_delete")
pub fn ffi_mnesia_delete(
  tab: BitArray,
  ref: BitArray,
) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "list_refs")
pub fn ffi_ets_list_refs(tab: BitArray) -> Result(List(BitArray), StorageError)

@external(erlang, "gleamunison_storage", "dets_new")
fn ffi_dets_new(path: String) -> Result(BitArray, StorageError)

@external(erlang, "gleamunison_storage", "dets_insert")
pub fn ffi_dets_insert(
  tab: BitArray,
  ref: BitArray,
  bytes: BitArray,
) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "dets_lookup")
pub fn ffi_dets_lookup(
  tab: BitArray,
  ref: BitArray,
) -> Result(Option(BitArray), StorageError)

@external(erlang, "gleamunison_storage", "dets_list_refs")
pub fn ffi_dets_list_refs(tab: BitArray) -> Result(List(BitArray), StorageError)

@external(erlang, "gleamunison_storage", "dets_close")
fn ffi_dets_close(tab: BitArray) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "partitioned_dets_insert")
pub fn ffi_partitioned_dets_insert(
  tab: BitArray,
  ref: BitArray,
  bytes: BitArray,
) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "partitioned_dets_lookup")
pub fn ffi_partitioned_dets_lookup(
  tab: BitArray,
  ref: BitArray,
) -> Result(Option(BitArray), StorageError)

@external(erlang, "gleamunison_storage", "partitioned_dets_list_refs")
pub fn ffi_partitioned_dets_list_refs(
  tab: BitArray,
) -> Result(List(BitArray), StorageError)

@external(erlang, "gleamunison_storage", "mnesia_new")
fn ffi_mnesia_new(table_name: String) -> Result(BitArray, StorageError)

@external(erlang, "gleamunison_storage", "mnesia_insert")
pub fn ffi_mnesia_insert(
  tab: BitArray,
  ref: BitArray,
  bytes: BitArray,
) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_storage", "mnesia_lookup")
pub fn ffi_mnesia_lookup(
  tab: BitArray,
  ref: BitArray,
) -> Result(Option(BitArray), StorageError)

@external(erlang, "gleamunison_storage", "mnesia_list_refs")
pub fn ffi_mnesia_list_refs(
  tab: BitArray,
) -> Result(List(BitArray), StorageError)

@external(erlang, "gleamunison_storage", "mnesia_close")
fn ffi_mnesia_close(tab: BitArray) -> Result(Nil, StorageError)

@external(erlang, "gleamunison_cas", "verify")
fn ffi_verify_content(ref: BitArray, bytes: BitArray) -> Result(Nil, String)

pub fn verify_content(
  ref: DefinitionRef,
  bytes: BitArray,
) -> Result(Nil, StorageError) {
  ffi_verify_content(ref_bytes(ref), bytes)
  |> result.map_error(StorageError)
}

/// Validate before write; preserve the first valid binding and report I/O errors.
pub fn insert_content(
  adapter: StorageAdapter,
  ref: DefinitionRef,
  bytes: BitArray,
) -> Result(Nil, StorageError) {
  use Nil <- result.try(verify_content(ref, bytes))
  case adapter.lookup(ref) {
    Ok(None) -> adapter.insert(ref, bytes)
    Ok(Some(existing)) if existing == bytes -> Ok(Nil)
    Ok(Some(_)) -> Error(StorageError("content_conflict"))
    Error(error) -> Error(error)
  }
}

pub fn inmemory() -> StorageAdapter {
  let tab = ffi_new()
  make(
    fn(ref, bytes) { ffi_ets_insert(tab, ref_bytes(ref), bytes) },
    fn(ref) { ffi_ets_lookup(tab, ref_bytes(ref)) },
    fn(ref) { ffi_ets_delete(tab, ref_bytes(ref)) },
    fn() { ffi_ets_list_refs(tab) |> result.map(refs_from_bytes) },
    fn() { Ok(Nil) },
  )
}

pub fn dets(path: String) -> Result(StorageAdapter, StorageError) {
  case ffi_dets_new(path) {
    Ok(tab) ->
      Ok(
        make(
          fn(ref, bytes) { ffi_dets_insert(tab, ref_bytes(ref), bytes) },
          fn(ref) { ffi_dets_lookup(tab, ref_bytes(ref)) },
          fn(ref) { ffi_dets_delete(tab, ref_bytes(ref)) },
          fn() { ffi_dets_list_refs(tab) |> result.map(refs_from_bytes) },
          fn() { ffi_dets_close(tab) },
        ),
      )
    Error(e) -> Error(e)
  }
}

pub fn mnesia(table_name: String) -> Result(StorageAdapter, StorageError) {
  case ffi_mnesia_new(table_name) {
    Ok(tab) ->
      Ok(
        make(
          fn(ref, bytes) { ffi_mnesia_insert(tab, ref_bytes(ref), bytes) },
          fn(ref) { ffi_mnesia_lookup(tab, ref_bytes(ref)) },
          fn(ref) { ffi_mnesia_delete(tab, ref_bytes(ref)) },
          fn() { ffi_mnesia_list_refs(tab) |> result.map(refs_from_bytes) },
          fn() { ffi_mnesia_close(tab) },
        ),
      )
    Error(e) -> Error(e)
  }
}
