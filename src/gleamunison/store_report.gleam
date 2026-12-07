//// What a store is made of, and whether it still holds together.
////
//// Content addressing is a promise: bytes stored under a hash hash to that
//// hash. Until now that promise was checked one ref at a time, on the way to
//// some other action, so a rotted blob looked exactly like a healthy one until
//// something happened to touch it.
////
//// This module answers the two questions a store owner actually asks:
////
////   - is anything damaged? Bytes that do not hash to their key, that no longer
////     decode, or that the index names but the store cannot produce. Damage is
////     the store lying about content it claims to hold, and every later reader
////     inherits the lie.
////   - what is in here that nothing needs? Intact content no branch can reach.
////     Not a fault — the ordinary residue of retraction — but it is exactly the
////     set `purge` reclaims, so naming it is the difference between a store you
////     can reason about and one that only grows.
////
//// Pure by construction: the caller reads bytes, this reasons about them. No
//// adapter, no DETS, no clock — the analysis is testable with plain lists, and
//// a read-only command cannot quietly become a write.

import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/order.{type Order}
import gleam/result
import gleam/set.{type Set}
import gleam/string
import gleamunison/definition_codec
import gleamunison/definition_refs
import gleamunison/identity.{type DefinitionRef, ref_hex}
import gleamunison/name_snapshot
import gleamunison/namespace
import gleamunison/storage

/// What a blob claims to be.
///
/// A store is not a bag of definitions. It also holds evidence records, branch
/// heads, namespace snapshots, and package manifests — each with its own
/// envelope. Judging those with the definition decoder is how a perfectly
/// healthy store gets reported as 42 corrupt blobs, which is worse than no
/// audit at all: it trains the reader to ignore the tool.
pub type BlobKind {
  DefinitionBlob
  OtherBlob
}

/// The definition envelope's magic, as written by `definition_codec`.
const definition_magic = "GUDEF"

fn kind_of(content: BitArray) -> BlobKind {
  case bit_array.starts_with(content, bit_array.from_string(definition_magic)) {
    True -> DefinitionBlob
    False -> OtherBlob
  }
}

