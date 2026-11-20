//// The evidence turnstile: a pure gate between "code exists" and "code
//// ships". Every definition carries a content hash; every test run attests
//// evidence onto that hash. `check` answers one question: which of these
//// defs are evidenced? Pure defs require a passing Test attestation;
//// effectful defs (non-empty requirement row) may alternatively carry a
//// human Io attestation — the only honest evidence for IO a suite cannot
//// drive. Io never substitutes for Test on pure defs: tests are cheap
//// there, so they are mandatory. Publishing composes this gate with a
//// manifest write — no evidence, no entry.

import gleam/list
import gleam/result
import gleam/string
import gleamunison/evidence
import gleamunison/storage.{type StorageAdapter}
import gleamunison/trust

/// Why the evidence gate refused: missing attestations or an unreadable store.
pub type CheckError {
  Missing(List(String))
  Storage(storage.StorageError)
}

/// Check #(name, subject_hex, effectful) triples against the evidence
/// store. Ok(all names) when every gated def is evidenced per the rule
/// above; Error(just the unevidenced names) otherwise. `test_` defs
/// produce evidence, they do not consume it — gating them would be a
/// chicken-and-egg loop, so they pass by construction.
///
/// Unsigned fixtures only: every production path passes an explicit policy.
pub fn check(
  adapter: StorageAdapter,
  defs: List(#(String, String, Bool)),
) -> Result(List(String), CheckError) {
  check_with_policy(adapter, defs, trust.FixturesOnly)
}

pub fn check_with_policy(
  adapter: StorageAdapter,
  defs: List(#(String, String, Bool)),
  policy: trust.TrustPolicy,
) -> Result(List(String), CheckError) {
  let gated = list.filter(defs, fn(d) { !string.starts_with(d.0, "test_") })
  use snapshot <- result.try(
    evidence.snapshot(adapter)
    |> result.map_error(Storage),
  )
  let missing =
    list.filter_map(gated, fn(d) {
      let accepted = admits(snapshot, d.1, d.2, policy)
      case accepted {
        True -> Error(Nil)
        False -> Ok(d.0)
      }
    })
  case missing {
    [] -> Ok(list.map(defs, fn(d) { d.0 }))
    _ -> Error(Missing(missing))
  }
}

/// The gate rule for one definition, public because the same rule has to hold
/// where content is ADMITTED (`publish`) and where it is EXECUTED (`run`). Two
/// spellings of "is this evidenced" is how a definition gets published by one
/// gate and refused by the other.
pub fn admits(
  snapshot: evidence.Snapshot,
  subject: String,
  effectful: Bool,
  policy: trust.TrustPolicy,
) -> Bool {
  result.is_ok(trust.verified_in(snapshot, subject, evidence.Test, policy))
  || {
    effectful
    && result.is_ok(trust.verified_in(snapshot, subject, evidence.Io, policy))
  }
}
