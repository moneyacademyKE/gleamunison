//// Shared LSP types and response builders. Both the protocol core
//// (lsp.gleam) and the language features (lsp_features.gleam) need them;
//// keeping them here breaks the import cycle between the two.

import gleam/dict
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/option.{type Option}
import gleam/result
import gleamunison/json

/// Server state: the open documents. Stateless services can't answer
/// "what is THIS symbol in THIS file" — hover/definition/completion read
/// the document the client opened.
pub type State {
  State(docs: dict.Dict(String, String))
}

pub fn new_state() -> State {
  State(docs: dict.new())
}

pub fn open_doc(state: State, uri: String, text: String) -> State {
  State(docs: dict.insert(state.docs, uri, text))
}

pub type Message {
  Message(
    id: Option(Dynamic),
    method: String,
    params: dict.Dict(String, Dynamic),
  )
}

/// The textDocument reference and its uri — one protocol fact, one owner.
/// Both the protocol core and the language features hand in the same
/// params map and need the same two facts: the uri, and the raw object so
/// a caller can decode further fields (document text) without a second
/// lookup. A missing "textDocument" and a non-string uri both fail as Nil.
pub fn text_document(
  params: dict.Dict(String, Dynamic),
) -> Result(#(String, Dynamic), Nil) {
  use doc_dyn <- result.try(dict.get(params, "textDocument"))
  let uri_decoder = {
    use uri <- decode.field("uri", decode.string)
    decode.success(uri)
  }
  use uri <- result.try(case decode.run(doc_dyn, uri_decoder) {
    Ok(u) -> Ok(u)
    Error(_) -> Error(Nil)
  })
  Ok(#(uri, doc_dyn))
}

pub fn respond(id: Dynamic, result: String) -> String {
  json.respond(json.id_of_dynamic(id), result)
}

pub fn error_response(id: Dynamic, code: Int, message: String) -> String {
  json.error_respond(json.id_of_dynamic(id), code, message)
}
