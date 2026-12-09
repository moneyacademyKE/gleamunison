//// `gleamunison mcp [port] [--load file.lisp ...]` — boot an MCP session
//// (optionally loading definitions from files) and serve the JSON-RPC
//// endpoint at POST /mcp on the shared HTTP stack.

import gleam/int
import gleam/io
import gleam/list
import gleamunison/cli_lifecycle
import gleamunison/cli_result
import gleamunison/http
import gleamunison/mcp_server

pub fn command(args: List(String)) -> Result(Nil, #(Int, String)) {
  case parse_args(args, 8099, []) {
    Error(err) -> Error(err)
    Ok(#(port, loads)) ->
      case mcp_server.start(loads) {
        // A session that will not boot is a missing dependency, not a
        // declined request.
        Error(err) ->
          Error(#(
            cli_result.unresolvable,
            "mcp: session failed to boot: " <> err,
          ))
        Ok(Nil) -> {
          io.println(
            "MCP endpoint: http://localhost:" <> int.to_string(port) <> "/mcp",
          )
          case http.start_server(port) {
            Ok(Nil) -> Ok(Nil)
            Error(err) -> Error(#(cli_result.unresolvable, "mcp: " <> err))
          }
        }
      }
  }
}

fn parse_args(
  args: List(String),
  port: Int,
  loads: List(String),
) -> Result(#(Int, List(String)), #(Int, String)) {
  case args {
    [] -> Ok(#(port, list.reverse(loads)))
    ["--load", path, ..rest] -> parse_args(rest, port, [path, ..loads])
    ["--load"] -> Error(#(cli_result.refused, cli_lifecycle.load_needs_a_path))
    [arg, ..rest] ->
      case int.parse(arg) {
        Ok(p) if p > 0 && p <= 65_535 -> parse_args(rest, p, loads)
        Ok(_) ->
          Error(#(cli_result.refused, "port must be between 1 and 65535"))
        Error(_) ->
          Error(#(cli_result.refused, cli_lifecycle.unknown_argument(arg)))
      }
  }
}
