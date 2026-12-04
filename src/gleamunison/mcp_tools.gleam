//// Shared MCP tool argument and result codecs.

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/list
import gleam/string
import gleamunison/json

/// Why a required string argument was refused. The distinction is the point:
/// a missing key, a value of the wrong type, and an empty string are three
/// different things the caller said, and each boundary renders them in its
/// own vocabulary. One owner of the decision, many renderings.
pub type StringArgError {
  Missing(key: String)
  NotAString(key: String)
  Empty(key: String)
}

pub fn names_json(names: List(String)) -> String {
  let parts = list.map(names, json.json_quote)
  json.array(parts)
}

pub fn string_arg(
  args: Dict(String, Dynamic),
  key: String,
) -> Result(String, String) {
  case string_arg_typed(args, key) {
    Ok(value) -> Ok(value)
    Error(Missing(k)) -> Error("missing argument: " <> k)
    Error(NotAString(k)) -> Error("argument must be a string: " <> k)
    Error(Empty(k)) -> Error("empty argument: " <> k)
  }
}

/// The one owner of "read a required String argument". Says WHICH thing went
/// wrong; callers pick their own sentence. A boundary that accepts an empty
/// string uses this directly, one that does not uses `non_empty_string_arg`.
pub fn string_arg_typed(
  args: Dict(String, Dynamic),
  key: String,
) -> Result(String, StringArgError) {
  case dict.get(args, key) {
    Error(_) -> Error(Missing(key))
    Ok(dyn) ->
      case decode.run(dyn, decode.string) {
        Ok(value) -> Ok(value)
        Error(_) -> Error(NotAString(key))
      }
  }
}

/// A required argument that must also carry text once trimmed. The value is
/// returned untrimmed: the caller decides whether to normalize it.
pub fn non_empty_string_arg(
  args: Dict(String, Dynamic),
  key: String,
) -> Result(String, StringArgError) {
  case string_arg_typed(args, key) {
    Error(error) -> Error(error)
    Ok(value) ->
      case string.trim(value) {
        "" -> Error(Empty(key))
        _ -> Ok(value)
      }
  }
}
