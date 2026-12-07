#!/usr/bin/env escript
%% Corrupt exactly one definition blob in a dets store, keeping its key.
%%
%% A store's promise is that the bytes under an address hash to that address.
%% The only honest way to test the audit is to break that promise for real:
%% flip a byte inside the payload while leaving the key untouched, so the blob
%% is still findable and still lies. Anything gentler tests the test.
%%
%% Usage: corrupt_store_blob.escript <store.dets> <output.dets>
%% Prints how many blobs it found and which one it corrupted.

main([Src, Dst]) ->
    {ok, In} = dets:open_file(in, [{file, Src}, {access, read}]),
    {ok, Out} = dets:open_file(out, [{file, Dst}, {type, set}]),
    KVs = dets:match_object(In, {'_', '_'}),
    {Defs, Others} = lists:partition(fun is_definition/1, KVs),
    io:format("blobs=~p definitions=~p~n", [length(KVs), length(Defs)]),
    lists:foreach(fun({K, V}) -> dets:insert(Out, {K, V}) end, Others),
    case Defs of
        [] ->
            io:format("no definition blob to corrupt~n"),
            halt(2);
        [{K, V} | Rest] ->
            Pos = byte_size(V) - 4,
            <<Pre:Pos/binary, Byte, Post/binary>> = V,
            Corrupt = <<Pre/binary, (Byte bxor 16#FF), Post/binary>>,
            io:format("corrupted ~s at byte ~p~n",
                      [binary:part(K, 0, 8), Pos]),
            dets:insert(Out, {K, Corrupt}),
            lists:foreach(fun({K2, V2}) -> dets:insert(Out, {K2, V2}) end, Rest)
    end,
    dets:close(In),
    dets:close(Out).

is_definition({_K, V}) ->
    is_binary(V) andalso byte_size(V) > 8
        andalso binary:part(V, 0, 5) =:= <<"GUDEF">>;
is_definition(_) ->
    false.
