import gleam/dict.{type Dict}
import gleamunison/ast
import gleamunison/compile.{compile_definition, module_name_for}
import gleamunison/identity.{type DefinitionRef}
import gleamunison/loader_ffi.{load_binary}
import gleamy/bimap

@external(erlang, "gleamunison_ffi", "module_available")
fn module_available_ffi(mod_name: String) -> Bool

pub type LoaderError {
  CompileFailed(DefinitionRef, message: String)
  LoadFailed(DefinitionRef, message: String)
}

pub fn describe(error: LoaderError) -> String {
  case error {
    CompileFailed(_, message) -> "compile failed: " <> message
    LoadFailed(_, message) -> "load failed: " <> message
  }
}

/// A walk-local compile/load memo. A Loader exists for one operation: one
/// closure walk builds it, uses it, and drops it. `module_names` caches which
/// refs were already compiled and loaded in this walk, `failed` caches which
/// refs already failed. Nothing survives the operation, so no eviction policy
/// is possible here — and soft-purging would not free module-name atoms
/// anyway. The former LRU/soft-purge policy was removed (bk-0eb6, ADR 0021).
pub opaque type Loader {
  Loader(
    module_names: bimap.Bimap(DefinitionRef, String),
    failed: Dict(DefinitionRef, LoaderError),
  )
}

pub fn new_loader() -> Loader {
  Loader(module_names: bimap.new(), failed: dict.new())
}

pub fn is_loaded(ld: Loader, ref: DefinitionRef) -> Bool {
  bimap.has_key(ld.module_names, ref)
}

/// True when the ref's compiled module is already present in this runtime, so
/// loading it is a no-op and the store need not hold it. Genesis builtins ship
/// as m_*.erl sources compiled into the build and the escript archive.
pub fn module_available(ref: DefinitionRef) -> Bool {
  module_available_ffi(module_name_for(ref))
}

@external(erlang, "gleamunison_ffi", "module_exports")
fn module_exports_ffi(mod_name: String) -> Result(List(#(String, Int)), String)

/// Export table of the ref's loaded module, sorted. Locks the compiler's
/// export contract (every definition exports `'$eval'/0`, plus ability op
/// stubs) and backs introspection such as `run --json` on a function.
pub fn exports(ref: DefinitionRef) -> Result(List(#(String, Int)), String) {
  module_exports_ffi(module_name_for(ref))
}

fn compile_and_load(
  ref: DefinitionRef,
  def: ast.Definition,
) -> Result(BitArray, String) {
  case compile_definition(def, ref) {
    Ok(beam) -> Ok(beam)
    Error(e) -> Error(e.reason)
  }
}

pub fn ensure_loaded(
  ld: Loader,
  ref: DefinitionRef,
  def: ast.Definition,
) -> Result(Loader, #(Loader, LoaderError)) {
  case bimap.has_key(ld.module_names, ref) {
    True -> Ok(ld)
    False ->
      case dict.get(ld.failed, ref) {
        Ok(e) -> Error(#(ld, e))
        Error(_) ->
          case compile_and_load(ref, def) {
            Ok(beam) -> {
              let mod_name = module_name_for(ref)
              case load_binary(mod_name, beam) {
                Ok(_) ->
                  Ok(
                    Loader(
                      ..ld,
                      module_names: bimap.insert(ld.module_names, ref, mod_name),
                    ),
                  )
                Error(msg) -> {
                  let err = LoadFailed(ref, msg)
                  Error(#(
                    Loader(..ld, failed: dict.insert(ld.failed, ref, err)),
                    err,
                  ))
                }
              }
            }
            Error(msg) -> {
              let err = CompileFailed(ref, msg)
              Error(#(
                Loader(..ld, failed: dict.insert(ld.failed, ref, err)),
                err,
              ))
            }
          }
      }
  }
}
