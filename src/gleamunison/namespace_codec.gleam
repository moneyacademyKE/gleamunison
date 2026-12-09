//// Canonical byte codecs for namespace snapshots and branch heads.
//// This module knows data and refs, not branch mutation or storage policy.

import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleamunison/identity.{type DefinitionRef, parse_ref_hex, ref_hex}

fn hex_ref(text: String) -> Result(DefinitionRef, Nil) {
  parse_ref_hex(text) |> result.replace_error(Nil)
}

/// The one base64-text codec: padded base64 of the UTF-8 bytes; decode
/// collapses every failure (bad base64, invalid UTF-8) to Nil.
pub fn encode_text(text: String) -> String {
  bit_array.base64_encode(bit_array.from_string(text), True)
}

pub fn decode_text(text: String) -> Result(String, Nil) {
  use bits <- result.try(bit_array.base64_decode(text))
  bit_array.to_string(bits)
}

pub fn serialize_bindings(bindings: Dict(String, DefinitionRef)) -> BitArray {
  let lines =
    dict.to_list(bindings)
    |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
    |> list.map(fn(pair) { encode_text(pair.0) <> ":" <> ref_hex(pair.1) })
  bit_array.from_string(string.join(["ns", "1", ..lines], "\n"))
}

pub fn parse_bindings(
  bytes: BitArray,
) -> Result(Dict(String, DefinitionRef), Nil) {
  use text <- result.try(bit_array.to_string(bytes))
  case string.split(text, "\n") {
    ["ns", "1", ..lines] -> {
      use pairs <- result.try(
        list.try_fold(lines, [], fn(acc, line) {
          case string.split(line, ":") {
            [name_b64, hex] -> {
              use name <- result.try(decode_text(name_b64))
              use ref <- result.try(hex_ref(hex))
              Ok([#(name, ref), ..acc])
            }
            _ -> Error(Nil)
          }
        }),
      )
      Ok(dict.from_list(pairs))
    }
    _ -> Error(Nil)
  }
}

pub fn serialize_head(
  branch: String,
  seq: Int,
  ns_ref: DefinitionRef,
  prev: Option(DefinitionRef),
) -> BitArray {
  let prev_hex = case prev {
    Some(ref) -> ref_hex(ref)
    None -> "-"
  }
  bit_array.from_string(string.join(
    [
      "head",
      "1",
      encode_text(branch),
      int.to_string(seq),
      ref_hex(ns_ref),
      prev_hex,
    ],
    ":",
  ))
}

pub fn parse_head(
  bytes: BitArray,
) -> Result(#(String, Int, DefinitionRef, Option(DefinitionRef)), Nil) {
  use text <- result.try(bit_array.to_string(bytes))
  case string.split(text, ":") {
    ["head", "1", branch_b64, seq_text, ns_hex, prev_hex] -> {
      use branch <- result.try(decode_text(branch_b64))
      use seq <- result.try(int.parse(seq_text) |> result.replace_error(Nil))
      use ns_ref <- result.try(hex_ref(ns_hex))
      use prev <- result.try(case prev_hex {
        "-" -> Ok(None)
        hex -> hex_ref(hex) |> result.map(Some)
      })
      Ok(#(branch, seq, ns_ref, prev))
    }
    _ -> Error(Nil)
  }
}

/// The sync wire's chunk-key vocabulary. The emitter (`cli_sync`) and the
/// importer (`namespace`) both ask here, so a prefix cannot change on one
/// side only.
pub const pointer_prefix = "pointer:"

pub const chunk_prefix = "chunk:"

/// The pointer cell's key. Its body is the branch name, not a ref: the
/// pointer ref is derivable from the name.
pub fn pointer_key(branch: String) -> String {
  pointer_prefix <> branch
}

pub fn chunk_key(hex: String) -> String {
  chunk_prefix <> hex
}

pub fn is_pointer_key(key: String) -> Bool {
  string.starts_with(key, pointer_prefix)
}

pub fn is_chunk_key(key: String) -> Bool {
  string.starts_with(key, chunk_prefix)
}

/// The branch name inside a pointer key. The offset is the prefix's
/// grapheme length, the unit `string.drop_start` counts, so the number
/// cannot drift from the literal and a multi-byte prefix would still work.
pub fn pointer_body(key: String) -> String {
  string.drop_start(key, string.length(pointer_prefix))
}

pub fn chunk_body(key: String) -> String {
  string.drop_start(key, string.length(chunk_prefix))
}
