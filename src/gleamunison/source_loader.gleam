//// Parse a definitions-only source payload with the bootstrap environment.
//// Evaluation belongs to the test/evidence phase, not source admission.

import gleam/result
import gleamunison/elab_types.{type SurfaceDef}
import gleamunison/lexer
import gleamunison/repl_eval
import gleamunison/types.{type TypeCache, empty_cache}
import gleamunison/verify

pub type LoadedSource {
  LoadedSource(
    cache: TypeCache,
    definitions: List(#(String, SurfaceDef)),
    names: List(String),
  )
}

pub fn load(source: String) -> Result(LoadedSource, String) {
  let tokens = lexer.tokenize(source)
  use exprs <- result.try(
    verify.parse_all_sexprs(tokens, [])
    |> result.map_error(fn(e) { "Parse Error: " <> lexer.describe_error(e) }),
  )
  use terms <- result.try(
    verify.terms_from_sexprs(exprs, [])
    |> result.map_error(fn(e) {
      "S-Expression Error: " <> lexer.describe_error(e)
    }),
  )
  use terms <- result.try(verify.require_forms(terms))
  let init_defs = verify.get_init_defs()
  use #(cache, bootstrap) <- result.try(repl_eval.bootstrap_defs(
    init_defs,
    empty_cache(),
  ))
  use #(cache, definitions) <- result.try(verify.fold_defines(
    terms,
    cache,
    bootstrap,
  ))
  Ok(LoadedSource(cache:, definitions:, names: verify.defined_names(terms, [])))
}
