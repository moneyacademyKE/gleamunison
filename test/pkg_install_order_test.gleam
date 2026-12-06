//// An install asks two questions: does the store hold this manifest, and may
//// this node admit it? Existence comes first. Asking the evidence policy before
//// existence told a caller to configure a signing key when there was nothing to
//// verify — a resolution failure wearing a policy refusal's clothes, and the
//// wrong exit code for a script.

import envoy
import gleam/bit_array
import gleam/string
import gleamunison/identity
import gleamunison/manifest
import gleamunison/pkg
import gleamunison/storage
import gleamunison/trust
import gleeunit/should
import test_ffi.{pd_counter_get, pd_counter_inc}

const absent_hex =
  "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

/// A fresh store, no signing key: the honest answer is that the manifest is
/// absent, not that the node needs a key to verify something it does not have.
pub fn absent_manifest_is_named_before_policy_test() {
  envoy.unset("GLEAMUNISON_EVIDENCE_SIGNING_KEY")
  let adapter = storage.inmemory()
  case
    pkg.install_from_store(adapter, absent_hex, "main", trust.production_policy)
  {
    Ok(_) -> panic as "installed a manifest from an empty store"
    Error(message) -> {
      string.contains(message, "manifest not found")
      |> should.be_true
      string.contains(message, "SIGNING_KEY")
      |> should.be_false
    }
  }
}

/// The same ordering with a key configured: still about the missing manifest.
pub fn absent_manifest_is_named_with_a_key_test() {
  envoy.set("GLEAMUNISON_EVIDENCE_SIGNING_KEY", "k")
  let adapter = storage.inmemory()
  let result =
    pkg.install_from_store(adapter, absent_hex, "main", trust.production_policy)
  envoy.unset("GLEAMUNISON_EVIDENCE_SIGNING_KEY")
  case result {
    Ok(_) -> panic as "installed a manifest from an empty store"
    Error(message) ->
      string.contains(message, "manifest not found")
      |> should.be_true
  }
}

/// A malformed hash is the caller's mistake, and it is not a missing manifest:
/// the hex check comes first.
pub fn malformed_hash_is_refused_before_lookup_test() {
  envoy.unset("GLEAMUNISON_EVIDENCE_SIGNING_KEY")
  let adapter = storage.inmemory()
  case
    pkg.install_from_store(
      adapter,
      "not-a-hash",
      "main",
      trust.production_policy,
    )
  {
    Ok(_) -> panic as "accepted a malformed manifest hash"
    Error(message) ->
      string.contains(message, "invalid reference")
      |> should.be_true
  }
}

/// A production install that finds the manifest reads it once. The existence
/// check and the install used to each fetch the same content-addressed bytes.
pub fn production_install_fetches_the_root_manifest_once_test() {
  envoy.set("GLEAMUNISON_EVIDENCE_SIGNING_KEY", "k")
  let m =
    manifest.Manifest(..manifest.new("solo", "1.0.0"), require_evidence: False)
  let adapter = storage.inmemory()
  let assert Ok(ref) = manifest.store(adapter, m)
  let hex = identity.ref_hex(ref)
  let key = bit_array.from_string("pkg-root-lookups")
  let before = pd_counter_get(key)
  let counting =
    storage.StorageAdapter(..adapter, lookup: fn(asked) {
      case asked == ref {
        True -> {
          let _ = pd_counter_inc(key)
          adapter.lookup(asked)
        }
        False -> adapter.lookup(asked)
      }
    })
  let result =
    pkg.install_from_store(counting, hex, "main", trust.production_policy)
  envoy.unset("GLEAMUNISON_EVIDENCE_SIGNING_KEY")
  let assert Ok(_) = result
  pd_counter_get(key) - before |> should.equal(1)
}
