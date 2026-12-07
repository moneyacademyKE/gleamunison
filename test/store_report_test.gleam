//// The whole-store audit, tested as data rather than as a filesystem.
////
//// `analyse` is pure: bytes in, findings out. That is deliberate — the thing
//// worth testing is the reasoning (what counts as damage, what counts as
//// reachable, when "no orphans" is a lie), not DETS.

import gleam/bit_array
import gleam/dict
import gleam/list
import gleam/string
import gleamunison/ast
import gleamunison/definition_codec
import gleamunison/identity
import gleamunison/name_snapshot
import gleamunison/namespace
import gleamunison/store_report
import gleeunit/should

fn ref_of(definition: ast.Definition) -> identity.DefinitionRef {
  identity.hash_bytes(definition_codec.encode(definition)) |> identity.Ref
}

fn payload(definition: ast.Definition) -> #(identity.DefinitionRef, BitArray) {
  #(ref_of(definition), definition_codec.encode(definition))
}

fn int_def(value: Int) -> ast.Definition {
  ast.TermDef(ast.Int(value), ast.Builtin(ast.IntType))
}

fn scope(
  entries: List(#(String, identity.DefinitionRef)),
) -> name_snapshot.Bindings {
  dict.from_list(
    list.map(entries, fn(entry) { #(identity.name_ref(entry.0), entry.1) }),
  )
}

fn main_pointer() -> identity.DefinitionRef {
  namespace.branch_pointer_ref("main")
}

pub fn intact_store_counts_its_blobs_test() {
  let #(ref, bytes) = payload(int_def(1))
  let report =
    store_report.analyse([#(ref, bytes)], [], [scope([#("one", ref)])], [
      main_pointer(),
    ])
  report.blobs |> should.equal(1)
  report.definitions |> should.equal(1)
  report.reachable |> should.equal(1)
  report.corrupt |> should.equal([])
  report.orphans |> should.equal([])
  store_report.is_intact(report) |> should.equal(True)
}

/// Reachability follows refs, not names: a dependency that no branch binds
/// directly is still live because something live points at it.
pub fn dependency_reachable_through_a_ref_test() {
  let #(base_ref, base_bytes) = payload(int_def(7))
  let caller = ast.TermDef(ast.RefTo(base_ref), ast.Builtin(ast.IntType))
  let #(caller_ref, caller_bytes) = payload(caller)
  let report =
    store_report.analyse(
      [#(base_ref, base_bytes), #(caller_ref, caller_bytes)],
      [],
      [scope([#("caller", caller_ref)])],
      [main_pointer()],
    )
  report.reachable |> should.equal(2)
  report.orphans |> should.equal([])
}

/// A blob whose bytes do not hash to its key is the failure that matters: the
/// store is claiming content it cannot produce.
pub fn bytes_that_do_not_match_their_hash_are_damage_test() {
  let #(ref, _) = payload(int_def(1))
  let #(_, other_bytes) = payload(int_def(2))
  let report =
    store_report.analyse([#(ref, other_bytes)], [], [scope([#("one", ref)])], [
      main_pointer(),
    ])
  store_report.is_intact(report) |> should.equal(False)
  report.corrupt |> list.length |> should.equal(1)
  store_report.render(report) |> string.contains("DAMAGED") |> should.be_true
}

/// An indexed ref the store cannot hand back is a different fault from a bad
/// hash, and it must not be silently skipped.
pub fn indexed_but_absent_is_damage_test() {
  let #(ref, _) = payload(int_def(3))
  let report =
    store_report.analyse([], [ref], [scope([#("three", ref)])], [main_pointer()])
  report.blobs |> should.equal(1)
  report.corrupt |> list.length |> should.equal(1)
  store_report.render(report) |> string.contains("absent") |> should.be_true
}

/// Intact content nothing can reach is not damage — it is the residue purge
/// reclaims. Reporting it as damage would make every store permanently red.
pub fn unreachable_intact_blob_is_an_orphan_not_damage_test() {
  let #(live_ref, live_bytes) = payload(int_def(4))
  let #(dead_ref, dead_bytes) = payload(int_def(5))
  let report =
    store_report.analyse(
      [#(live_ref, live_bytes), #(dead_ref, dead_bytes)],
      [],
      [scope([#("live", live_ref)])],
      [main_pointer()],
    )
  store_report.is_intact(report) |> should.equal(True)
  report.orphans |> should.equal([dead_ref])
  store_report.render(report)
  |> string.contains("purge reclaims")
  |> should.be_true
}

/// With no branch roots, every blob looks unreachable. Saying so is honest;
/// calling them all orphans would be a fabricated finding.
pub fn no_branch_roots_refuses_to_call_everything_orphaned_test() {
  let #(ref, bytes) = payload(int_def(6))
  let report = store_report.analyse([#(ref, bytes)], [], [], [])
  report.rooted |> should.equal(False)
  report.orphans |> should.equal([])
  store_report.render(report)
  |> string.contains("not assessed")
  |> should.be_true
}

/// A store is not a bag of definitions. Evidence records, branch heads,
/// namespace snapshots, and package manifests live here too, each with its own
/// envelope. Judging those with the definition decoder is how a healthy store
/// gets reported as damaged — and a tool that cries wolf on a healthy store is
/// worse than no tool, because it teaches the reader to ignore it.
pub fn non_definition_blobs_are_counted_not_condemned_test() {
  let evidence = bit_array.from_string("evidence:1:NmEwY2Mx:pass")
  let snapshot = bit_array.from_string("ns\n1\nmain:abc")
  let report =
    store_report.analyse(
      [
        #(identity.hash_bytes(evidence) |> identity.Ref, evidence),
        #(identity.hash_bytes(snapshot) |> identity.Ref, snapshot),
      ],
      [],
      [scope([])],
      [main_pointer()],
    )
  report.corrupt |> should.equal([])
  report.definitions |> should.equal(0)
  report.other_blobs |> should.equal(2)
  report.orphans |> should.equal([])
  store_report.is_intact(report) |> should.equal(True)
}

/// Hash verification is universal — every blob promises its own address,
/// whatever envelope it carries. A misaddressed evidence record is still
/// damage.
pub fn non_definition_blob_with_the_wrong_address_is_damage_test() {
  let evidence = bit_array.from_string("evidence:1:NmEwY2Mx:pass")
  let wrong = bit_array.from_string("evidence:1:ZGVhZGJlZWY:pass")
  let report =
    store_report.analyse(
      [#(identity.hash_bytes(evidence) |> identity.Ref, wrong)],
      [],
      [scope([])],
      [main_pointer()],
    )
  report.other_blobs |> should.equal(0)
  report.corrupt |> list.length |> should.equal(1)
  store_report.is_intact(report) |> should.equal(False)
}

/// A blob that claims the definition envelope but will not decode is damage,
/// not "some other kind of blob". The magic is the claim; the decoder is the
/// audit.
pub fn undecodable_definition_payload_is_damage_test() {
  let truncated = bit_array.from_string("GUDEF")
  let report =
    store_report.analyse(
      [#(identity.hash_bytes(truncated) |> identity.Ref, truncated)],
      [],
      [scope([])],
      [main_pointer()],
    )
  report.other_blobs |> should.equal(0)
  report.corrupt |> list.length |> should.equal(1)
  store_report.is_intact(report) |> should.equal(False)
}

/// Damage inside the dependency graph must not hide the orphan question: a
/// corrupt blob is reported as damage, not also as garbage to delete.
pub fn corrupt_blobs_are_not_also_reported_as_orphans_test() {
  let #(ref, _) = payload(int_def(8))
  let #(_, other_bytes) = payload(int_def(9))
  let report =
    store_report.analyse([#(ref, other_bytes)], [], [scope([#("eight", ref)])], [
      main_pointer(),
    ])
  report.orphans |> should.equal([])
  report.corrupt |> list.length |> should.equal(1)
}
