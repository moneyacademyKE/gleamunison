-module(gleamunison_time).
-export([now_rfc3339/0]).

%% One owner for the RFC3339 wall-clock render. The log line, the trace
%% entry, and the observability export all stamp "now" and must agree on
%% precision and offset, so the choice lives here and nowhere else.
%%
%% Millisecond precision with a literal "Z" offset: the three callers
%% emitted exactly these bytes before this module existed. Returns a
%% binary because two of the three store it and the third prints it with
%% ~s, which accepts a binary as chardata.
now_rfc3339() ->
    list_to_binary(calendar:system_time_to_rfc3339(
        erlang:system_time(millisecond), [{unit, millisecond}, {offset, "Z"}])).
