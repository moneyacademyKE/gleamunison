//// `gleamunison publish <file.lisp>` — the evidence turnstile as a command.
//// Every term definition in the file must carry a passing Test attestation
//// on its content hash (put there by `gleamunison test`). Refusal lists
//// exactly the unevidenced definitions. Admission does two things: the def
//// bytes enter the store (so `run <hash>` and peers can resolve them), and
//// .gleamunison/published records name → hash. The hash is the identity:
//// re-publishing a def replaces its old entry.

import gleam/int
import gleam/io
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/string
import gleamunison/cli_lifecycle
import gleamunison/cli_result
import gleamunison/cli_store
import gleamunison/identity.{short_hash_hex}
import gleamunison/publication
import gleamunison/publication_index
import gleamunison/verify

const publish_branch = "main"

// One exit boundary: cli_result owns the stream and the code, so a command
// cannot quietly invent its own.
fn fail(message: String) -> Nil {
  cli_result.fail(message)
}

pub fn command(args: List(String)) -> Nil {
  case args {
    [path] -> run(path)
    _ -> fail("usage: gleam run -- publish <file.lisp>")
  }
}

fn run(path: String) -> Nil {
  case cli_lifecycle.resolve_context(None) {
    Error(reason) -> fail("publish: " <> reason)
    Ok(context) -> publish_with_store(path, context)
  }
}

fn publish_with_store(
  path: String,
  context: cli_lifecycle.StoreContext,
) -> Nil {
  let store_path = cli_lifecycle.store_path(context)
  let manifest_path = cli_lifecycle.manifest_path(context)
  let outcome =
    cli_store.with_dets_mapped(
      store_path,
      fn(adapter) {
        use #(cache, defs, file_names) <- result.try(
          verify.load_defs_file_scoped(path)
          |> result.map_error(fn(err) { "publish: " <> err }),
        )
        let term_names = publication.term_names(defs, file_names)
        use selected <- result.try(
          publication.subjects(term_names, defs, cache)
          |> result.map_error(fn(err) { "publish: " <> err }),
        )
        case
          publication.admit(
            adapter,
            cli_lifecycle.root_dir(context),
            publish_branch,
            selected,
          )
        {
          Error(publication.MissingEvidence(missing)) ->
            Error(refusal_message(path, missing))
          Error(publication.Failed(reason)) -> Error("publish: " <> reason)
          Ok(_) -> Ok(selected)
        }
      },
      fn(message) { publish_store_error(store_path, message) },
    )
  case outcome {
    Error(reason) -> fail(reason)
    Ok(selected) -> {
      write_manifest(manifest_path, selected)
      list.each(selected, fn(subject) {
        io.println(
          "published: "
          <> subject.name
          <> "  #"
          <> short_hash_hex(subject.content_ref),
        )
      })
      io.println(
        "publish: "
        <> int.to_string(list.length(selected))
        <> " definitions admitted by evidence",
      )
    }
  }
}

fn publish_store_error(store_path: String, message: String) -> String {
  let open_prefix = "cannot open store at " <> store_path <> ": "
  case string.starts_with(message, "publish: ") {
    True -> message
    False ->
      case string.starts_with(message, open_prefix) {
        True ->
          "publish: cannot open store: "
          <> string.slice(
            message,
            string.length(open_prefix),
            string.length(message),
          )
        False -> "publish: " <> message
      }
  }
}

// Name the hash of every refused definition. Without it the attestation path
// for an effectful def is unreachable: the hash is what evidence attaches to,
// and publish was the only command that printed one — while refusing to print
// it.
fn refusal_message(path: String, missing: List(publication.Subject)) -> String {
  let names = list.map(missing, fn(subject) { subject.name })
  let hashes =
    list.map(missing, fn(subject) {
      "  " <> subject.name <> "  #" <> subject.content_ref
    })
  "publish: REFUSED — no evidence for: "
  <> string.join(names, ", ")
  <> "\npublish: content hashes (attest these):\n"
  <> string.join(hashes, "\n")
  <> "\npublish: pure defs need `gleam run -- test "
  <> path
  <> "` (evidence attaches to the content hash);"
  <> " effectful defs may instead carry human attestation:"
  <> " `gleam run -- evidence attest <hash> io <note>`"
}

/// Record the admitted subjects in the store-local index. A read failure is a
/// refusal, not an empty index: treating it as empty made a permission failure
/// look like a first publish and rewrote the file with only these subjects,
/// dropping every name the command could not read. The write goes through
/// publication_index's temp-and-rename, so a crash mid-publish leaves the
/// previous index intact instead of half-written.
///
/// Every stage reports through the one phrase the CLI truth contract asserts
/// (scripts/test_cli_truth.clj): reading the index is part of writing it, and
/// the inspected filesystem error carries the actual cause.
fn write_manifest(path: String, selected: List(publication.Subject)) -> Nil {
  case update_index(path, selected) {
    Ok(_) -> Nil
    Error(failure) -> fail("publish: cannot write manifest: " <> failure.detail)
  }
}

fn update_index(
  path: String,
  selected: List(publication.Subject),
) -> Result(Nil, publication_index.Failure) {
  use existing <- result.try(publication_index.read(path))
  let entries =
    list.map(selected, fn(subject) {
      publication_index.Entry(name: subject.name, hash: subject.content_ref)
    })
  publication_index.upsert(path, existing, entries)
}
