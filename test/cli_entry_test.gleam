import gleamunison
import gleeunit/should

/// No argument is the one legitimate use of the default: a value, not a
/// stand-in for a missing one.
pub fn omitted_port_is_the_default_test() {
  gleamunison.server_port([])
  |> should.equal(Ok(8080))
}

pub fn given_port_is_the_port_test() {
  gleamunison.server_port(["9000"])
  |> should.equal(Ok(9000))
}

/// `server 9000 extra` used to bind 8080: the extra argument sent it down the
/// sentinel fallthrough, dropping the port that was typed.
pub fn extra_argument_is_a_usage_refusal_test() {
  gleamunison.server_port(["9000", "extra"])
  |> should.equal(Error("usage: gleam run -- server [port]"))
}

/// `server abc` used to bind 8080 without a word.
pub fn junk_port_is_a_usage_refusal_test() {
  gleamunison.server_port(["abc"])
  |> should.equal(Error("usage: gleam run -- server [port]"))
}
