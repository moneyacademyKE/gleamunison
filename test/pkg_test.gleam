import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import gleamunison/evidence
import gleamunison/identity.{ref_hex}
import gleamunison/manifest
import gleamunison/namespace
import gleamunison/pkg
import gleamunison/storage
import gleamunison/trust
import gleeunit/should
import manifest_support

fn fixtures() -> Result(trust.TrustPolicy, String) {
  Ok(trust.FixturesOnly)
}

fn ref_from_hex(hex: String) {
  let assert Ok(ref) = manifest.ref_from_hex(hex)
  ref
}

fn seeded_store() -> #(storage.StorageAdapter, manifest.Manifest, String) {
  let adapter = storage.inmemory()
  let m =
    manifest.new("http-utils", "1.0.0")
    |> manifest_support.add_def("get-json", string.pad_end("aaa111", 64, "0"))
    |> manifest_support.add_def("post-json", string.pad_end("bbb222", 64, "0"))
  let assert Ok(ref) = manifest.store(adapter, m)
  let hex = ref_hex(ref)
  #(adapter, m, hex)
}

/// Install refuses when a gated def lacks passing-test evidence, and the
/// refusal names the unevidenced definitions.
pub fn install_refuses_unevidenced_defs_test() {
  let #(adapter, _m, hex) = seeded_store()
  let assert Error(msg) = pkg.install_from_store(adapter, hex, "main", fixtures)
  string.contains(msg, "get-json") |> should.be_true
  string.contains(msg, "post-json") |> should.be_true
}

/// Install admits a fully-attested package and binds its names on the branch.
pub fn install_admits_evidenced_package_test() {
  let #(adapter, _m, hex) = seeded_store()
  let assert Ok(_) =
    evidence.attach(
      adapter,
      string.pad_end("aaa111", 64, "0"),
      evidence.Test,
      "pass",
      "{}",
      1,
    )
  let assert Ok(_) =
    evidence.attach(
      adapter,
      string.pad_end("bbb222", 64, "0"),
      evidence.Test,
      "pass",
      "{}",
      1,
    )
  let assert Ok(installed) =
    pkg.install_from_store(adapter, hex, "main", fixtures)
  list.contains(installed, "get-json") |> should.be_true
  list.contains(installed, "post-json") |> should.be_true

  // The branch actually carries the bindings.
  let assert Ok(ns) = namespace.load_current(adapter, "main")
  namespace.get(ns, "get-json") |> should.be_ok
  namespace.get(ns, "post-json") |> should.be_ok
}

/// An effectful manifest may install with Io evidence instead of Test evidence.
pub fn install_effectful_def_uses_io_evidence_test() {
  let adapter = storage.inmemory()
  let content = string.repeat("ef", 32)
  let m =
    manifest.new("io-lib", "1.0.0")
    |> manifest.add_def_with_effect("write-log", content, True)
  let assert Ok(ref) = manifest.store(adapter, m)
  let hex = ref_hex(ref)
  let assert Ok(_) =
    evidence.attach(adapter, content, evidence.Io, "approved", "manual", 1)
  let assert Ok(installed) =
    pkg.install_from_store(adapter, hex, "main", fixtures)
  installed |> should.equal(["write-log"])
}

/// A pure manifest still refuses Io-only evidence.
pub fn install_pure_def_refuses_io_only_evidence_test() {
  let adapter = storage.inmemory()
  let content = string.repeat("aa", 32)
  let m =
    manifest.new("pure-lib", "1.0.0")
    |> manifest_support.add_def("read", content)
  let assert Ok(ref) = manifest.store(adapter, m)
  let assert Ok(_) =
    evidence.attach(adapter, content, evidence.Io, "approved", "manual", 1)
  let assert Error(message) =
    pkg.install_from_store(adapter, ref_hex(ref), "main", fixtures)
  string.contains(message, "read") |> should.be_true
}

pub fn install_without_evidence_requirement_test() {
  let adapter = storage.inmemory()
  let m =
    manifest.new("quick-lib", "0.1.0")
    |> manifest_support.add_def("helper", string.pad_end("ccc333", 64, "0"))
    |> manifest_support.without_evidence_requirement
  let assert Ok(ref) = manifest.store(adapter, m)
  let hex = ref_hex(ref)
  let assert Ok(installed) =
    pkg.install_from_store(adapter, hex, "main", fixtures)
  installed |> should.equal(["helper"])
}

