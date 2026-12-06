-module(gleamunison_storage).
-export([
    new/0, insert/3, lookup/2, delete/2, list_refs/1, list_refs_bounded/2,
    dets_new/1, dets_insert/3, dets_lookup/2, dets_delete/2, dets_list_refs/1, dets_list_refs_bounded/2, dets_close/1,
    dets_delete_file/1,
    partitioned_dets_new/1, partitioned_dets_insert/3, partitioned_dets_lookup/2, partitioned_dets_delete/2,
    partitioned_dets_list_refs/1, partitioned_dets_close/1, partitioned_dets_delete_file/1,
    mnesia_new/1, mnesia_insert/3, mnesia_lookup/2, mnesia_delete/2, mnesia_list_refs/1, mnesia_close/1,
    test_make_ref/1, get_open_dets_count/1, active/0, list_active_refs/0,
    backend_lookup/3, backend_insert/4, health/1
]).

new() ->
    P = self(), R = make_ref(),
    spawn(fun() ->
        T = ets:new(gleamunison_store, [set, public]),
        persistent_term:put({gleamunison, active_storage}, {ets, T}),
        P ! {R, T},
        receive after infinity -> ok end
    end),
    receive {R, T} -> T after 5000 -> error(timeout) end.

insert(Tab, Ref, Bytes) -> ets:insert(Tab, {Ref, Bytes}), {ok, nil}.

lookup(Tab, Ref) ->
    case ets:lookup(Tab, Ref) of
        [{Ref, B}] -> {ok, {some, B}};
        [] -> {ok, none}
    end.

%% Remove one binding. The adapter has no bulk wipe: a caller that wants
%% to retract a definition names it, so a typo cannot empty a store.
delete(Tab, Ref) -> ets:delete(Tab, Ref), {ok, nil}.

list_refs(Tab) -> {ok, [R || {R, _} <- ets:tab2list(Tab)]}.

%% Bounded listing: a caller that only needs a page never pays for the whole
%% table. Traversal is first/next, so the cap holds no matter the table size.
list_refs_bounded(Tab, Limit) when is_integer(Limit), Limit > 0 ->
    {ok, bounded_ets_keys(Tab, ets:first(Tab), Limit, [])}.

bounded_ets_keys(_Tab, '$end_of_table', _Left, Acc) ->
    lists:reverse(Acc);
bounded_ets_keys(_Tab, _Key, 0, Acc) ->
    lists:reverse(Acc);
bounded_ets_keys(Tab, Key, Left, Acc) ->
    bounded_ets_keys(Tab, ets:next(Tab, Key), Left - 1, [Key | Acc]).

err(R) -> {error, {storage_error, list_to_binary(io_lib:format("~p", [R]))}}.

active() ->
    case persistent_term:get({gleamunison, active_storage}, undefined) of
        undefined -> {error, <<"no_active_storage">>};
        Backend -> {ok, Backend}
    end.

%% Refs in the open store. No store is an empty offer: there is nothing to
%% serve. A list that fails is an error, and the caller says so instead of
%% offering the empty list a node with nothing would offer.
list_active_refs() ->
    case persistent_term:get({gleamunison, active_storage}, undefined) of
        undefined -> {ok, []};
        {ets, Tab} -> list_refs(Tab);
        {dets, Tab} -> dets_list_refs(Tab);
        {partitioned_dets, Tab} -> partitioned_dets_list_refs(Tab);
        {mnesia, Tab} -> mnesia_list_refs(Tab);
        Other -> err({unknown_active_storage, Other})
    end.

%% The backend dispatch owners. The {Type, Tab} tuple is this module's
%% state; a caller that has it from active/0 asks here instead of knowing
%% which per-backend function to name, so adding or retiring a backend is
%% a one-module edit.
backend_lookup(Type, Tab, Ref) ->
    case Type of
        ets -> lookup(Tab, Ref);
        dets -> dets_lookup(Tab, Ref);
        partitioned_dets -> partitioned_dets_lookup(Tab, Ref);
        mnesia -> mnesia_lookup(Tab, Ref);
        Other -> err({unknown_active_storage, Other})
    end.

backend_insert(Type, Tab, Ref, Bytes) ->
    case Type of
        ets -> insert(Tab, Ref, Bytes);
        dets -> dets_insert(Tab, Ref, Bytes);
        partitioned_dets -> partitioned_dets_insert(Tab, Ref, Bytes);
        mnesia -> mnesia_insert(Tab, Ref, Bytes);
        Other -> err({unknown_active_storage, Other})
    end.

%% Is the open backend actually serving? Same probes readiness has always
%% made, owned by the module that owns the backend state. The returned
%% binary is the readiness sentence; the boolean is the verdict.
health({ets, Tab}) ->
    _ = ets:lookup(Tab, <<0:256>>), {true, <<"ets_open">>};
