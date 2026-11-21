import gleamunison/mcp_session

pub fn boot() -> mcp_session.SessionState {
  let assert Ok(state) = mcp_session.boot()
  state
}