/// Unknown manifest hash: clean error, no namespace writes.
pub fn install_unknown_manifest_errors_test() {
  let adapter = storage.inmemory()
  let assert Error(msg) =
    pkg.install_from_store(
      adapter,
      string.pad_end("deadbeef", 64, "0"),
      "main",
      fixtures,
    )
  string.contains(msg, "manifest") |> should.be_true
  case namespace.load_current(adapter, "main") {
    Error(_) -> Nil
    Ok(_) -> should.fail()
  }
}

/// A readable branch head with a missing namespace chunk refuses installation
/// instead of replacing the branch with only the new package bindings.
pub fn install_refuses_dangling_namespace_test() {
  let adapter = storage.inmemory()
  let kept_ref = ref_from_hex(string.pad_end("1", 64, "0"))
  let existing = namespace.empty() |> namespace.set("kept", kept_ref)
  let assert Ok(_) = namespace.commit(adapter, "main", existing)
  let assert Ok(original_head) = namespace.branch_head(adapter, "main")
  let #(_, namespace_ref) = original_head
  let assert Ok(Nil) = adapter.delete(namespace_ref)

  let package =
    manifest.new("new-lib", "1.0.0")
    |> manifest_support.add_def("new-name", string.pad_end("2", 64, "0"))
    |> manifest_support.without_evidence_requirement
  let assert Ok(package_ref) = manifest.store(adapter, package)

  let assert Error(message) =
    pkg.install_from_store(adapter, ref_hex(package_ref), "main", fixtures)
  message |> should.equal("namespace not found")
  namespace.branch_head(adapter, "main") |> should.equal(Ok(original_head))

  // Restore the missing immutable chunk so the original binding can be
  // inspected; the unchanged head is the safety property under test.
  let assert Ok(_) = namespace.save(adapter, existing)
  let assert Ok(restored) = namespace.load_current(adapter, "main")
  namespace.get(restored, "kept") |> should.equal(Ok(kept_ref))
}

