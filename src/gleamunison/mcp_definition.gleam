//// Agent-facing definition identity: `ref` is stored/elaborated content;
//// `name_ref` is the distinct dependency/module handle. Origin is explicit.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleamunison/agent_read_model.{type Entry}
import gleamunison/codebase
import gleamunison/codebase_index
import gleamunison/elab_types.{type SurfaceDef}
import gleamunison/identity
import gleamunison/json
import gleamunison/test_runner
import gleamunison/types.{type TypeCache}

pub fn content_hex(
  cache: TypeCache,
  defs: List(#(String, SurfaceDef)),
  entry: Entry,
) -> Option(String) {
  case agent_read_model.stored_ref(entry) {
    Some(ref) -> {
      let identity.Ref(hash) = ref
      Some(identity.hash_to_debug_string(hash))
    }
    None ->
      case
        test_runner.elaborated_def_for(
          agent_read_model.name(entry),
          defs,
          cache,
        )
      {
        Error(_) -> None
        Ok(definition) ->
          Some(
            identity.hash_to_debug_string(codebase.hash_of_definition(
              definition,
            )),
          )
      }
  }
}

pub fn defs_json(cache: TypeCache, entries: List(Entry)) -> String {
  let defs = agent_read_model.definitions(entries)
  let parts = list.map(entries, fn(entry) { json(cache, defs, entry) })
  "[" <> string.join(parts, ",") <> "]"
}

/// The MCP definition identity wire shape: name, kind, ref, name_ref,
/// origin and branch, with an optional trailing score. One owner, so the
/// definitions surface and the search surface cannot drift on key order,
/// key set, or escaping.
pub fn identity_json(
  name: String,
  kind: String,
  ref: Option(String),
  name_ref: String,
  origin: String,
  branch: Option(String),
  score: Option(String),
) -> String {
  let score_field = case score {
    None -> ""
    Some(s) -> ",\"score\":" <> s
  }
  "{\"name\":"
  <> json.json_quote(name)
  <> ",\"kind\":"
  <> json.json_quote(kind)
  <> ",\"ref\":"
  <> json.quote_option(ref)
  <> ",\"name_ref\":"
  <> json.json_quote(name_ref)
  <> ",\"origin\":"
  <> json.json_quote(origin)
  <> ",\"branch\":"
  <> json.quote_option(branch)
  <> score_field
  <> "}"
}

pub fn json(
  cache: TypeCache,
  defs: List(#(String, SurfaceDef)),
  entry: Entry,
) -> String {
  let #(origin, branch) = agent_read_model.origin_label(entry)
  identity_json(
    agent_read_model.name(entry),
    codebase_index.kind_of_entry(entry),
    content_hex(cache, defs, entry),
    codebase_index.ref_hex_entry(entry),
    origin,
    branch,
    None,
  )
}
