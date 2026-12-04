import gleamunison/mcp_tools
import gleamunison/mcp_write
import gleeunit/should

import gleam/dict
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/string
import gleamunison/mcp.{type Tool, NoReply, Respond, Tool}

fn stub_tools() -> List(Tool) {
  [
    Tool(
      name: "echo",
      description: "echoes the text argument",
      handler: fn(args: dict.Dict(String, Dynamic)) {
        case dict.get(args, "text") {
          Ok(dyn) -> {
            let assert Ok(text) = decode.run(dyn, decode.string)
            Ok("echo: " <> text)
          }
          Error(_) -> Error("missing text argument")
        }
      },
    ),
    Tool(name: "fail", description: "always fails", handler: fn(_) {
      Error("boom")
    }),
  ]
}

fn server() -> mcp.Server {
  mcp.Server(name: "gleamunison-test", version: "0.0.1", tools: stub_tools())
}

pub fn initialize_test() {
  let req =
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}"
  let assert Respond(body) = mcp.handle_message(server(), req)
  let assert True = string.contains(body, "\"id\":1")
  let assert True = string.contains(body, "gleamunison-test")
  let assert True = string.contains(body, "protocolVersion")
}

pub fn initialized_notification_no_reply_test() {
  let req = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"
  let assert NoReply = mcp.handle_message(server(), req)
}

pub fn tools_list_test() {
  let req = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}"
  let assert Respond(body) = mcp.handle_message(server(), req)
  let assert True = string.contains(body, "\"name\":\"echo\"")
  let assert True = string.contains(body, "\"name\":\"fail\"")
  let assert True = string.contains(body, "inputSchema")
}

pub fn tools_call_ok_test() {
  let req =
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"hi\"}}}"
  let assert Respond(body) = mcp.handle_message(server(), req)
  let assert True = string.contains(body, "echo: hi")
  let assert True = string.contains(body, "\"isError\":false")
}

pub fn tools_call_handler_error_test() {
  let req =
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"fail\",\"arguments\":{}}}"
  let assert Respond(body) = mcp.handle_message(server(), req)
  let assert True = string.contains(body, "boom")
  let assert True = string.contains(body, "\"isError\":true")
}

pub fn tools_call_unknown_tool_test() {
  let req =
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\",\"arguments\":{}}}"
  let assert Respond(body) = mcp.handle_message(server(), req)
  let assert True = string.contains(body, "\"isError\":true")
  let assert True = string.contains(body, "nope")
}

pub fn unknown_method_test() {
  let req = "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"frobnicate\"}"
  let assert Respond(body) = mcp.handle_message(server(), req)
  let assert True = string.contains(body, "-32601")
  let assert True = string.contains(body, "\"id\":6")
}

pub fn invalid_json_test() {
  let assert Respond(body) = mcp.handle_message(server(), "{not json")
  let assert True = string.contains(body, "-32700")
  let assert True = string.contains(body, "\"id\":null")
}

// A required string argument has three ways to be wrong, and the codec that
// owns the decision must say which one. The bug this pins: a hand-rolled copy
// reported a present-but-non-string value as "missing", so the caller could
// not tell a typo from an absent field.
pub fn string_argument_distinguishes_missing_type_and_empty_test() {
  let args =
    dict.from_list([
      #("present", dynamic.string("value")),
      #("blank", dynamic.string("  ")),
      #("number", dynamic.int(7)),
    ])
  let assert Ok("value") = mcp_tools.non_empty_string_arg(args, "present")
  let assert Error(mcp_tools.Missing("absent")) =
    mcp_tools.non_empty_string_arg(args, "absent")
  let assert Error(mcp_tools.NotAString("number")) =
    mcp_tools.non_empty_string_arg(args, "number")
  let assert Error(mcp_tools.Empty("blank")) =
    mcp_tools.non_empty_string_arg(args, "blank")
  // The sentence form the session tools and agent_publish share.
  let assert Error("argument must be a string: number") =
    mcp_tools.string_arg(args, "number")
}

// The publish boundary used to report a present-but-non-string source with the
// same sentence as a missing one. The owner distinguishes them, and this pins
// that the boundary reports the distinction rather than flattening it.
pub fn publish_argument_reports_a_wrong_type_as_a_type_error_test() {
  let tool = mcp_write.tool()
  let assert Error(message) =
    tool.handler(dict.from_list([#("source", dynamic.int(7))]))
  string.contains(message, "must be a string") |> should.be_true
  string.contains(message, "missing") |> should.be_false
}
