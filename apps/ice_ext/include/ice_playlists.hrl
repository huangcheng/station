%%% The playlists data model. Curated data (playlist, playlist_entry) is
%%% persisted and migrated; the track index is derived from the scan and
%%% rebuilt, never migrated.
-record(playlist, {name :: string(),
                   order = sorted :: sorted | shuffle,
                   updated_at :: integer()}).
%% The key is {playlist, position}: one key per entry, so an entry never
%% overwrites another of the same playlist. The fields are kept too, for
%% matching without decomposing the key.
-record(playlist_entry, {key :: {string(), pos_integer()},
                        playlist :: string(),
                        position :: pos_integer(),
                        type :: artist | album | genre | folder | track,
                        value :: string()}).
-record(track, {ref :: string(),
                title :: string() | undefined,
                artist :: string() | undefined,
                album :: string() | undefined,
                genre :: string() | undefined,
                track_no :: pos_integer() | undefined,
                kind :: file | zip_member}).