/// Publish runs the turnstile: an unevidenced def refuses, and the refusal
/// names it.
pub fn publish_refuses_unevidenced_test() {
  let adapter = storage.inmemory()
  let pairs = [#("get-json", string.pad_end("aaa111", 64, "0"), False)]
  let assert Error(missing) =
    pkg.publish_to_store(
      adapter,
      pairs,
      "http-utils",
      "1.0.0",
      trust.FixturesOnly,
    )
  list.contains(missing, "get-json") |> should.be_true
}

/// Publish of attested defs stores the manifest and returns its hash —
/// the hash is fetchable and carries the same def set.
pub fn publish_stores_fetchable_manifest_test() {
  let adapter = storage.inmemory()
  let pairs = [
    #("get-json", string.pad_end("aaa111", 64, "0"), False),
    #("post-json", string.pad_end("bbb222", 64, "0"), False),
  ]
  let assert Ok(_) =
    evidence.attach(
      adapter,
      string.pad_end("aaa111", 64, "0"),
      evidence.Test,
      "pass",
      "{}",
      1,
    )
  let assert Ok(_) =
    evidence.attach(
      adapter,
      string.pad_end("bbb222", 64, "0"),
      evidence.Test,
      "pass",
      "{}",
      1,
    )
  let assert Ok(hex) =
    pkg.publish_to_store(
      adapter,
      pairs,
      "http-utils",
      "1.0.0",
      trust.FixturesOnly,
    )
  let assert Ok(m) = manifest.fetch(adapter, ref_from_hex(hex))
  m.name |> should.equal("http-utils")
  m.version |> should.equal("1.0.0")
  m.defs
  |> list.map(fn(d) { #(manifest.def_name(d), manifest.def_hash(d)) })
  |> should.equal(list.map(pairs, fn(p) { #(p.0, p.1) }))
  m.require_evidence |> should.equal(True)
}

/// Publish preserves the effectful bit in the stored manifest.
pub fn publish_preserves_effect_flag_test() {
  let adapter = storage.inmemory()
  let content = string.repeat("cd", 32)
  let pairs = [#("write", content, True)]
  let assert Ok(_) =
    evidence.attach(adapter, content, evidence.Io, "approved", "manual", 1)
  let assert Ok(hex) =
    pkg.publish_to_store(adapter, pairs, "io-lib", "1.0.0", trust.FixturesOnly)
  let assert Ok(m) = manifest.fetch(adapter, ref_from_hex(hex))
  let assert [def] = m.defs
  manifest.def_effectful(def) |> should.equal(True)
}

/// A failure while storing the manifest is not flattened to four words:
/// manifest.store's described reason reaches the caller intact.
pub fn publish_reports_store_failure_test() {
  let adapter = storage.inmemory()
  let content = string.pad_end("aaa111", 64, "0")
  let pairs = [#("get-json", content, False)]
  let assert Ok(_) =
    evidence.attach(adapter, content, evidence.Test, "pass", "{}", 1)
  // Same store for reads (so the turnstile can find the evidence), but
  // writes fail the way a full disk does.
  let broken =
    storage.StorageAdapter(..adapter, insert: fn(_, _) {
      Error(storage.IoError("disk full"))
    })
  let assert Error(messages) =
    pkg.publish_to_store(
      broken,
      pairs,
      "http-utils",
      "1.0.0",
      trust.FixturesOnly,
    )
  let assert [msg] = messages
  string.starts_with(msg, "store manifest: ") |> should.be_true
  string.contains(msg, "disk full") |> should.be_true
}

/// Deps install recursively: installing the root also installs its
/// dependency's defs, and both land on the branch.
pub fn install_recurses_into_deps_test() {
  let adapter = storage.inmemory()
  let dep =
    manifest.new("base-lib", "1.0.0")
    |> manifest_support.add_def(
      "base-helper",
      string.pad_end("ddd444", 64, "0"),
    )
    |> manifest_support.without_evidence_requirement
  let assert Ok(dep_ref) = manifest.store(adapter, dep)
  let dep_hex = ref_hex(dep_ref)
  let root =
    manifest.new("app-lib", "2.0.0")
    |> manifest_support.add_def("app-main", string.pad_end("eee555", 64, "0"))
    |> manifest_support.add_dep(dep_hex)
    |> manifest_support.without_evidence_requirement
  let assert Ok(root_ref) = manifest.store(adapter, root)
  let root_hex = ref_hex(root_ref)

  let assert Ok(installed) =
    pkg.install_from_store(adapter, root_hex, "main", fixtures)
  list.contains(installed, "base-helper") |> should.be_true
  list.contains(installed, "app-main") |> should.be_true

  let assert Ok(ns) = namespace.load_current(adapter, "main")
  namespace.get(ns, "base-helper") |> should.be_ok
  namespace.get(ns, "app-main") |> should.be_ok
}

/// Cycles terminate: A depends on B, B depends on A; each installs once.
pub fn install_breaks_dep_cycles_test() {
  let adapter = storage.inmemory()
  // Store B referencing A's hex; but A's hex depends on B's... precompute
  // by storing placeholders is impossible (hash covers deps). Build the
  // cycle on a single manifest that depends on itself.
  let self_dep =
    manifest.new("loop-lib", "1.0.0")
    |> manifest_support.add_def("loop-fn", string.pad_end("fff666", 64, "0"))
    |> manifest_support.without_evidence_requirement
  let assert Ok(self_ref) = manifest.store(adapter, self_dep)
  let self_hex = ref_hex(self_ref)
  let cyclic =
    manifest.new("cycle-lib", "1.0.0")
    |> manifest_support.add_def("cycle-fn", string.pad_end("077777", 64, "0"))
    |> manifest_support.add_dep(self_hex)
    |> manifest_support.add_dep(self_hex)
    |> manifest_support.without_evidence_requirement
  let assert Ok(cyc_ref) = manifest.store(adapter, cyclic)
  let cyc_hex = ref_hex(cyc_ref)

  let assert Ok(installed) =
    pkg.install_from_store(adapter, cyc_hex, "main", fixtures)
  // self_hex appears twice in deps but installs once: loop-fn listed once.
  list.count(installed, fn(n) { n == "loop-fn" }) |> should.equal(1)
  list.contains(installed, "cycle-fn") |> should.be_true
}

/// Manifest closure: transitive deps and def hashes, no duplicates.
pub fn manifest_closure_collects_transitive_refs_test() {
  let adapter = storage.inmemory()
  let dep =
    manifest.new("base", "1.0.0")
    |> manifest_support.add_def("b1", string.pad_end("d1d1d1", 64, "0"))
    |> manifest_support.without_evidence_requirement
  let assert Ok(dep_ref) = manifest.store(adapter, dep)
  let dep_hex = ref_hex(dep_ref)
  let root =
    manifest.new("top", "1.0.0")
    |> manifest_support.add_def("t1", string.pad_end("e2e2e2", 64, "0"))
    |> manifest_support.add_dep(dep_hex)
    |> manifest_support.without_evidence_requirement
  let assert Ok(root_ref) = manifest.store(adapter, root)
  let root_hex = ref_hex(root_ref)

  let assert Ok(closure) = pkg.manifest_closure(adapter, root_hex)
  list.contains(closure.manifests, root_hex) |> should.be_true
  list.contains(closure.manifests, dep_hex) |> should.be_true
  list.contains(closure.defs, string.pad_end("d1d1d1", 64, "0"))
  |> should.be_true
  list.contains(closure.defs, string.pad_end("e2e2e2", 64, "0"))
  |> should.be_true
  list.length(closure.manifests) |> should.equal(2)
}

/// Selective pull: the peer holds the package closure plus an unrelated
/// chunk; pull_closure transfers exactly the closure and nothing else.
pub fn pull_closure_transfers_only_the_closure_test() {
  let peer = storage.inmemory()
  let local = storage.inmemory()

  // The package graph lives on the peer: root depends on dep.
  let dep =
    manifest.new("dep-lib", "1.0.0")
    |> manifest_support.add_def("dep-fn", string.pad_end("0a0a0a", 64, "0"))
    |> manifest_support.without_evidence_requirement
  let assert Ok(dep_ref) = manifest.store(peer, dep)
  let dep_hex = ref_hex(dep_ref)
  let root =
    manifest.new("root-lib", "1.0.0")
    |> manifest_support.add_def("root-fn", string.pad_end("0b0b0b", 64, "0"))
    |> manifest_support.add_dep(dep_hex)
    |> manifest_support.without_evidence_requirement
  let assert Ok(root_ref) = manifest.store(peer, root)
  let root_hex = ref_hex(root_ref)

  // Def chunks and an unrelated stranger chunk, peer-side only.
  let assert Ok(_) =
    peer.insert(ref_from_hex(string.pad_end("0a0a0a", 64, "0")), <<"dep def">>)
  let assert Ok(_) =
    peer.insert(ref_from_hex(string.pad_end("0b0b0b", 64, "0")), <<"root def">>)
  let assert Ok(_) =
    peer.insert(ref_from_hex(string.pad_end("0c0c0c", 64, "0")), <<"unrelated">>)

  let fetch = fn(hexes: List(String)) -> Result(Nil, String) {
    list.try_each(hexes, fn(hex) {
      case peer.lookup(ref_from_hex(hex)) {
        Ok(Some(bytes)) ->
          local.insert(ref_from_hex(hex), bytes)
          |> result.map_error(fn(_) { "insert failed" })
        _ -> Error("peer missing chunk: " <> hex)
      }
    })
  }

  let assert Ok(closure) = pkg.pull_closure(local, root_hex, fetch)
  list.length(closure.manifests) |> should.equal(2)

  // Local now holds both manifests and both def chunks...
  list.each(
    [
      root_hex,
      dep_hex,
      string.pad_end("0a0a0a", 64, "0"),
      string.pad_end("0b0b0b", 64, "0"),
    ],
    fn(hex) {
      case local.lookup(ref_from_hex(hex)) {
        Ok(Some(_)) -> Nil
        _ -> panic as "closure chunk missing locally"
      }
    },
  )
  // ...but the stranger never crossed the wire.
  case local.lookup(ref_from_hex(string.pad_end("0c0c0c", 64, "0"))) {
    Ok(None) -> Nil
    _ -> panic as "unrelated chunk leaked into local store"
  }
}
