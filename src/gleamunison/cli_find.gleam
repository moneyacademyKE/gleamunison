//// `gleamunison find <intent> [--load file.lisp ...] [--limit N]` —
//// search the codebase by intent: describe what you want, get the names,
//// kinds and content hashes of definitions that already do it. The hash
//// is the dependency: reference it instead of writing a new function.

import gleam/float
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleamunison/cli_lifecycle
import gleamunison/cli_result
import gleamunison/identity
import gleamunison/mcp_session

pub fn command(args: List(String)) -> Result(Nil, String) {
  case parse_args(args, [], [], 10) {
    Error(err) -> Error("find: " <> err)
    Ok(#(query, loads, limit)) ->
      case query {
        "" ->
          Error(
            "usage: gleam run -- find <intent> [--load file.lisp ...] [--limit N]",
          )
        _ -> run(query, loads, limit)
      }
  }
}

fn parse_args(
  args: List(String),
  query_parts: List(String),
  loads: List(String),
  limit: Int,
) -> Result(#(String, List(String), Int), String) {
  case args {
    [] ->
      Ok(#(
        list.reverse(query_parts) |> string.join(" "),
        list.reverse(loads),
        limit,
      ))
    ["--load", path, ..rest] ->
      parse_args(rest, query_parts, [path, ..loads], limit)
    ["--load"] -> Error(cli_lifecycle.load_needs_a_path)
    ["--limit", n, ..rest] ->
      case int.parse(n) {
        Ok(l) if l > 0 -> parse_args(rest, query_parts, loads, l)
        Ok(_) -> Error("--limit must be positive")
        Error(_) -> Error("--limit needs a number")
      }
    ["--limit"] -> Error("--limit needs a number")
    [word, ..rest] -> parse_args(rest, [word, ..query_parts], loads, limit)
  }
}

fn run(query: String, loads: List(String), limit: Int) -> Result(Nil, String) {
  case mcp_session.boot_configured() {
    Error(err) -> Error("find: cannot read selected store: " <> err)
    Ok(state) ->
      case load_all(state, loads) {
        Error(err) -> Error(err)
        Ok(loaded) -> {
          let hits = mcp_session.search(loaded, query)
          case list.is_empty(hits) {
            True -> cli_result.success("no definitions match: " <> query)
            False -> {
              hits
              |> list.take(limit)
              |> list.each(fn(hit) {
                let ref = case hit.content_ref_hex {
                  Some(content) -> identity.short_hash_hex(content)
                  None -> "-"
                }
                io.println(
                  hit.name
                  <> "  :  "
                  <> hit.kind
                  <> "  #"
                  <> ref
                  <> "  "
                  <> hit.origin
                  <> "  "
                  <> float.to_string(float.to_precision(hit.score, 2)),
                )
              })
              Ok(Nil)
            }
          }
        }
      }
  }
}

fn load_all(
  state: mcp_session.SessionState,
  loads: List(String),
) -> Result(mcp_session.SessionState, String) {
  list.try_fold(loads, state, fn(s, path) { mcp_session.load_file(s, path) })
}
