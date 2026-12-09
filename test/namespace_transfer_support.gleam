import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleamunison/identity.{type DefinitionRef, Ref, hash_bytes, ref_hex}
import gleamunison/namespace
import gleamunison/namespace_codec
import gleamunison/storage

/// Test-only producer of a branch's transfer chunk set.
///
/// This used to be `namespace.export_branch`, a `pub fn` no production code
/// called (sync pulls chunk sets off the wire by hex ref, then hands them to
/// `import_branch`). Keeping a test-only producer on the production surface
/// claimed a caller that did not exist.
///
/// It lives here, built only on pub namespace API, which also means producer
/// and consumer are now independent: `import_branch` verifies what this
/// builds, so a drift in the wire format fails a test instead of two
/// functions in the same module drifting together.
///
/// The chunk-key prefixes below are spelled literally ON PURPOSE and must
/// not be switched to `namespace_codec.pointer_key`/`chunk_key`. This module
/// is the independent oracle for that vocabulary: pointing it at the same
/// owner the importer uses would let a wrong `pointer_key` agree with itself
/// and pass every test.
pub fn export_chunks(
  adapter: storage.StorageAdapter,
  branch: String,
) -> Result(List(#(String, BitArray)), String) {
  case adapter.lookup(namespace.branch_pointer_ref(branch)) {
    Ok(Some(head_bytes)) -> {
      use heads <- result.try(walk_chain(adapter, head_bytes, []))
      let ns_refs = list.unique(list.map(heads, fn(h) { h.1 }))
      use ns_chunks <- result.try(
        list.try_map(ns_refs, fn(r) { lookup_chunk(adapter, r) }),
      )
      let head_chunks =
        list.map(heads, fn(h) {
          let #(bytes, _) = h
          #("chunk:" <> ref_hex(Ref(hash_bytes(bytes))), bytes)
        })
      Ok(
        list.flatten([
          ns_chunks,
          head_chunks,
          [#("pointer:" <> branch, head_bytes)],
        ]),
      )
    }
    Ok(None) -> Error("no such branch: " <> branch)
    Error(error) -> Error(storage.describe_error(error))
  }
}

fn walk_chain(
  adapter: storage.StorageAdapter,
  bytes: BitArray,
  acc: List(#(BitArray, DefinitionRef)),
) -> Result(List(#(BitArray, DefinitionRef)), String) {
  case namespace_codec.parse_head(bytes) {
    Error(_) -> Error("corrupt head chunk")
    Ok(#(_, _, ns_ref, prev)) -> {
      let acc = [#(bytes, ns_ref), ..acc]
      case prev {
        None -> Ok(acc)
        Some(prev_ref) ->
          case adapter.lookup(prev_ref) {
            Ok(Some(prev_bytes)) -> walk_chain(adapter, prev_bytes, acc)
            Ok(None) -> Error("missing head chunk in chain")
            Error(error) -> Error(storage.describe_error(error))
          }
      }
    }
  }
}

fn lookup_chunk(
  adapter: storage.StorageAdapter,
  ref: DefinitionRef,
) -> Result(#(String, BitArray), String) {
  case adapter.lookup(ref) {
    Ok(Some(bytes)) -> Ok(#("chunk:" <> ref_hex(ref), bytes))
    Ok(None) -> Error("missing chunk: " <> ref_hex(ref))
    Error(error) -> Error(storage.describe_error(error))
  }
}