pub type Report {
  Report(
    /// Every ref the store's index names, branch pointers included.
    blobs: Int,
    /// Blobs that verified and decoded as definitions.
    definitions: Int,
    /// Verified blobs that are not definitions: evidence records, branch
    /// heads, namespace snapshots, package manifests. Hash-checked like
    /// everything else, but not decoded and not walked.
    other_blobs: Int,
    /// Bytes held by definition blobs. Branch pointers are names, not code, so
    /// they are counted in `blobs` and not here.
    definition_bytes: Int,
    /// Refs reachable from some branch root, damage excluded.
    reachable: Int,
    /// False when the store has no branch to root from. Every blob then looks
    /// unreachable, and "all your content is garbage" would be a lie rather
    /// than a finding — so orphans are reported as none and `rooted` says why.
    rooted: Bool,
    corrupt: List(#(DefinitionRef, String)),
    orphans: List(DefinitionRef),
  )
}

/// Fold one snapshot of a store into a report.
///
/// `absent` are refs the index lists that the store cannot produce — a
/// different failure from a bad hash, and worth its own name.
/// `scopes` is one name-binding map per branch (`name_ref -> content ref`).
/// `pointer_refs` are the branch pointers: roots in their own right, and never
/// orphans.
pub fn analyse(
  blobs: List(#(DefinitionRef, BitArray)),
  absent: List(DefinitionRef),
  scopes: List(name_snapshot.Bindings),
  pointer_refs: List(DefinitionRef),
) -> Report {
  let #(uses, corrupt, definition_bytes, other_blobs) =
    list.fold(blobs, #(dict.new(), [], 0, 0), fn(acc, blob) {
      let #(uses, corrupt, definition_bytes, other_blobs) = acc
      let #(ref, content) = blob
      case namespace.is_branch_pointer(ref, content) {
        // A pointer chunk is a store fact, not a definition: nothing to decode
        // and no refs to walk.
        True -> acc
        False ->
          // Hash verification is universal — every blob promises its own
          // address, whatever envelope it carries. Only the decode step is
          // kind-specific.
          case storage.verify_content(ref, content) {
            Error(e) -> #(
              uses,
              [#(ref, storage.describe_error(e)), ..corrupt],
              definition_bytes,
              other_blobs,
            )
            Ok(_) ->
              case kind_of(content) {
                OtherBlob -> #(uses, corrupt, definition_bytes, other_blobs + 1)
                DefinitionBlob -> {
                  let size = bit_array.byte_size(content)
                  case definition_codec.decode(content) {
                    Error(_) -> #(
                      uses,
                      [#(ref, "undecodable definition payload"), ..corrupt],
                      definition_bytes + size,
                      other_blobs,
                    )
                    Ok(definition) -> #(
                      dict.insert(
                        uses,
                        ref,
                        definition_refs.refs_of_definition(definition)
                          |> list.unique,
                      ),
                      corrupt,
                      definition_bytes + size,
                      other_blobs,
                    )
                  }
                }
              }
          }
      }
    })
  let corrupt =
    list.fold(absent, corrupt, fn(acc, ref) {
      [#(ref, "indexed but absent from the store"), ..acc]
    })
  let pointers = set.from_list(pointer_refs)
  // Roots are the branch pointers, but a pointer cell is a name, not content:
  // counting it as a reachable ref would inflate every report by the number
  // of branches. Reachability is measured over content.
  let reachable =
    list.fold(scopes, set.new(), fn(acc, bindings) {
      let seeds = bindings |> dict.values |> set.from_list
      set.union(acc, walk(seeds, uses, bindings))
    })
  let rooted = !list.is_empty(scopes)
  let damaged = set.from_list(list.map(corrupt, fn(finding) { finding.0 }))
  // Orphans are unreachable *definitions*. Evidence, heads, and namespace
  // snapshots have their own lifecycles — an evidence record whose subject is
  // gone is stale, not orphaned code — so they are excluded from the question
  // rather than answered by it.
  let orphans = case rooted {
    False -> []
    True ->
      uses
      |> dict.keys
      |> list.filter(fn(ref) {
        !set.contains(pointers, ref)
        && !set.contains(damaged, ref)
        && !set.contains(reachable, ref)
      })
      |> list.sort(by_ref)
  }
  Report(
    blobs: list.length(blobs) + list.length(absent),
    definitions: dict.size(uses),
    other_blobs: other_blobs,
    definition_bytes: definition_bytes,
    reachable: set.size(reachable),
    rooted: rooted,
    corrupt: list.sort(corrupt, fn(a, b) { by_ref(a.0, b.0) }),
    orphans: orphans,
  )
}

/// Transitive closure of stored refs reachable from `seeds`, resolving each
/// edge through this scope's names. A dep that names nothing on this branch
/// resolves to itself: content refs are already absolute.
fn walk(
  seeds: Set(DefinitionRef),
  uses: Dict(DefinitionRef, List(DefinitionRef)),
  resolve: name_snapshot.Bindings,
) -> Set(DefinitionRef) {
  walk_more(set.to_list(seeds), uses, resolve, seeds)
}

fn walk_more(
  frontier: List(DefinitionRef),
  uses: Dict(DefinitionRef, List(DefinitionRef)),
  resolve: name_snapshot.Bindings,
  seen: Set(DefinitionRef),
) -> Set(DefinitionRef) {
  let next =
    frontier
    |> list.flat_map(fn(ref) {
      uses
      |> dict.get(ref)
      |> result.unwrap([])
      |> list.map(fn(dep) { dict.get(resolve, dep) |> result.unwrap(dep) })
    })
    |> list.filter(fn(ref) { !set.contains(seen, ref) })
    |> list.unique
  case next {
    [] -> seen
    _ -> walk_more(next, uses, resolve, set.union(seen, set.from_list(next)))
  }
}

fn by_ref(a: DefinitionRef, b: DefinitionRef) -> Order {
  string.compare(ref_hex(a), ref_hex(b))
}

pub fn is_intact(report: Report) -> Bool {
  list.is_empty(report.corrupt)
}

/// The one rendering of a report. Ordering is stable, so two runs diff to what
/// changed rather than to what moved.
pub fn render(report: Report) -> String {
  let headline = case report.corrupt {
    [] -> "store: intact"
    _ ->
      "store: DAMAGED — "
      <> int.to_string(list.length(report.corrupt))
      <> " corrupt blob(s)"
  }
  let counts =
    "blobs: "
    <> int.to_string(report.blobs)
    <> " ("
    <> int.to_string(report.definitions)
    <> " definitions, "
    <> int.to_string(report.other_blobs)
    <> " other, "
    <> int.to_string(report.definition_bytes)
    <> " definition bytes)"
  let findings =
    list.map(report.corrupt, fn(finding) {
      "corrupt " <> ref_hex(finding.0) <> ": " <> finding.1
    })
  string.join(
    list.flatten([
      [headline, counts, "reachable refs: " <> int.to_string(report.reachable)],
      orphan_lines(report),
      findings,
    ]),
    "\n",
  )
}

fn orphan_lines(report: Report) -> List(String) {
  case report.rooted {
    False -> ["orphans: not assessed (no branch roots in this store)"]
    True ->
      case report.orphans {
        [] -> ["orphans: none"]
        _ -> [
          "orphans: "
            <> int.to_string(list.length(report.orphans))
            <> " unreachable from any branch (purge reclaims these)",
          ..list.map(report.orphans, fn(ref) { "  " <> ref_hex(ref) })
        ]
      }
  }
}
