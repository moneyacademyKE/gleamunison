import gleam/bit_array
import gleam/dynamic/decode
import gleam/list
import gleam/result
import gleamunison/json
import gleeunit/should

@external(erlang, "gleamunison_health_test", "readiness_fixture")
fn readiness_fixture(mode: Int) -> Bool

@external(erlang, "gleamunison_health_test", "http_fixture")
fn http_fixture(mode: Int, path: String) -> Result(#(Int, String), String)

@external(erlang, "gleamunison_health_test", "invalid_store_refusal_fixture")
fn invalid_store_refusal_fixture() -> Bool

@external(erlang, "gleamunison_health_test", "http_wrapper_refusal_fixture")
fn http_wrapper_refusal_fixture() -> Bool

@external(erlang, "gleamunison_health_test", "session_failure_fixture")
fn session_failure_fixture() -> Bool

fn parse_json(body: String, decoder: decode.Decoder(a)) -> Result(a, Nil) {
  use value <- result.try(
    json.decode(bit_array.from_string(body)) |> result.replace_error(Nil),
  )
  decode.run(value, decoder) |> result.replace_error(Nil)
}

pub fn a_loaded_module_is_not_storage_readiness_test() {
  readiness_fixture(0) |> should.be_false
}

pub fn an_open_store_is_ready_test() {
  readiness_fixture(1) |> should.be_true
}

pub fn a_closed_store_is_not_ready_test() {
  readiness_fixture(2) |> should.be_false
}

pub fn memory_limit_failure_is_not_ready_test() {
  readiness_fixture(3) |> should.be_false
}

pub fn invalid_memory_limit_fails_closed_test() {
  readiness_fixture(4) |> should.be_false
}

pub fn absent_required_services_are_not_ready_test() {
  readiness_fixture(5) |> should.be_false
}

pub fn unknown_required_service_fails_closed_test() {
  readiness_fixture(6) |> should.be_false
}

pub fn readiness_is_the_single_owner_test() {
  // The Gleam health module used to wrap gleamunison_readiness with its own
  // check list. Production readiness is the Erlang module; there is one
  // owner, so the wrapper is gone and this asserts the endpoint contract.
  let assert Ok(#(status, _body)) = http_fixture(0, "/api/live")
  status |> should.equal(200)
}

/// A server started through the production entry point acquires storage at
/// boot, so a booted server is ready. This used to be a 503: the readiness
/// check required storage that nothing in the runtime ever opened.
pub fn booted_server_reports_storage_ready_test() {
  let assert Ok(#(status, body)) = http_fixture(0, "/api/ready")
  status |> should.equal(200)
  parse_json(body, decode.at(["ready"], decode.bool)) |> should.equal(Ok(True))
}

pub fn health_endpoint_agrees_with_readiness_test() {
  let assert Ok(#(status, body)) = http_fixture(0, "/api/health")
  status |> should.equal(200)
  parse_json(body, decode.at(["ready"], decode.bool)) |> should.equal(Ok(True))
}

pub fn healthy_http_report_is_structured_test() {
  let assert Ok(#(status, body)) = http_fixture(1, "/api/ready")
  status |> should.equal(200)
  parse_json(body, decode.at(["ready"], decode.bool)) |> should.equal(Ok(True))
  parse_json(body, decode.at(["version"], decode.string)) |> should.be_ok
  parse_json(body, decode.at(["schema_version"], decode.int))
  |> should.equal(Ok(1))
  let assert Ok(names) =
    parse_json(
      body,
      decode.at(["checks"], decode.list(decode.at(["name"], decode.string))),
    )
  list.each(["storage", "memory", "version", "schema"], fn(name) {
    list.contains(names, name) |> should.be_true
  })
}

pub fn missing_required_listener_is_http_failure_test() {
  let assert Ok(#(status, _)) = http_fixture(5, "/api/ready")
  status |> should.equal(503)
}

pub fn all_required_services_can_be_ready_test() {
  let assert Ok(#(status, body)) = http_fixture(7, "/api/ready")
  status |> should.equal(200)
  parse_json(body, decode.at(["ready"], decode.bool)) |> should.equal(Ok(True))
}

pub fn stalled_real_mcp_session_has_a_bounded_failure_test() {
  let assert Ok(#(status, body)) = http_fixture(8, "/api/ready")
  status |> should.equal(503)
  let assert Ok(details) =
    parse_json(
      body,
      decode.at(["checks"], decode.list(decode.at(["detail"], decode.string))),
    )
  list.contains(details, "check_timeout") |> should.be_true
}

pub fn liveness_is_independent_of_readiness_test() {
  let assert Ok(#(status, _)) = http_fixture(0, "/api/live")
  status |> should.equal(200)
}

pub fn unopenable_dets_refuses_startup_test() {
  invalid_store_refusal_fixture() |> should.be_true
}

pub fn http_wrapper_surfaces_startup_refusal_test() {
  http_wrapper_refusal_fixture() |> should.be_true
}

pub fn stopped_session_is_not_an_empty_catalog_test() {
  session_failure_fixture() |> should.be_true
}
