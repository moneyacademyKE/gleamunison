-module(gleamunison_repl_ffi_test).
-export([described_errors_test/0]).

%% The sentences describe_error/3 owes a user. A provider outage and a
%% capability denial are deliberate raises, so neither may surface as the raw
%% raise term or a stacktrace. An unexpected raise still carries its stack,
%% because that is the information about a bug in the definition.
described_errors_test() ->
    Llm = gleamunison_repl_ffi:describe_error(error, {llm_failed, <<"x">>}, []),
    true = binary:match(Llm, <<"llm call failed: x">>) =/= nomatch,
    nomatch = binary:match(Llm, <<"{llm_failed">>),

    Denied = gleamunison_repl_ffi:describe_error(
        error, {capability_denied, <<"m_74eafa15">>, 0}, []
    ),
    true = binary:match(Denied, <<"capability m_74eafa15 operation 0 denied">>) =/= nomatch,
    nomatch = binary:match(Denied, <<"{capability_denied">>),

    %% A non-binary message is not the sentence the provider renders, so it
    %% stays the generic report rather than being silently coerced.
    Raw = gleamunison_repl_ffi:describe_error(error, {llm_failed, not_a_sentence}, []),
    true = binary:match(Raw, <<"{llm_failed,not_a_sentence}">>) =/= nomatch,
    Db = gleamunison_repl_ffi:describe_error(
        error, {db_failed, <<"transact: store is closed">>}, []
    ),
    true = binary:match(Db, <<"db operation failed: transact: store is closed">>) =/= nomatch,
    nomatch = binary:match(Db, <<"{db_failed">>),
    ok.
