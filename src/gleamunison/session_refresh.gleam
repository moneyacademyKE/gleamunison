//// Serialize publication and snapshot replacement in the web-session owner.

import gleam/option.{None}
import gleam/result
import gleamunison/active_storage
import gleamunison/agent_publish
import gleamunison/cli_lifecycle
import gleamunison/generation_loop
import gleamunison/llm
import gleamunison/mcp_session.{type SessionState}
import gleamunison/mcp_write
import gleamunison/storage

pub fn publish(
  previous: SessionState,
  source: String,
) -> Result(#(String, SessionState), String) {
  refresh(previous, fn(adapter, branch, root) {
    agent_publish.publish_source(adapter, source, branch, False, root)
    |> result.map(agent_publish.json)
  })
}

pub fn generate(
  previous: SessionState,
  plan: generation_loop.Plan,
) -> Result(#(String, SessionState), String) {
  generate_with(previous, plan, fn(attempt) { llm.complete_env(attempt.prompt) })
}

/// Deterministic test/provider seam: the same admission and refresh path,
/// without requiring an external provider to prove repository behavior.
fn generate_with(
  previous: SessionState,
  plan: generation_loop.Plan,
  provider: generation_loop.Provider,
) -> Result(#(String, SessionState), String) {
  refresh(previous, fn(adapter, branch, root) {
    generation_loop.generate_with_provider(
      adapter,
      root,
      branch,
      False,
      plan,
      provider,
    )
    |> result.map(generation_loop.json)
  })
}

fn refresh(
  previous: SessionState,
  operation: fn(storage.StorageAdapter, String, String) ->
    Result(String, String),
) -> Result(#(String, SessionState), String) {
  use _ <- result.try(mcp_write.check_writable())
  use context <- result.try(cli_lifecycle.resolve_context(None))
  use adapter <- result.try(active_storage.active_or_open())
  use branch <- result.try(cli_lifecycle.resolve_branch())
  use json <- result.try(operation(
    adapter,
    branch,
    cli_lifecycle.root_dir(context),
  ))
  use fresh <- result.try(mcp_session.boot_configured())
  Ok(#(json, mcp_session.overlay_scratch(fresh, previous)))
}
