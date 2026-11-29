import gleam/int
import gleam/io

@external(erlang, "gleamunison_http", "start_server_result")
fn ffi_start_server(port: Int) -> Result(Nil, String)

pub fn start_server(port: Int) -> Result(Nil, String) {
  io.println(
    "Starting Gleamunison web server on port " <> int.to_string(port) <> "...",
  )
  ffi_start_server(port)
}
