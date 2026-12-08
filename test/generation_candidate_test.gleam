//// The source ceiling is owned by `max_source_bytes`; the refusal sentence must
//// name that number rather than restating it, so a const bump cannot leave the
//// words behind.

import gleam/int
import gleam/string
import gleamunison/generation_candidate
import gleeunit/should

fn envelope(source: String) -> String {
  "{\"source\":\"" <> source <> "\",\"signature\":\"sig\"}"
}

pub fn oversized_source_refusal_names_the_owned_ceiling_test() {
  let source = string.repeat("a", generation_candidate.max_source_bytes + 1)
  let assert Error(message) =
    generation_candidate.decode(envelope(source), "sig")
  string.contains(message, int.to_string(generation_candidate.max_source_bytes))
  |> should.be_true
}

pub fn source_at_the_ceiling_is_accepted_test() {
  let source = string.repeat("a", generation_candidate.max_source_bytes)
  let assert Ok(accepted) = generation_candidate.decode(envelope(source), "sig")
  string.length(accepted) |> should.equal(generation_candidate.max_source_bytes)
}
