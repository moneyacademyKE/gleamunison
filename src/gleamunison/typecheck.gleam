import gleam/dict
import gleam/list
import gleamunison/ast
import gleamunison/elab_def
import gleamunison/elab_types.{type ElaborateError, InferFailed}
import gleamunison/identity.{ref_hex}
import gleamunison/infer_helper.{normalize_type}
import gleamunison/inference.{infer_term}
import gleamunison/types.{type TypeCache, CTTerm}

pub fn typecheck_unit(
  unit: ast.Unit,
  cache: TypeCache,
) -> Result(#(ast.Unit, TypeCache), ElaborateError) {
  let ast.Unit(root: _, defs:) = unit
  case
    list.try_fold(defs, cache, fn(current_cache, kv) {
      let #(ref, def) = kv
      case def {
        ast.TermDef(term:, typ:) -> {
          case infer_term(term, current_cache) {
            Ok(inferred) -> {
              case normalize_type(inferred) == normalize_type(typ) {
                True -> {
                  let next_cache =
                    types.TypeCache(dict.insert(
                      current_cache.entries,
                      ref,
                      CTTerm(typ),
                    ))
                  Ok(next_cache)
                }
                False -> {
                  Error(InferFailed("Type mismatch for " <> ref_hex(ref)))
                }
              }
            }
            Error(e) -> Error(InferFailed(elab_def.render_inference_error(e)))
          }
        }
        _ -> Ok(current_cache)
      }
    })
  {
    Ok(final_cache) -> Ok(#(unit, final_cache))
    Error(e) -> Error(e)
  }
}
