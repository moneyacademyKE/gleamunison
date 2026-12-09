-module(gleamunison_observability).
-export([export_json/0, saturation/0]).

%% Redaction is by construction: this module never reads raw trace headers,
%% never touches env vars or key material, and only emits counts, names, and
%% bounded recent summaries. The redaction boundary for headers is the write
%% (gleamunison_trace redacts at capture); here we omit them entirely.

export() ->
    #{exported_at => gleamunison_time:now_rfc3339(),
      metrics => metrics_snapshot(),
      traces => traces_snapshot(),
      logs => logs_snapshot(),
      saturation => saturation(),
      readiness => gleamunison_readiness:report()}.

export_json() ->
    iolist_to_binary(json:encode(export())).

metrics_snapshot() ->
    %% A failed read is unknown, not an empty registry: "could not read" and
    %% "nothing happened" are different facts on an observation surface.
    case try gleamunison_metrics:list_metrics() catch _:_ -> unknown end of
        L when is_list(L) ->
            Acc = lists:foldl(fun fold_metric/2, {#{}, #{}, #{}}, L),
            {Counters, Gauges, Histograms} = Acc,
            #{counters => Counters, gauges => Gauges,
              histograms => maps:map(fun finalize_histogram/2, Histograms)};
        _ -> unknown
    end.

fold_metric({{counter, Name}, Value}, {C, G, H}) ->
    {C#{Name => Value}, G, H};
fold_metric({{gauge, Name}, Value}, {C, G, H}) ->
    {C, G#{Name => Value}, H};
fold_metric({{histogram, Name, _Slot}, Value}, {C, G, H}) ->
    Entry = maps:get(Name, H, {0, infinity, 0}),
    {Count, Min, Max} = Entry,
    {C, G, H#{Name => {Count + 1, min_num(Min, Value), max_num(Max, Value)}}};
fold_metric(_, Acc) ->
    Acc.

finalize_histogram(_Name, {Count, Min, Max}) ->
    #{count => Count, min => Min, max => Max}.

min_num(infinity, V) -> V;
min_num(A, B) when is_number(A), is_number(B) -> erlang:min(A, B).

max_num(A, B) when is_number(A), is_number(B) -> erlang:max(A, B).

traces_snapshot() ->
    Recent = [trace_summary(E) || E <- gleamunison_trace:list_traces()],
    #{count => gleamunison_trace:trace_count(), limit => gleamunison_trace:max_traces(),
      recent => Recent}.

trace_summary({TS, Id, Method, Path, _Headers}) ->
    #{id => Id, timestamp => TS, method => Method, path => Path}.

logs_snapshot() ->
    Recent = gleamunison_log:recent(50),
    #{count => gleamunison_log:log_count(), limit => gleamunison_log:max_entries(),
      recent => [log_summary(E) || E <- Recent]}.

log_summary({_Seq, TS, Level, Message, _Context}) ->
    #{timestamp => TS, level => Level, message => Message};
log_summary(_) ->
    #{timestamp => <<>>, level => <<"unknown">>, message => <<>>}.

%% One place that knows every runtime bound. Readiness and /api/status both
%% read this so the limits cannot drift apart from the probes.
saturation() ->
    #{http_workers => http_worker_count(),
      http_worker_limit => gleamunison_http:max_workers(),
      mcp_active => mcp_active_count(),
      mcp_request_limit => gleamunison_mcp_session:max_requests(),
      sse_clients => ets_size(gleamunison_sse_clients),
      sse_client_limit => gleamunison_http_routes:max_sse_clients(),
      trace_entries => gleamunison_trace:trace_count(),
      trace_entry_limit => gleamunison_trace:max_traces(),
      log_entries => gleamunison_log:log_count(),
      log_entry_limit => gleamunison_log:max_entries()}.

http_worker_count() ->
    case gleamunison_http:listener() of
        {ok, {Pid, _Socket}} ->
            case read_bounded(fun() -> gleamunison_http:worker_count(Pid, infinity) end, 40) of
                {ok, N} when is_integer(N) -> N;
                _ -> unknown
            end;
        none -> 0
    end.

mcp_active_count() ->
    case whereis(gleamunison_mcp_session) of
        undefined -> 0;
        Pid ->
            case read_bounded(fun() -> sys:get_state(Pid) end, 40) of
                {ok, #{active := N}} when is_integer(N) -> N;
                _ -> unknown
            end
    end.

%% A read that cannot outlive its deadline. sys:get_state/2's timeout does not
%% bound the wait when the target is not an OTP process (a plain pid can hold
%% it for hundreds of milliseconds), so the read runs in a monitored process
%% and is killed at the deadline. A raised read is the same answer: unknown.
read_bounded(Fun, TimeoutMs) ->
    Parent = self(),
    Ref = make_ref(),
    {Pid, Mon} = spawn_monitor(fun() -> Parent ! {Ref, Fun()} end),
    receive
        {Ref, Value} -> erlang:demonitor(Mon, [flush]), {ok, Value};
        {'DOWN', Mon, process, Pid, _} -> unknown
    after TimeoutMs ->
        exit(Pid, kill),
        receive {'DOWN', Mon, process, Pid, _} -> ok after 0 -> ok end,
        unknown
    end.

ets_size(Name) ->
    case ets:whereis(Name) of
        undefined -> 0;
        _ -> ets:info(Name, size)
    end.
