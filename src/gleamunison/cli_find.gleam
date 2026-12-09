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

pub fn command(args: List(String)) -> Result(Nil, #(Int, String)) {
  case parse_args(args, [], [], 10) {
    Error(err) -> Error(err)
    Ok(#(query, loads, limit)) ->
      case query {
        "" ->
          Error(#(
            cli_result.refused,
            "usage: gleam run -- find <intent> [--load file.lisp ...] [--limit N]",
          ))
        _ -> run(query, loads, limit)
      }
  }
}

/// Every failure here is a refusal: the command understood the flags and
/// declined them. The store is not touched until `run`.
fn parse_args(
  args: List(String),
  query_parts: List(String),
  loads: List(String),
  limit: Int,
) -> Result(#(String, List(String), Int), #(Int, String)) {
  case args {
    [] ->
      Ok(#(
        list.reverse(query_parts) |> string.join(" "),
        list.reverse(loads),
        limit,
      ))
    ["--load", path, ..rest] ->
      parse_args(rest, query_parts, [path, ..loads], limit)
    ["--load"] -> Error(#(cli_result.refused, cli_lifecycle.load_needs_a_path))
    ["--limit", n, ..rest] ->
      case int.parse(n) {
        Ok(l) if l > 0 -> parse_args(rest, query_parts, loads, l)
        Ok(_) -> Error(#(cli_result.refused, "--limit must be positive"))
        Error(_) -> Error(#(cli_result.refused, "--limit needs a number"))
      }
    ["--limit"] -> Error(#(cli_result.refused, "--limit needs a number"))
    [word, ..rest] -> parse_args(rest, [word, ..query_parts], loads, limit)
  }
}

fn run(
  query: String,
  loads: List(String),
  limit: Int,
) -> Result(Nil, #(Int, String)) {
  case mcp_session.boot_configured() {
    Error(err) ->
      Error(#(
        cli_result.unresolvable,
        "find: cannot read selected store: " <> err,
      ))
    Ok(state) ->
      case load_all(state, loads) {
        // A --load path that will not read named a file that is absent.
        Error(err) -> Error(#(cli_result.unresolvable, err))
        Ok(loaded) -> {
          let hits = mcp_session.search(loaded, query)
          case list.is_empty(hits) {
            True -> cli_result.success_coded("no definitions match: " <> query)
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
