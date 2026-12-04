//// Parse a definitions-only source payload with the bootstrap environment.
//// Evaluation belongs to the test/evidence phase, not source admission.

import gleam/result
import gleamunison/elab_types.{type SurfaceDef}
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
  use terms <- result.try(verify.terms_from_content(source))
  let init_defs = verify.get_init_defs()
  let #(cache, bootstrap) = repl_eval.bootstrap_defs(init_defs, empty_cache())
  use #(cache, definitions) <- result.try(verify.fold_defines(
    terms,
    cache,
    bootstrap,
  ))
  Ok(LoadedSource(cache:, definitions:, names: verify.defined_names(terms, [])))
}
