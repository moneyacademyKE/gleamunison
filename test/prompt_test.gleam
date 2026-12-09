import gleam/bit_array
import gleam/list
import gleam/string
import gleamunison/codebase
import gleamunison/identity.{Ref, hash_bytes, hash_to_bytes, ref_hex}
import gleamunison/prompt

pub fn put_then_get_roundtrip_test() {
  let cb = codebase.empty()
  let assert Ok(#(cb, ref)) =
    prompt.put_checked(cb, "You are a helpful assistant.")
  let assert Ok(got) = prompt.get(cb, ref)
  let assert True = got == "You are a helpful assistant."
}

pub fn same_template_same_hash_test() {
  let cb = codebase.empty()
  let assert Ok(#(cb, ref1)) = prompt.put_checked(cb, "Summarize {{topic}}")
  let assert Ok(#(_cb, ref2)) = prompt.put_checked(cb, "Summarize {{topic}}")
  let assert True = ref1 == ref2
}

pub fn different_templates_different_hashes_test() {
  let cb = codebase.empty()
  let assert Ok(#(cb, ref1)) = prompt.put_checked(cb, "Summarize {{topic}}")
  let assert Ok(#(_cb, ref2)) = prompt.put_checked(cb, "Translate {{topic}}")
  let assert False = ref1 == ref2
}

pub fn hash_is_the_audit_identity_test() {
  let cb = codebase.empty()
  let assert Ok(#(_cb, ref)) = prompt.put_checked(cb, "Hello")
  // identity is the content hash itself, displayable for traces
  let assert True = string.length(ref_hex(ref)) == 64
}

pub fn render_substitutes_vars_test() {
  let cb = codebase.empty()
  let assert Ok(#(cb, ref)) =
    prompt.put_checked(cb, "Summarize {{topic}} in {{style}} style.")
  let assert Ok(template) = prompt.get(cb, ref)
  let assert Ok(rendered) =
    prompt.render(template, [#("topic", "effects"), #("style", "haiku")])
  let assert True = rendered == "Summarize effects in haiku style."
}

pub fn render_missing_var_names_it_test() {
  let cb = codebase.empty()
  let assert Ok(#(cb, ref)) = prompt.put_checked(cb, "Summarize {{topic}}")
  let assert Ok(template) = prompt.get(cb, ref)
  let assert Error(prompt.MissingVar(name)) = prompt.render(template, [])
  let assert True = name == "topic"
}

pub fn render_does_not_html_escape_test() {
  let cb = codebase.empty()
  let assert Ok(#(cb, ref)) = prompt.put_checked(cb, "Input: {{payload}}")
  let assert Ok(template) = prompt.get(cb, ref)
  let assert Ok(rendered) =
    prompt.render(template, [#("payload", "<b>bold</b>")])
  let assert True = rendered == "Input: <b>bold</b>"
}

pub fn get_unknown_ref_is_not_found_test() {
  let cb = codebase.empty()
  let assert Ok(#(_cb, ref)) = prompt.put_checked(codebase.empty(), "elsewhere")
  let assert Error(prompt.NotFound) = prompt.get(cb, ref)
}

pub fn put_joins_the_dag_test() {
  let cb = codebase.empty()
  let assert Ok(#(cb, ref)) = prompt.put_checked(cb, "in the dag")
  let assert Ok(refs) = codebase.get_adapter(cb).list_refs()
  let assert True = list.contains(refs, ref)
}

pub fn vars_extraction_dedups_test() {
  let vs = prompt.vars("{{a}} and {{b}} and {{a}} again")
  let assert True = list.contains(vs, "a")
  let assert True = list.contains(vs, "b")
  let assert True = list.length(vs) == 2
}

pub fn describe_error_renders_sentences_test() {
  let assert "prompt not found" = prompt.describe_error(prompt.NotFound)
  let assert "prompt unreadable" = prompt.describe_error(prompt.Unreadable)
  let assert "missing template variable: signature" =
    prompt.describe_error(prompt.MissingVar("signature"))
  let assert "lookup failed" =
    prompt.describe_error(prompt.Storage("lookup failed"))
}

// --- prompt domain ownership ---

@external(erlang, "gleamunison_cas", "verify")
fn cas_verify(ref: BitArray, bytes: BitArray) -> Result(Nil, String)

@external(erlang, "gleamunison_ffi", "prompt_domain")
fn prompt_domain() -> String

pub fn prompt_domain_is_the_only_spelling_test() {
  // The owner carries the one literal.
  let assert "promptdef:" = prompt_domain()
  let template = "Hello {{name}}"
  let bytes = bit_array.from_string(template)
  // The producer hashes exactly domain ++ bytes...
  let assert Ok(#(_cb, ref)) = prompt.put_checked(codebase.empty(), template)
  let Ref(inner) = ref
  let assert True =
    inner
    == hash_bytes(
      bit_array.concat([
        bit_array.from_string(prompt_domain()),
        bytes,
      ]),
    )
  // ...and the CAS verifier admits that same ref for those bytes.
  let assert Ok(Nil) = cas_verify(hash_to_bytes(inner), bytes)
  // A ref under a different domain is refused: the domain is load-bearing.
  let assert Error(_) =
    cas_verify(
      hash_to_bytes(
        hash_bytes(bit_array.concat([bit_array.from_string("other:"), bytes])),
      ),
      bytes,
    )
  let assert 64 = string.length(ref_hex(ref))
}