health({dets, Tab}) ->
    case dets_lookup(Tab, <<0:256>>) of
        {ok, _} -> {true, <<"dets_open">>};
        _ -> {false, <<"storage_unavailable">>}
    end;
health({partitioned_dets, Dir}) ->
    %% Directory availability is not a claim of full shard integrity.
    {filelib:is_dir(Dir), <<"partition_directory">>};
health({mnesia, Tab}) ->
    case mnesia:system_info(is_running) of
        yes -> {lists:member(Tab, mnesia:system_info(local_tables)), <<"mnesia_table">>};
        _ -> {false, <<"mnesia_unavailable">>}
    end;
health(_) ->
    {false, <<"storage_unavailable">>}.

dets_new(Path) ->
    N = stable_name(<<"gleamunison_dets_", Path/binary>>),
    case dets:open_file(N, [{file, binary_to_list(Path)}, {type, set}]) of
        {ok, N} ->
            persistent_term:put({gleamunison, active_storage}, {dets, N}),
            {ok, N};
        {error, R} -> err(R)
    end.

dets_insert(Tab, Ref, Bytes) ->
    guarded(fun() ->
        case dets:insert(Tab, {Ref, Bytes}) of
            ok -> case dets:sync(Tab) of ok -> {ok, nil}; {error, R} -> err(R) end;
            {error, R} -> err(R)
        end
    end).

dets_delete(Tab, Ref) ->
    guarded(fun() ->
        case dets:delete(Tab, Ref) of
            ok -> case dets:sync(Tab) of ok -> {ok, nil}; {error, R} -> err(R) end;
            {error, R} -> err(R)
        end
    end).

dets_lookup(Tab, Ref) ->
    guarded(fun() ->
        case dets:lookup(Tab, Ref) of
            [{Ref, B}] -> {ok, {some, B}};
            [] -> {ok, none};
            {error, R} -> err(R)
        end
    end).

dets_list_refs(Tab) ->
    guarded(fun() ->
        case dets:select(Tab, [{{'$1', '_'}, [], ['$1']}]) of
            {error, R} -> err(R);
            L -> {ok, L}
        end
    end).

dets_list_refs_bounded(Tab, Limit) when is_integer(Limit), Limit > 0 ->
    guarded(fun() -> bounded_dets_keys(Tab, dets:first(Tab), Limit, []) end).

bounded_dets_keys(_Tab, '$end_of_table', _Left, Acc) ->
    {ok, lists:reverse(Acc)};
bounded_dets_keys(_Tab, _Key, 0, Acc) ->
    {ok, lists:reverse(Acc)};
bounded_dets_keys(Tab, Key, Left, Acc) ->
    bounded_dets_keys(Tab, dets:next(Tab, Key), Left - 1, [Key | Acc]).

dets_close(Tab) ->
    guarded(fun() ->
        case dets:sync(Tab) of
            ok -> case dets:close(Tab) of ok -> {ok, nil}; {error, R} -> err(R) end;
            {error, R} -> err(R)
        end
    end).

guarded(Fun) ->
    try Fun()
    catch Class:Reason -> err({Class, Reason})
    end.

dets_delete_file(Path) ->
    case file:delete(Path) of ok -> {ok, nil}; {error, R} -> err(R) end.

partitioned_dets_new(DP) ->
    guarded(fun() ->
        Dir = case binary:last(DP) of $/ -> DP; _ -> <<DP/binary, "/">> end,
        case filelib:ensure_dir(filename:join(binary_to_list(Dir), "x")) of
            ok ->
                persistent_term:put({gleamunison, active_storage}, {partitioned_dets, Dir}),
                {ok, Dir};
            {error, Reason} -> err(Reason)
        end
    end).

ensure_dets_open(Dir, P) ->
    Key = {gleamunison_open_dets, Dir},
    Open = case erlang:get(Key) of undefined -> []; L -> L end,
    Tab = stable_name(<<"gleamunison_dets_", Dir/binary, P>>),
    case lists:member(P, Open) of
        true -> erlang:put(Key, [P | lists:delete(P, Open)]), Tab;
        false ->
            Remaining = case length(Open) >= 4 of
                true ->
                    LRU = lists:last(Open),
                    {ok, nil} = dets_close(stable_name(<<"gleamunison_dets_", Dir/binary, LRU>>)),
                    lists:droplast(Open);
                false -> Open
            end,
            erlang:put(Key, Remaining),
            {ok, Tab} = dets:open_file(Tab, [{file, binary_to_list(<<Dir/binary, P, ".dets">>)}, {type, set}]),
            erlang:put(Key, [P | Remaining]),
            Tab
    end.

