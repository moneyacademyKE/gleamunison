#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
export PATH=/opt/homebrew/bin:/Users/moe/.local/bin:$PATH

# The port is kernel-assigned, never a constant. A fixed port collides with a
# leftover listener from a crashed or still-running suite, and the probes then
# curl the wrong server: they fail against healthy code or pass against a stale
# one. Same technique as free_port/0 in test/gleamunison_ffi_test.erl
# (gen_tcp:listen(0) -> inet:port -> close), then the REAL bound port is read
# back from the listener record, which is wait_for_listener/1's shape.
#
# Port 0 is NOT passed to start_server: gleamunison_http_sup:init/1 reads
# Port =< 0 as "run no listener at all", so 0 would start nothing.
port_file=$(mktemp)
export GLEAMUNISON_PORT_FILE="$port_file"

GLEAMUNISON_HTTP_TOKEN= erl -pa build/dev/erlang/*/ebin -noshell -eval '
  {ok, S} = gen_tcp:listen(0, [binary, {active, false}, {reuseaddr, true},
                               {ip, {127, 0, 0, 1}}]),
  {ok, Port} = inet:port(S),
  ok = gen_tcp:close(S),
  spawn(fun() -> gleamunison_http:start_server(Port) end),
  Wait = fun W(0) -> error(listener_never_started);
             W(N) ->
               case gleamunison_http:listener() of
                 {ok, {_Pid, Sock}} ->
                   case inet:sockname(Sock) of
                     {ok, {_, Real}} -> Real;
                     _ -> timer:sleep(100), W(N - 1)
                   end;
                 _ -> timer:sleep(100), W(N - 1)
               end
         end,
  RealPort = Wait(150),
  ok = file:write_file(os:getenv("GLEAMUNISON_PORT_FILE"),
                       integer_to_list(RealPort)),
  receive after 15000 -> halt(1) end.' &
server=$!
cleanup() {
  kill "$server" 2>/dev/null || true
  wait "$server" 2>/dev/null || true
  rm -f "$port_file"
}
trap cleanup EXIT

i=0
while [ ! -s "$port_file" ] && [ "$i" -lt 150 ]; do
  sleep 0.1
  i=$((i + 1))
done
if [ ! -s "$port_file" ]; then
  echo 'server never reported a bound port' >&2
  exit 1
fi
port=$(cat "$port_file")
printf 'server bound port => %s\n' "$port"

for path in /static//etc/passwd /static/%2e%2e/%2e%2e/gleam.toml /static/..%5cgleam.toml; do
  code=$(curl --silent --show-error --path-as-is --max-time 3 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port$path")
  printf '%s => %s\n' "$path" "$code"
  case "$code" in 403|404) ;; *) exit 1 ;; esac
done
code=$(curl --silent --show-error --max-time 3 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/static/js/dashboard.js")
printf '/static/js/dashboard.js => %s\n' "$code"
test "$code" = 200

# The server is the only long-running runtime, so it is where the sync peer
# lives. A null sync_port means no peer: `sync` has a client and nothing to
# dial, which is how the documented pull path went unexercised.
sync_port=$(curl --silent --show-error --max-time 3 "http://127.0.0.1:$port/api/sync-status" \
  | sed -n 's/.*"sync_port":\([0-9]*\).*/\1/p')
printf '/api/sync-status sync_port => %s\n' "${sync_port:-null}"
test -n "$sync_port"
