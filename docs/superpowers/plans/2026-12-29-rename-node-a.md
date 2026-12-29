# Rename node A to its fleet name, without losing its playlists

**Date:** 2026-12-29 · **Backups:** `backups/playlists-before-fleet-*.tgz` on the
server and a copy off it, taken before any step below.

## What happened

Node A was renamed `station@localhost` to `station@station` so it could join
node B. Mnesia records the node name in the schema, so the store came up with
no tables, `ice_playlists_sup` crash-looped, and every playlist mount was down
for about two minutes. The name was reverted and all three mounts returned.

`deploy/UPGRADES.md` says the name must not change while the directory is in
use. That is right, and it was not enough: the station still *started* and
took the mounts down with it.

## Two changes, in this order

### 1. The guard: refuse a directory that belongs to another node

`ice_playlists_schema:migrate/1` treats `create_schema`'s `already_exists` as
success, starts Mnesia, and the store then finds no tables. After
`mnesia:start()`, `mnesia:system_info(db_nodes)` names the node the schema
belongs to. When that is not this node, `migrate/1` returns
`{error, {schema_node_mismatch, {Expected, Actual}}}` and stops Mnesia, and
the application does not start: a refusal with both names in the log, not a
restart loop with the mounts down.

Test first. The test cannot rename a VM, so it reproduces the situation the
way Mnesia does: a schema created under one node, read by another. That needs
a second node, so the test uses `peer:start/1` — the distribution test
pattern the project already uses — to create the schema on a peer and migrate
from the origin. The test must fail without the guard.

### 2. The migration: rewrite the schema to the new name

Mnesia's own operation for this is `mnesia:change_node_copy/3`, applied to
every table: it copies each table to the new node and removes the old one
from the schema. Run as a script in the container on the existing volume:

1. Back up (done).
2. Start a throwaway node named `station@localhost` on the volume, start
   Mnesia, and for each table call
   `mnesia:change_node_copy(Table, 'station@station', [disc_copies])`, with
   `ram_copies` for the `track` table.
3. Stop Mnesia. The schema now names `station@station`.
4. Set `STATION_NODE_NAME=station@station` and recreate the container.
5. Verify: both playlists present with the same track counts, both mounts
   streaming, and `db_nodes` is the new name.

If step 4 fails, restore the backup into the volume and revert the name: the
backup is the whole directory, so this is a file copy.

## Why this order

The guard makes the migration safe to attempt: if the rewrite does not take,
the station refuses with a clear message instead of crash-looping. And the
guard is what stops the next person from repeating the outage.

## Out of scope

Replicating the playlist store to node B. Playlists stay per-node.
