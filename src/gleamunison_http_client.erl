-module(gleamunison_http_client).
-export([request_with_options/6]).

%% The deadline ceiling is owned by http_client.max_timeout_ms, which clamps
%% before this call; the guard here only rejects a non-integer or non-positive
%% timeout, so the transport keeps no second, unreachable opinion about it.
request_with_options(Method, Url, Headers, Body, TimeoutMs, Cancellation)
    when is_binary(Method), is_binary(Url), is_integer(TimeoutMs),
         TimeoutMs > 0 ->
    %% httpc lives in the inets application and HTTPS needs ssl; neither is
    %% auto-started in escript/`gleam run` mode. Idempotent when running.
    application:ensure_all_started(ssl),
    application:ensure_all_started(inets),
    MethodAtom = method_atom(Method),
    UrlString = binary_to_list(Url),
    HeaderList0 = lists:map(fun({K,V}) -> {binary_to_list(K), binary_to_list(V)} end, Headers),
    {ContentType, HeaderList} = take_content_type(HeaderList0),
    Request = case MethodAtom of
        get -> {UrlString, HeaderList};
        delete -> {UrlString, HeaderList};
        _ -> {UrlString, HeaderList, ContentType, Body}
    end,
    case cancelled(Cancellation) of
        true -> {error, <<"request_cancelled">>};
        false -> request_httpc(MethodAtom, Request, TimeoutMs, Cancellation)
    end;
request_with_options(_, _, _, _, _, _) ->
    {error, <<"request_timeout_invalid">>}.

request_httpc(Method, Request, TimeoutMs, Cancellation) ->
    Result = httpc:request(Method, Request,
        [{timeout, TimeoutMs}, {connect_timeout, TimeoutMs}],
        [{sync, false}, {max_body_size, 8 * 1024 * 1024}]),
    case Result of
        {ok, RequestId} ->
            Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
            wait_for_response(RequestId, Deadline, Cancellation);
        {error, Reason} ->
            {error, error_binary(Reason)}
    end.

wait_for_response(RequestId, Deadline, Cancellation) ->
    case cancelled(Cancellation) of
        true -> cancel_request(RequestId, <<"request_cancelled">>);
        false ->
            Remaining = Deadline - erlang:monotonic_time(millisecond),
            case Remaining =< 0 of
                true -> cancel_request(RequestId, <<"request_timeout">>);
                false ->
                    receive
                        {http, {RequestId, {{_Ver, Status, _Reason}, RespHeaders, RespBody}}} ->
                            %% HTTP headers are historically Latin-1; re-encode so only
                            %% valid UTF-8 ever crosses the FFI into Gleam.
                            BinHeaders = [{latin1_to_utf8(K), latin1_to_utf8(V)} || {K, V} <- RespHeaders],
                            {ok, {Status, BinHeaders, RespBody}};
                        {http, {RequestId, {error, Reason}}} ->
                            {error, error_binary(Reason)}
                    after
                        erlang:min(Remaining, 50) ->
                            wait_for_response(RequestId, Deadline, Cancellation)
                    end
            end
    end.

cancel_request(RequestId, Reason) ->
    _ = try httpc:cancel_request(RequestId) catch _:_ -> ok end,
    {error, Reason}.

cancelled(none) -> false;
cancelled({some, Token}) -> 'gleamunison@cancellation':is_cancelled(Token).

error_binary(timeout) -> <<"request_timeout">>;
error_binary({failed_connect, _}) -> <<"connect_failed">>;
error_binary(Reason) -> latin1_to_utf8(io_lib:format("~p", [Reason])).

%% Latin-1 chars/bytes (0..255) re-encoded as UTF-8 so every binary crossing
%% the FFI decodes cleanly in Gleam. Total for header strings and ~p output;
%% codepoints above 255 never occur there (io_lib:format renders them as
%% integer lists).
latin1_to_utf8(X) -> unicode:characters_to_binary(X, latin1, utf8).

method_atom(<<"GET">>) -> get;
method_atom(<<"POST">>) -> post;
method_atom(<<"PUT">>) -> put;
method_atom(<<"DELETE">>) -> delete.

%% httpc takes Content-Type as a separate request tuple element, so a
%% "content-type" entry in Headers must be lifted out (case-insensitive);
%% absent, the historical octet-stream default is preserved.
take_content_type(Headers) ->
    case lists:partition(
        fun({K, _}) -> string:lowercase(K) =:= "content-type" end, Headers
    ) of
        {[{_, V} | _], Rest} -> {V, Rest};
        {[], _} -> {"application/octet-stream", Headers}
    end.