partitioned_dets_insert(Dir, Ref, Bytes) ->
    guarded(fun() ->
        <<N:4, _/bitstring>> = Ref,
        dets_insert(ensure_dets_open(Dir, hex(N)), Ref, Bytes)
    end).

partitioned_dets_delete(Dir, Ref) ->
    guarded(fun() ->
        <<N:4, _/bitstring>> = Ref,
        dets_delete(ensure_dets_open(Dir, hex(N)), Ref)
    end).

partitioned_dets_lookup(Dir, Ref) ->
    guarded(fun() ->
        <<N:4, _/bitstring>> = Ref,
        dets_lookup(ensure_dets_open(Dir, hex(N)), Ref)
    end).

partitioned_dets_list_refs(Dir) ->
    guarded(fun() ->
        R = [case filelib:is_file(binary_to_list(<<Dir/binary, P, ".dets">>)) of
            false -> {ok, []};
            true -> dets_list_refs(ensure_dets_open(Dir, P))
        end || P <- "0123456789abcdef"],
        case lists:keyfind(error, 1, R) of
            false -> {ok, lists:append([L || {ok, L} <- R])};
            Err -> Err
        end
    end).

partitioned_dets_close(Dir) ->
    K = {gleamunison_open_dets, Dir},
    Open = case erlang:get(K) of undefined -> []; L -> L end,
    Results = [{P, dets_close(stable_name(<<"gleamunison_dets_", Dir/binary, P>>))} || P <- Open],
    Failed = [{P, E} || {P, {error, _} = E} <- Results],
    case Failed of
        [] -> erlang:erase(K), {ok, nil};
        [{_, Error} | _] -> erlang:put(K, [P || {P, _} <- Failed]), Error
    end.

partitioned_dets_delete_file(DP) ->
    Dir = case binary:last(DP) of $/ -> DP; _ -> <<DP/binary, "/">> end,
    partitioned_dets_close(Dir),
    [file:delete(<<Dir/binary, P, ".dets">>) || P <- "0123456789abcdef"], {ok, nil}.

%% @private Test helpers
test_make_ref(Bytes) -> {ref, {hash, Bytes}}.

get_open_dets_count(DP) ->
    Dir = case binary:last(DP) of $/ -> DP; _ -> <<DP/binary, "/">> end,
    case erlang:get({gleamunison_open_dets, Dir}) of undefined -> 0; L -> length(L) end.

hex(N) -> case N < 10 of true -> $0 + N; false -> $a + N - 10 end.

mnesia_new(TabName) ->
    case mnesia:start() of
        ok ->
            N = stable_name(<<"gleamunison_mnesia_", TabName/binary>>),
            case mnesia:create_table(N, [{attributes, [key, val]}, {type, set}]) of
                {atomic, ok} ->
                    ok = mnesia:wait_for_tables([N], 5000),
                    persistent_term:put({gleamunison, active_storage}, {mnesia, N}),
                    {ok, N};
                {aborted, {already_exists, N}} ->
                    ok = mnesia:wait_for_tables([N], 5000),
                    persistent_term:put({gleamunison, active_storage}, {mnesia, N}),
                    {ok, N};
                {aborted, R} -> err(R)
            end;
        {error, R} -> err(R)
    end.

mnesia_insert(Tab, Ref, Bytes) ->
    F = fun() -> mnesia:write({Tab, Ref, Bytes}) end,
    case mnesia:transaction(F) of
        {atomic, ok} -> {ok, nil};
        {aborted, R} -> err(R)
    end.

mnesia_lookup(Tab, Ref) ->
    F = fun() -> mnesia:read(Tab, Ref) end,
    case mnesia:transaction(F) of
        {atomic, [{Tab, Ref, Bytes}]} -> {ok, {some, Bytes}};
        {atomic, []} -> {ok, none};
        {aborted, R} -> err(R)
    end.

mnesia_list_refs(Tab) ->
    F = fun() -> mnesia:all_keys(Tab) end,
    case mnesia:transaction(F) of
        {atomic, Keys} -> {ok, Keys};
        {aborted, R} -> err(R)
    end.

mnesia_delete(Tab, Ref) ->
    F = fun() -> mnesia:delete({Tab, Ref}) end,
    case mnesia:transaction(F) of
        {atomic, ok} -> {ok, nil};
        {aborted, R} -> err(R)
    end.

mnesia_close(_Tab) -> {ok, nil}.

%% Naming is owned by gleamunison_table_name (bk-0249); this site has always
%% produced gleamunison_<full 64 lowercase hex chars> over prefix-embedded
%% material, and Mnesia persists these names in its schema — bytes frozen.
stable_name(Bin) when is_binary(Bin) ->
    gleamunison_table_name:stable(<<"gleamunison_">>, Bin, 64, lowercase).
