import gleam/list
import gleam/string
import gleamunison/agent_read_model
import gleamunison/codebase_graph
import gleamunison/elab_types.{SInt, SList, SVar, SurfaceTermDef}
import gleamunison/mcp
import gleamunison/mcp_session
import gleeunit/should
import simplifile

fn boot() -> mcp_session.SessionState {
  let assert Ok(state) = mcp_session.boot()
  state
}

@external(erlang, "gleamunison_graph_probe", "index_eval_calls")
fn count_index_evaluations(query: fn() -> a) -> #(a, Int)

fn test_state() -> mcp_session.SessionState {
  let path = "/tmp/mcp_graph_test.lisp"
  let src =
    "
(define one 1)
(define inc (lam x (add x one)))
(define inc2 (lam y (inc y)))
"
  let assert Ok(Nil) = simplifile.write(path, src)
  let assert Ok(state) = mcp_session.load_file(boot(), path)
  let _ = simplifile.delete(path)
  state
}

fn graph_entries() -> List(agent_read_model.Entry) {
  [
    agent_read_model.Source(
      "one",
      SurfaceTermDef(SInt(1)),
      agent_read_model.Scratch,
    ),
    agent_read_model.Source(
      "inc",
      SurfaceTermDef(SVar("one")),
      agent_read_model.Scratch,
    ),
    agent_read_model.Source(
      "inc2",
      SurfaceTermDef(SVar("inc")),
      agent_read_model.Scratch,
    ),
  ]
}

fn graph_result(
  state: mcp_session.SessionState,
  tool: String,
  argument: String,
  value: String,
) -> String {
  let body =
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\""
    <> tool
    <> "\",\"arguments\":{\""
    <> argument
    <> "\":\""
    <> value
    <> "\"}}}"
  let assert mcp.Respond(response) = mcp_session.handle_rpc(state, body)
  response
}

/// callers_of answers "who references this name?" from the datalog index.
pub fn callers_of_finds_referrers_test() {
  let names = codebase_graph.callers_of(graph_entries(), "one")
  list.contains(names, "inc") |> should.be_true
}

/// deps_of answers "what does this definition reference?" (in-corpus only).
pub fn deps_of_lists_in_corpus_refs_test() {
  let names = codebase_graph.deps_of(graph_entries(), "inc2")
  list.contains(names, "inc") |> should.be_true
}

/// defs_by_kind filters the index by kind.
pub fn defs_by_kind_terms_test() {
  let names = codebase_graph.defs_by_kind(graph_entries(), "term")
  list.contains(names, "inc") |> should.be_true
}

/// Unknown name: empty result, not an error.
pub fn callers_of_unknown_is_empty_test() {
  codebase_graph.callers_of(graph_entries(), "nope-no-such-def")
  |> should.equal([])
}

/// The MCP tool surface exposes the graph tools.
pub fn graph_tools_registered_test() {
  let response = graph_result(test_state(), "callers_of", "name", "one")
  string.contains(response, "inc") |> should.be_true
}

/// Fixed graph filters are data operations, not Datalog evaluations.
pub fn graph_queries_do_not_evaluate_datalog_test() {
  let #(#(callers, deps, kinds), evaluations) =
    count_index_evaluations(fn() {
      #(
        codebase_graph.callers_of(graph_entries(), "one"),
        codebase_graph.deps_of(graph_entries(), "inc2"),
        codebase_graph.defs_by_kind(graph_entries(), "term"),
      )
    })
  callers |> should.equal(["inc"])
  deps |> should.equal(["inc"])
  list.contains(kinds, "inc") |> should.be_true
  evaluations |> should.equal(0)
}

/// Preserve the established result order and dependency de-duplication.
pub fn graph_results_preserve_order_and_deduplication_test() {
  let entries = [
    agent_read_model.Source(
      "repeat",
      SurfaceTermDef(SList([SVar("pair"), SVar("target"), SVar("target")])),
      agent_read_model.Scratch,
    ),
    agent_read_model.Source(
      "alpha",
      SurfaceTermDef(SVar("target")),
      agent_read_model.Scratch,
    ),
    agent_read_model.Source(
      "zeta",
      SurfaceTermDef(SVar("target")),
      agent_read_model.Scratch,
    ),
    agent_read_model.Source(
      "target",
      SurfaceTermDef(SInt(1)),
      agent_read_model.Scratch,
    ),
    agent_read_model.Source(
      "pair",
      SurfaceTermDef(SInt(0)),
      agent_read_model.Scratch,
    ),
  ]
  codebase_graph.callers_of(entries, "target")
  |> should.equal(["repeat", "alpha", "zeta"])
  codebase_graph.deps_of(entries, "repeat")
  |> should.equal(["pair", "target"])
  let fixture_names = ["target", "zeta", "alpha", "repeat"]
  codebase_graph.defs_by_kind(entries, "term")
  |> list.filter(list.contains(fixture_names, _))
  |> should.equal(["repeat", "alpha", "zeta", "target"])
}

pub fn load_file_and_eval_source_agree_on_mixed_terms_test() {
  let source =
    "
(define shared 7)
(+ shared 1)
"
  let path = "/tmp/mcp-session-shared-step.lisp"
  let assert Ok(Nil) = simplifile.write(path, source)
  let assert Ok(loaded) = mcp_session.load_file(boot(), path)
  let assert Ok(#(value, evaluated)) = mcp_session.eval_source(boot(), source)
  let _ = simplifile.delete(path)
  graph_result(loaded, "defs_by_kind", "kind", "term")
  |> should.equal(graph_result(evaluated, "defs_by_kind", "kind", "term"))
  value |> should.equal("8")
}

pub fn eval_source_keeps_define_error_prefix_test() {
  let assert Error(err) =
    mcp_session.eval_source(boot(), "(define broken missing)")
  string.starts_with(err, "define broken: ") |> should.be_true
}
