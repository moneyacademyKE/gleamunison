-module(gleamunison_runtime).
-export([loaded_modules/0]).

%% One owner for "the loaded m_* runtime modules" (bk-c8d5). Three sites
%% hand-rolled the same code:all_loaded filter: readiness counted them for
%% its "~p_modules_loaded" sentence, /api/status rendered the names and
%% hand-escaped them into JSON, /api/sync-status counted them again.
%%
%% Genesis builtins ship as m_*.erl sources compiled into the build and the
%% escript archive (loader.gleam: module_available), so these are the runtime
%% modules a node actually has loaded right now.
%%
%% Order is code:all_loaded order, deliberately NOT sorted: /api/status
%% published that order before this owner existed and its payload must stay
%% byte-identical. Measured at 70 modules: load order is not sorted order, so
%% sorting here would change the published bytes.
loaded_modules() ->
    [atom_to_binary(M, utf8)
     || {M, _} <- code:all_loaded(),
        lists:prefix("m_", atom_to_list(M))].
