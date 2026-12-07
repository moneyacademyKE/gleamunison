-module(gleamunison_llm_budget).
-behaviour(gen_server).
-export([start_link/0, ensure_started/0, admit/2, release/1, spend/3, report_success/1,
         report_failure/1, snapshot/0, reset/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

%% One row per provider, capped: providers are a configured set, never a
%% user-controlled cardinality. In-flight slots are monitor-backed so a
%% killed caller can never leak the gauge.
-define(MAX_PROVIDERS, 16).

-record(row, {tokens = 0, cost = 0, window_start = 0,
              circuit = closed, opened_at = 0, failures = 0,
              in_flight = 0}).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

ensure_started() ->
    case whereis(?MODULE) of
        undefined ->
            case start_link() of
                {ok, Pid} -> unlink(Pid), ok;
                {error, {already_started, _}} -> ok;
                {error, Reason} -> {error, Reason}
            end;
        _ -> ok
    end.

%% A refused call is a value, never a crash: the caller is settling a provider
%% call that has already completed, so a dead, stalled or restarting budget
%% server must not destroy it. The Gleam boundary types this same Result.
call(Request) ->
    case ensure_started() of
        ok ->
            try gen_server:call(?MODULE, Request, 5000)
            catch
                exit:{timeout, _} -> {error, timeout};
                exit:{noproc, _} -> {error, not_started};
                exit:Reason -> {error, Reason}
            end;
        {error, Reason} -> {error, Reason}
    end.

admit(Provider, Model) when is_binary(Provider), is_binary(Model) ->
    call({admit, Provider, Model, self()}).

%% Exactly-once against the death monitor: a normal release demonitors and
%% decrements; if the caller died first, DOWN already did it and this is
%% a no-op.
release(Provider) ->
    call({release, Provider, self()}).

spend(Provider, Tokens, CostMicro) ->
    call({spend, Provider, Tokens, CostMicro}).

report_success(Provider) ->
    call({report_success, Provider}).

report_failure(Provider) ->
    call({report_failure, Provider}).

snapshot() ->
    call(snapshot).

reset() ->
    call(reset).

init([]) -> {ok, #{rows => #{}, monitors => #{}}}.

handle_call({admit, Provider, Model, Caller}, _From, State) ->
    #{rows := Rows, monitors := Mons} = State,
    case maps:is_key(Provider, Rows) orelse map_size(Rows) < ?MAX_PROVIDERS of
        false -> {reply, {error, <<"provider_cap_reached">>}, State};
        true ->
            Row0 = maps:get(Provider, Rows, #row{}),
            Now = erlang:system_time(millisecond),
            Budget = budget_from_env(),
            Row1 = roll_window(Row0, Budget),
            Usage = usage_tuple(Row1, Budget),
            Circuit = circuit_tuple(Row1),
            case gleamunison@llm_budget:admit(Budget, Usage, Circuit, Model, Now) of
                {ok, nil} ->
                    Mon = erlang:monitor(process, Caller),
                    Row2 = Row1#row{in_flight = Row1#row.in_flight + 1},
                    Row3 = case Row1#row.circuit of
                        open -> Row2#row{circuit = half_open};
                        _ -> Row2
                    end,
                    {reply, {ok, nil}, State#{rows := Rows#{Provider => Row3},
                                       monitors := Mons#{Mon => {Provider, Caller}}}};
                {error, Refusal} ->
                    {reply, {error, gleamunison@llm_budget:refusal_name(Refusal)}, State}
            end
    end;
handle_call({release, Provider, Caller}, _From, State) ->
    #{monitors := Mons} = State,
    case find_monitor(Mons, Provider, Caller) of
        none -> {reply, {ok, nil}, State};
        {ok, Mon} ->
            erlang:demonitor(Mon, [flush]),
            NewState = update_row(
                State#{monitors := maps:remove(Mon, Mons)},
                Provider, fun(R) -> R#row{in_flight = max(0, R#row.in_flight - 1)} end),
            {reply, {ok, nil}, NewState}
    end;
handle_call({spend, Provider, Tokens, Cost}, _From, State) ->
    #{rows := Rows} = State,
    case maps:find(Provider, Rows) of
        error -> {reply, {ok, nil}, State};
        {ok, Row} ->
            Budget = budget_from_env(),
            Rolled = roll_window(Row, Budget),
            New = Rolled#row{tokens = Rolled#row.tokens + Tokens,
                             cost = Rolled#row.cost + Cost},
            {reply, {ok, nil}, State#{rows := Rows#{Provider => New}}}
    end;
handle_call({report_success, Provider}, _From, State) ->
    {reply, {ok, nil}, update_row(State, Provider, fun(R) ->
        {Circuit, Failures} = gleamunison@llm_budget:success_state(circuit_tuple(R)),
        R#row{circuit = circuit_atom(Circuit), failures = Failures}
    end)};
handle_call({report_failure, Provider}, _From, State) ->
    Threshold = circuit_failure_threshold(budget_from_env()),
    Now = erlang:system_time(millisecond),
    {reply, {ok, nil}, update_row(State, Provider, fun(R) ->
        Failures = R#row.failures + 1,
        case gleamunison@llm_budget:after_failure(
                 circuit_tuple(R), Failures, Threshold, Now) of
            {open, T} -> R#row{circuit = open, opened_at = T, failures = Failures};
            _ -> R#row{circuit = closed, failures = Failures}
        end
    end)};
handle_call(snapshot, _From, State) ->
    #{rows := Rows} = State,
    Snap = maps:map(fun(_P, R) ->
        #{tokens => R#row.tokens, cost_micro_usd => R#row.cost,
          in_flight => R#row.in_flight, circuit => R#row.circuit,
          consecutive_failures => R#row.failures}
    end, Rows),
    {reply, Snap, State};
handle_call(reset, _From, State) ->
    #{monitors := Mons} = State,
    maps:foreach(fun(Mon, _) -> erlang:demonitor(Mon, [flush]) end, Mons),
    {reply, {ok, nil}, #{rows => #{}, monitors => #{}}};
handle_call(_Request, _From, State) -> {reply, {error, unknown_call}, State}.

handle_cast(_, State) -> {noreply, State}.

handle_info({'DOWN', Mon, process, _Pid, _}, #{monitors := Mons} = State) ->
    case maps:find(Mon, Mons) of
        error -> {noreply, State};
        {ok, {Provider, _Pid2}} ->
            {noreply, update_row(State#{monitors := maps:remove(Mon, Mons)},
                Provider, fun(R) -> R#row{in_flight = max(0, R#row.in_flight - 1)} end)}
    end;
handle_info(_, State) -> {noreply, State}.

find_monitor(Mons, Provider, Pid) ->
    maps:fold(fun
        (Mon, {P, Pid0}, none) when P =:= Provider, Pid0 =:= Pid -> {ok, Mon};
        (_, _, Acc) -> Acc
    end, none, Mons).

update_row(State, Provider, Fun) ->
    #{rows := Rows} = State,
    case maps:find(Provider, Rows) of
        error -> State;
        {ok, Row} -> State#{rows := Rows#{Provider => Fun(Row)}}
    end.

roll_window(Row, Budget) ->
    {usage, Tokens, Cost, _InFlight, Start} = usage_tuple(Row, Budget),
    case {Tokens, Cost, Start} =:= {Row#row.tokens, Row#row.cost, Row#row.window_start} of
        true -> Row;
        false -> Row#row{tokens = Tokens, cost = Cost, window_start = Start}
    end.

usage_tuple(Row, Budget) ->
    Now = erlang:system_time(millisecond),
    Start = case Row#row.window_start of
        0 -> Now;
        S -> S
    end,
    {usage, Tokens0, Cost0, InFlight, _StartedAt} =
        gleamunison@llm_budget:effective_usage(
                 {usage, Row#row.tokens, Row#row.cost, Row#row.in_flight, Start},
                 window_ms(Budget),
                 Now),
    {usage, Tokens0, Cost0, InFlight, Start}.

window_ms({budget, _Tokens, _Cost, _Conc, WindowMs, _Models, _Thresh, _Reset}) -> WindowMs.

%% The threshold rides in the budget tuple, so the failure site reads it
%% back here instead of re-reading the environment: one parse of the
%% settings answers every budget question for that operation.
circuit_failure_threshold({budget, _Tokens, _Cost, _Conc, _WindowMs, _Models,
                            Thresh, _Reset}) -> Thresh.

circuit_atom(closed) -> closed;
circuit_atom(half_open) -> half_open;
circuit_atom({open, _T}) -> open.

circuit_tuple(#row{circuit = open, opened_at = T}) -> {open, T};
circuit_tuple(#row{circuit = half_open}) -> half_open;
circuit_tuple(_) -> closed.

budget_from_env() ->
    Models = case os:getenv("GLEAMUNISON_LLM_ALLOWED_MODELS") of
        false -> [];
        Csv -> gleamunison@llm_budget:parse_allowed_models(list_to_binary(Csv))
    end,
    {budget,
     env_int("GLEAMUNISON_LLM_MAX_TOKENS", 1000000),
     env_int("GLEAMUNISON_LLM_MAX_COST_MICRO_USD", 10000000),
     env_int("GLEAMUNISON_LLM_MAX_CONCURRENT", 4),
     env_int("GLEAMUNISON_LLM_WINDOW_MS", 3600000),
     Models,
     env_int("GLEAMUNISON_LLM_CIRCUIT_FAILURE_THRESHOLD", 3),
     env_int("GLEAMUNISON_LLM_CIRCUIT_RESET_MS", 30000)}.

env_int(Name, Default) ->
    case os:getenv(Name) of
        false -> Default;
        Value ->
            try list_to_integer(Value) of
                N when N > 0 -> N
            catch _:_ -> Default end
    end.
