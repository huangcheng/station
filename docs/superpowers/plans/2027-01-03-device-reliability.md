# Device reliability verification

These are development checks from 2027-01-03. The releases ran in isolated
Linux containers with Erlang/OTP 27 and rebar3 3.27.0. Audio came from
generated tones. No production devices, credentials or media participated.

Three consecutive OTP 27 runs each passed 260 EUnit tests and xref.
Both release variants built. The Console passed 69 backend and 54 frontend
tests and its production build. All 10 fleet tooling tests passed.
The Fleet browser fixture passed at 360, 390 and 1280 pixels.

## Reproduce the checks

Start `epmd -address 127.0.0.1 -daemon` on a fresh test host. Use a UTF-8
locale, FFmpeg, FFprobe, OpenSSL, curl, Python 3, uv and the Console
dependencies. Run the cluster scripts separately as they share test ports.

| Command | Evidence |
| --- | --- |
| `python3 scripts/test-fleet-tools.py` | Fresh unit installation with simulated service and claim calls, real credential copies from 0400 and 0440, duplicate refusal, legacy adoption, build staging, tamper rejection and supervisor interruption. |
| `python3 scripts/check-library-cache.py --tracks 1150` | Real probe invocation count and elapsed time in two separate VMs. Each scan must see the expected title on every generated track. |
| `scripts/e2e-playlists.sh` | After trash and restore, restart with FFprobe replaced by a failing counter. The cached genre and playlist survive, the second VM never calls FFprobe and a listener decodes 880 Hz. |
| `STATION_TEST_RECOVERY=1 scripts/e2e-cluster.sh` | Drop the distribution link, halt the origin, restart it, then stop and restart the gateway. Inspect the existing socket and decode each recovered source. |
| `STATION_TEST_AGENT=1 scripts/e2e-cluster.sh` | Two releases, mutual TLS, HTTPS Console, real agent processes, active listener during switches and an outage longer than the managed lease. |
| `scripts/test-console.sh` | Authenticated request checks, revision and target checks, single delivery across Console restart, rollback confirmation, expiry, frontend tests and production build. |
| `node scripts/check-fleet.cjs /path/to/node_modules/playwright` | Production browser bundle with fixture data and generated audio. Verify exact upgrade and rollback bodies, full target in the dialog, and page width at 360, 390 and 1280 px. |
| `rebar3 eunit && rebar3 xref` | Wire and scanner tests, including stale results, same-size replacements, probe failures, damaged metadata and the playlist bridge during a slow scan. |
| `rebar3 as prod release && rebar3 as core release` | Full and standalone releases build on OTP 27. |

The Linux fixture also accepted the generated unit using
`systemd-analyze verify`. The test substitutes the service manager during
installation. The managed rehearsal runs the real supervisor and child
agents directly.

## Startup measurements

| Generated FLAC files | Scan | FFprobe calls | Time to catalog |
| ---: | --- | ---: | ---: |
| 1,150 | Cold | 1,150 | 54,181 ms |
| 1,150 | Warm | 0 | 37 ms |

Elapsed time begins with delivery of library roots and ends with the
catalog message. It excludes release boot, Mnesia updates, playlist
resolution and time to first audio. The files were short copies of a
test tone. Timings depend on the filesystem and CPU. Probe counts are
the repeatable assertion. New and changed files still need tag reads.
ZIP member names come from the current archive listing.

## Observed listener behavior

| Event | Existing listener | After recovery |
| --- | --- | --- |
| Distribution disconnect or abrupt origin exit | The gateway kept the socket and moved from 440 Hz to its configured 880 Hz fallback. | One remote registration reappeared. A fresh tune decoded 440 Hz. |
| Listening gateway restart | The gateway socket closed. The separate origin connection continued decoding 440 Hz. | A new connection through the gateway decoded the origin. |
| Agent upgrade and manual rollback | The gateway kept delivering the remote 880 Hz stream. | Console confirmed the requested digest after each switch. |
| Candidate exited or stalled | The existing socket kept receiving 880 Hz. | The runner restored the previous build and Console received the failure acknowledgement. |
| Console suspended beyond 20 seconds | The managed node isolated itself. The gateway socket moved from 880 Hz to its 440 Hz fallback. | Renewal restored the peer and mount. A new routed tune selected the primary and decoded 880 Hz. |

The switch tests exercise two locally staged versions of the same agent
with distinct digests, then incompatible fixtures that exit or hang.
A decoded capture establishes delivery of the expected tones. It does
not establish gapless playback. MP3 frame warnings can occur at a splice.
A surviving source and configured fallback are required to carry audio
through loss of the remote origin.

## Remaining release checks

Install on clean amd64 and arm64 Linux hosts with real systemd and
Docker. Rehearse adoption of any service overrides and measure cold and
warm time to first audio on the target hardware. Update one device at
a time with the [fleet runbook](../../../deploy/FLEET.md#supervised-agent-updates).
Verify heartbeats, observed connectivity, source ownership and decoded
playback from a separate host. Sustained WAN partitions, power loss
and a production rollout remain outside these loopback checks.
