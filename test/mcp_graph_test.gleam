import gleam/list
import gleam/result
import gleam/string
import gleamunison/mcp
import gleamunison/mcp_session
import gleeunit/should
import simplifile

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
  let assert Ok(state) = mcp_session.load_file(mcp_session.boot(), path)
  let _ = simplifile.delete(path)
  state
}

/// callers_of answers "who references this name?" from the datalog index.
pub fn callers_of_finds_referrers_test() {
  let state = test_state()
  let assert Ok(names) = mcp_session.callers_of(state, "one")
  list.contains(names, "inc") |> should.be_true
}

/// deps_of answers "what does this definition reference?" (in-corpus only).
pub fn deps_of_lists_in_corpus_refs_test() {
  let state = test_state()
  let assert Ok(names) = mcp_session.deps_of(state, "inc2")
  list.contains(names, "inc") |> should.be_true
}

/// defs_by_kind filters the index by kind.
pub fn defs_by_kind_terms_test() {
  let state = test_state()
  let assert Ok(names) = mcp_session.defs_by_kind(state, "term")
  list.contains(names, "inc") |> should.be_true
}

/// Unknown name: empty result, not an error.
pub fn callers_of_unknown_is_empty_test() {
  let state = test_state()
  let assert Ok(names) = mcp_session.callers_of(state, "nope-no-such-def")
  names |> should.equal([])
}

/// The MCP tool surface exposes the graph tools.
pub fn graph_tools_registered_test() {
  let state = test_state()
  let body =
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"callers_of\",\"arguments\":{\"name\":\"one\"}}}"
  let resp = mcp_session.handle_rpc(state, body)
  case resp {
    mcp.Respond(content) -> string.contains(content, "inc") |> should.be_true
    mcp.NoReply -> should.fail()
  }
}

/// Fixed graph filters are data operations, not Datalog evaluations.
pub fn graph_queries_do_not_evaluate_datalog_test() {
  let state = test_state()
  let #(callers, deps, kinds, evaluations) = case
    count_index_evaluations(fn() {
      use callers <- result.try(mcp_session.callers_of(state, "one"))
      use deps <- result.try(mcp_session.deps_of(state, "inc2"))
      use kinds <- result.try(mcp_session.defs_by_kind(state, "term"))
      Ok([callers, deps, kinds])
    })
  {
    #(Ok([callers, deps, kinds]), evaluations) -> #(
      callers,
      deps,
      kinds,
      evaluations,
    )
    #(Error(_), _) -> panic as "graph query failed"
    #(Ok(_), _) -> panic as "unexpected graph result shape"
  }
  callers |> should.equal(["inc"])
  deps |> should.equal(["inc"])
  list.contains(kinds, "inc") |> should.be_true
  evaluations |> should.equal(0)
}

/// Preserve the established result order and dependency de-duplication.
pub fn graph_results_preserve_order_and_deduplication_test() {
  let source =
    "
(define target 1)
(define zeta (lam x target))
(define alpha (lam x target))
(define repeat (lam x (pair target target)))
"
  let assert Ok(#(_, state)) =
    mcp_session.eval_source(mcp_session.boot(), source)
  mcp_session.callers_of(state, "target")
  |> should.equal(Ok(["repeat", "alpha", "zeta"]))
  mcp_session.deps_of(state, "repeat")
  |> should.equal(Ok(["pair", "target"]))
  let assert Ok(terms) = mcp_session.defs_by_kind(state, "term")
  let fixture_names = ["target", "zeta", "alpha", "repeat"]
  list.filter(terms, list.contains(fixture_names, _))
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
  let assert Ok(loaded) = mcp_session.load_file(mcp_session.boot(), path)
  let assert Ok(#(value, evaluated)) =
    mcp_session.eval_source(mcp_session.boot(), source)
  let _ = simplifile.delete(path)
  mcp_session.defs_by_kind(loaded, "term")
  |> should.equal(mcp_session.defs_by_kind(evaluated, "term"))
  value |> should.equal("8")
}

pub fn eval_source_keeps_define_error_prefix_test() {
  let assert Error(err) =
    mcp_session.eval_source(mcp_session.boot(), "(define broken missing)")
  string.starts_with(err, "define broken: ") |> should.be_true
}
