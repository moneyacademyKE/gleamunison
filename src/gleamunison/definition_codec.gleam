//// Versioned definition payloads for storage and peer transfer.
//// Structural identity remains codebase.hash_of_definition, not these bytes.

import gleam/bit_array
import gleamunison/ast.{type Definition}

@external(erlang, "gleamunison_definition_codec", "encode")
pub fn encode(definition: Definition) -> BitArray

@external(erlang, "gleamunison_definition_codec", "decode")
pub fn decode(bytes: BitArray) -> Result(Definition, String)

/// The envelope marker, as written by the codec. One spelling, on the owner.
@external(erlang, "gleamunison_definition_codec", "magic")
pub fn magic() -> BitArray

/// Whether a blob claims to be a definition envelope.
///
/// Both store_report and dependency_snapshot ask exactly this question, so they
/// ask it here instead of each re-spelling the marker.
pub fn is_definition(bytes: BitArray) -> Bool {
  bit_array.starts_with(bytes, magic())
}
