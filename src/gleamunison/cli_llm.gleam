//// `gleamunison llm` — the LLM ability reachable from the shipped binary.
////
//// Env lookup and the op handler are both injected, so the live provider,
//// a retry-wrapped provider, and a test mock are the same function call.
//// That swap is the entire point of the ability design.

import gleam/bit_array
import gleam/int
import gleam/result
import gleamunison/cli_result
import gleamunison/dynamic_ffi.{from_dynamic, to_dynamic}
import gleamunison/env
import gleamunison/json
import gleamunison/llm
import gleamunison/llm_middleware.{RetryPolicy}
import gleamunison/llm_types.{
  type Completion, type Provider, type ProviderConfig, Anthropic, Message,
  OpenAI, User,
}
import gleamunison/llm_wire

pub type EnvLookup =
  fn(String) -> Result(String, Nil)

/// The process boundary must not guess success from the rendered text.
pub fn command_result(args: List(String)) -> Result(String, #(Int, String)) {
  command_result_with_env(args, env.get)
}

fn command_result_with_env(
  args: List(String),
  env: EnvLookup,
) -> Result(String, #(Int, String)) {
  use #(provider, prompt) <- result.try(parse_args(args, env))
  // A missing key or an unreadable config named something absent: that is
  // unresolvable, not a declined request.
  use cfg <- result.try(
    resolve_config(provider, env)
    |> result.map_error(fn(err) { #(cli_result.unresolvable, err) }),
  )
  command_with_handler_cfg(cfg, prompt)
}

fn command_with_handler_cfg(
  cfg: ProviderConfig,
  prompt: String,
) -> Result(String, #(Int, String)) {
  let handler =
    llm_middleware.retry_handler(
      llm.provider_handler(cfg),
      RetryPolicy(max_attempts: 3, base_delay_ms: 500),
    )
  let body = llm_wire.messages_json([Message(User, prompt)])
  let arg = to_dynamic(bit_array.from_string(body))
  let result: Result(BitArray, BitArray) =
    from_dynamic(handler([arg], fn(d) { d }))
  let completion = case result {
    Error(e) -> Error(#(cli_result.unresolvable, "llm: " <> json.error_text(e)))
    Ok(bin) ->
      llm_wire.decode_completion(bin)
      |> result.map_error(fn(err) { #(cli_result.unresolvable, err) })
  }
  case completion {
    Error(coded) -> Error(coded)
    Ok(c) -> Ok(format_result(Ok(c)))
  }
}

fn parse_args(
  args: List(String),
  env: EnvLookup,
) -> Result(#(Provider, String), #(Int, String)) {
  case args {
    [] -> Error(#(cli_result.refused, usage()))
    [prompt] -> Ok(#(default_provider(env), prompt))
    [flag, prompt] ->
      case provider_flag(flag) {
        Ok(p) -> Ok(#(p, prompt))
        Error(_) -> Error(#(cli_result.refused, usage()))
      }
    _ -> Error(#(cli_result.refused, usage()))
  }
}

fn usage() -> String {
  "usage: gleam run -- llm [openai|anthropic] <prompt>"
}

fn provider_flag(flag: String) -> Result(Provider, Nil) {
  case flag {
    "openai" -> Ok(OpenAI)
    "anthropic" -> Ok(Anthropic)
    _ -> Error(Nil)
  }
}

/// Which provider to call when the user did not say: Anthropic if its key
/// exists, else OpenAI.
fn default_provider(env: EnvLookup) -> Provider {
  case env("ANTHROPIC_API_KEY") {
    Ok(_) -> Anthropic
    Error(_) -> OpenAI
  }
}

/// Provider config from the environment, with sane defaults.
pub fn resolve_config(
  provider: Provider,
  env: EnvLookup,
) -> Result(ProviderConfig, String) {
  llm.resolve_config(provider, env)
}

fn format_result(r: Result(Completion, String)) -> String {
  case r {
    Error(msg) -> msg
    Ok(c) ->
      c.content
      <> "\n\n— "
      <> c.model
      <> " ("
      <> int.to_string(c.input_tokens)
      <> " in / "
      <> int.to_string(c.output_tokens)
      <> " out)"
  }
}
