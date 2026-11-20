import gleam/list
import gleam/string
import gleamunison/agent_read_model
import gleamunison/codebase_graph
import gleamunison/elab_types.{SInt, SVar, SurfaceTermDef}
import gleamunison/lisp_literal
import gleamunison/parser
import gleeunit/should

pub fn hostile_query_arguments_are_literals_not_programs_test() {
  let entries: List(agent_read_model.Entry) = []
  list.each(["\"", "\\", "x\n\"))) (define injected 1) ;", "café🦀"], fn(value) {
    codebase_graph.callers_of(entries, value) |> should.equal([])
    codebase_graph.deps_of(entries, value) |> should.equal([])
    codebase_graph.defs_by_kind(entries, value) |> should.equal([])
  })
}

pub fn graph_index_round_trips_hostile_names_and_unicode_test() {
  let target = "café🦀\"\\\n"
  let caller = "caller\"\\\n🦀"
  let entries = [
    agent_read_model.Source(
      target,
      SurfaceTermDef(SInt(1)),
      agent_read_model.Scratch,
    ),
    agent_read_model.Source(
      caller,
      SurfaceTermDef(SVar(target)),
      agent_read_model.Scratch,
    ),
  ]
  codebase_graph.callers_of(entries, target) |> should.equal([caller])
  codebase_graph.deps_of(entries, caller) |> should.equal([target])
  let names = codebase_graph.defs_by_kind(entries, "term")
  list.sort(names, string.compare)
  |> should.equal(list.sort([target, caller], string.compare))
}

pub fn literal_encoder_matches_lexer_escapes_exactly_test() {
  list.each(["", "\\n", "\"", "a\r\n\tb", "café🦀", ";)))\"\\"], fn(value) {
    parser.parse_string(lisp_literal.text(value))
    |> should.equal(Ok(elab_types.SText(<<value:utf8>>)))
  })
}
