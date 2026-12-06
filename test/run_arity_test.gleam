//// Arity: a function is a value. The compiler emits exactly `'$eval'/0`, so
//// an arity-N definition returns a curried fun and `run` applies it one
//// argument at a time. The declared function type is the arity contract: a
//// call with the wrong count is refused before any dependency work.

import gleam/list
import gleamunison/ast
import gleamunison/codebase
import gleamunison/dynamic_ffi.{to_dynamic}
import gleamunison/genesis
import gleamunison/identity.{type DefinitionRef, Local, Ref}
import gleamunison/run_error
import gleeunit/should
import run_support

fn insert(
  cb: codebase.Codebase,
  definition: ast.Definition,
) -> #(codebase.Codebase, DefinitionRef) {
  let ref = Ref(codebase.hash_of_definition(definition))
  let assert Ok(cb) =
    codebase.insert(cb, ast.Unit(root: ref, defs: [#(ref, definition)]))
  #(cb, ref)
}

fn int_fn(arity: Int, body: ast.Term) -> ast.Definition {
  let int = ast.Builtin(ast.IntType)
  ast.TermDef(
    term: body,
    typ: ast.Fn(
      params: list.repeat(int, arity),
      result: int,
      requires: ast.Required([]),
    ),
  )
}

pub fn a_one_argument_function_runs_with_an_argument_test() {
  // fn x -> x + x
  let body =
    ast.Lambda(
      binder: Local(0),
      body: ast.Apply(
        function: ast.Apply(
          function: ast.RefTo(genesis.builtin_int_add()),
          arg: ast.LocalVarRef(Local(0)),
        ),
        arg: ast.LocalVarRef(Local(0)),
      ),
    )
  let #(cb, ref) = insert(codebase.empty(), int_fn(1, body))
  run_support.run(codebase.get_adapter(cb), ref, [to_dynamic(21)])
  |> should.equal(Ok("42"))
}

pub fn a_two_argument_function_runs_with_two_arguments_test() {
  // fn a b -> a + b
  let body =
    ast.Lambda(
      binder: Local(0),
      body: ast.Lambda(
        binder: Local(1),
        body: ast.Apply(
          function: ast.Apply(
            function: ast.RefTo(genesis.builtin_int_add()),
            arg: ast.LocalVarRef(Local(0)),
          ),
          arg: ast.LocalVarRef(Local(1)),
        ),
      ),
    )
  let #(cb, ref) = insert(codebase.empty(), int_fn(2, body))
  run_support.run(codebase.get_adapter(cb), ref, [to_dynamic(2), to_dynamic(3)])
  |> should.equal(Ok("5"))
}

pub fn passing_an_argument_to_a_value_is_refused_test() {
  let definition = ast.TermDef(term: ast.Int(42), typ: ast.Builtin(ast.IntType))
  let #(cb, ref) = insert(codebase.empty(), definition)
  let assert Error(run_error.ArityUnavailable(got, expected, supplied)) =
    run_support.run(codebase.get_adapter(cb), ref, [to_dynamic(1)])
  got |> should.equal(ref)
  expected |> should.equal(0)
  supplied |> should.equal(1)
}

pub fn too_few_arguments_is_refused_test() {
  let #(cb, ref) =
    insert(
      codebase.empty(),
      int_fn(2, ast.Lambda(binder: Local(0), body: ast.Int(0))),
    )
  let assert Error(run_error.ArityUnavailable(_, expected, supplied)) =
    run_support.run(codebase.get_adapter(cb), ref, [to_dynamic(1)])
  expected |> should.equal(2)
  supplied |> should.equal(1)
}

pub fn arity_comes_from_the_declared_type_test() {
  let #(cb, value) = insert(codebase.empty(), int_fn(0, ast.Int(7)))
  let assert Ok(info) =
    run_support.inspect_function(codebase.get_adapter(cb), value)
  info.arity |> should.equal(0)
  let #(cb, ref) = insert(codebase.empty(), int_fn(3, ast.Int(0)))
  let assert Ok(info) =
    run_support.inspect_function(codebase.get_adapter(cb), ref)
  info.arity |> should.equal(3)
}

pub fn a_curried_type_counts_its_whole_chain_test() {
  // The surface language curries `(define (f a b) ...)` into nested one-arg
  // lambdas, so a two-parameter definition types as Fn([Int], Fn([Int], Int)).
  let int = ast.Builtin(ast.IntType)
  let body =
    ast.Lambda(
      binder: Local(0),
      body: ast.Lambda(binder: Local(1), body: ast.Int(0)),
    )
  let definition =
    ast.TermDef(
      term: body,
      typ: ast.Fn(
        params: [int],
        result: ast.Fn(params: [int], result: int, requires: ast.Required([])),
        requires: ast.Required([]),
      ),
    )
  let #(cb, ref) = insert(codebase.empty(), definition)
  let assert Ok(info) =
    run_support.inspect_function(codebase.get_adapter(cb), ref)
  info.arity |> should.equal(2)
}

pub fn a_curried_two_parameter_definition_runs_test() {
  // Same shape the surface elaborator produces: nested one-arg lambdas.
  let int = ast.Builtin(ast.IntType)
  let body =
    ast.Lambda(
      binder: Local(0),
      body: ast.Lambda(
        binder: Local(1),
        body: ast.Apply(
          function: ast.Apply(
            function: ast.RefTo(genesis.builtin_int_add()),
            arg: ast.LocalVarRef(Local(0)),
          ),
          arg: ast.LocalVarRef(Local(1)),
        ),
      ),
    )
  let definition =
    ast.TermDef(
      term: body,
      typ: ast.Fn(
        params: [int],
        result: ast.Fn(params: [int], result: int, requires: ast.Required([])),
        requires: ast.Required([]),
      ),
    )
  let #(cb, ref) = insert(codebase.empty(), definition)
  run_support.run(codebase.get_adapter(cb), ref, [to_dynamic(40), to_dynamic(2)])
  |> should.equal(Ok("42"))
}

// --- inspection is not execution -------------------------------------------

/// A function whose body would fail if applied still inspects cleanly: the
/// module is loaded to read its export table, and `'$eval'` is never applied.
/// This is the guarantee `--inspect` rests on.
pub fn inspect_loads_without_executing_test() {
  // fn x -> 1(2): calling an integer raises badfun if it is ever applied.
  let body =
    ast.Lambda(
      binder: Local(0),
      body: ast.Apply(function: ast.Int(1), arg: ast.Int(2)),
    )
  let #(cb, ref) = insert(codebase.empty(), int_fn(1, body))
  let assert Ok(info) =
    run_support.inspect_function(codebase.get_adapter(cb), ref)
  info.arity |> should.equal(1)
  // The export table is real, and it is the compiler's fixed shape.
  info.exports |> should.equal([#("$eval", 0)])
  // Calling the same definition does fail, which is what makes the above
  // proof rather than a no-op.
  run_support.run(codebase.get_adapter(cb), ref, [to_dynamic(1)])
  |> should.be_error
}
