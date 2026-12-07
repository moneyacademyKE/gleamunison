//// One settlement boundary: release the slot, then record the same
//// spend/report sequence for every caller.
////
//// These pin the property the old inline `let assert Ok(Nil)` bodies broke:
//// a bookkeeping problem is data the caller can see, never an assertion that
//// takes down a call whose completion already succeeded.

import gleam/string
import gleamunison/llm_budget
import gleamunison/llm_settlement
import gleeunit/should
import test_ffi.{budget_reset, llm_budget_refusal_probe, snapshot_json}

pub fn settlement_meters_one_admitted_call_test() {
  let assert Ok(Nil) = budget_reset()
  let assert Ok(Nil) = llm_budget.admit_call("settle-provider", "m")
  let assert Ok(Nil) = llm_settlement.release("settle-provider")
  let assert Ok(Nil) = llm_settlement.success("settle-provider", 12, 34)
  let snap = snapshot_json()
  string.contains(snap, "settle-provider") |> should.be_true
  string.contains(snap, "\"tokens\":12") |> should.be_true
}

pub fn settlement_records_failure_after_release_test() {
  let assert Ok(Nil) = budget_reset()
  let assert Ok(Nil) = llm_budget.admit_call("settle-fail", "m")
  let assert Ok(Nil) = llm_settlement.release("settle-fail")
  let assert Ok(Nil) = llm_settlement.failure("settle-fail")
  snapshot_json() |> string.contains("settle-fail") |> should.be_true
}

/// A dead backend is a refusal value, not a crash. This is the only path that
/// runs describe_error/3's error arm, and the one the module header promises.
pub fn backend_refusal_is_a_value_test() {
  let assert Error(reason) = llm_budget_refusal_probe("probe-provider")
  reason |> should.equal("llm budget: could not release for probe-provider")
}
