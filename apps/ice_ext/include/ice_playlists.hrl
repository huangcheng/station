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

%% The library's roots as runtime state: one row, key `roots`, so the
%% roots can be replaced through the API and survive a restart. The
%% <playlists><library> element in icecast.xml seeds it on a fresh
%% directory; after that the stored value is what is scanned.
-record(library_roots, {key = roots :: roots,
                        roots :: [string()]}).

%% A file moved to the trash: where it came from, where it is now, and
%% when, so it can be restored or expired.
-record(trashed_file, {id :: binary(),
                       ref :: string(),
                       trash_path :: string(),
                       at :: integer()}).
