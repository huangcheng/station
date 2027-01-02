# Station development verification · 2027-01-02

The [roadmap](../../../ROADMAP.md) uses planning labels. These measurements
cover a working tree based on `3ad7a21`, including local playout changes.
No release was tagged. The [deployment guide](../../../deploy/README.md)
and [fleet runbook](../../../deploy/FLEET.md) describe operational steps.

Run the commands from the repository root on a disposable test machine
with loopback networking. Use OTP 27, rebar3, Python, FFmpeg with libmp3lame
and libopus, FFprobe, OpenSSL, curl, uv and Node. The release tests use
fixed loopback ports and short names. Run them sequentially, away from any
running station. Every source below uses generated tones.

## v0.4 and v0.5 · Recovery and visibility

```sh
epmd -address 127.0.0.1 -daemon
rebar3 eunit
rebar3 xref
STATION_TEST_RECOVERY=1 scripts/e2e-cluster.sh
STATION_TEST_AGENT=1 scripts/e2e-cluster.sh
```

| Failure or action | What the listener received | Observation |
| --- | --- | --- |
| Kill the source mount on A | B's existing socket decoded 440 then 880 Hz | A stayed up. Both nodes reported one listener before the fault. B's fallback gained the listener. The source carried its ICY name across the link. |
| Close A cleanly | A fresh listener on B decoded 440 Hz after restart | B lost the stale registration, then saw exactly one remote mount. |
| Disconnect the Erlang link | B's original socket decoded 440 then 880 Hz | Longest interval between 2 KiB reads was 277 ms. Registration returned on reconnect. |
| Halt A without shutdown | The socket on B decoded 440 then 880 Hz. Fresh playback after restart decoded 440 Hz. | Longest interval was 284 ms. The stale mount disappeared and the fallback count returned to zero on listener close. |
| Drain the managed hybrid | New local connection refused with 503. A listener through the gateway could still receive the hybrid's source. | Agent mode, membership and peer connection were observed separately. |
| Revoke the hybrid and approve a new grant | The edge listener closed. The gateway socket decoded 880 then 440 Hz. | Network reported one listener on the remote source, then one on the local fallback, then zero. Routing predicted the standby. Operations recorded primary, standby and primary in order. |
| Delete a playlist without a fallback | The deleted mount's listener closed while the other stream kept receiving bytes. | Covered by the playlist test below. |

The fault controller runs independently of reads. The MP3 decoder reported
a frame error at some switch boundaries. Buffered read intervals measure
delivery, and cannot establish the audible gap. The disconnect test allows
immediate reconnect. It does not simulate a sustained inter-host partition.
Independent fallback sources must already be on air. Forwarding creates no
audio replica or single-writer election. New tune predictions require a
reachable gateway and remove all sources on the affected owner.

Operations integrates adjacent known listener counts from the same gateway
over intervals up to 45 seconds. The displayed coverage excludes missed
polls. A measured zero and unavailable data have different representations.
The tests compare real loopback traffic with the API used by the Console.
Browser layout tests use sample data. Public edge latency and external
notification delivery still need an authorized rehearsal.

## v0.6 and v0.7 · Programming and access

```sh
python3 scripts/test-schedule.py
python3 scripts/test-render-program.py
python3 scripts/test-fleet-tools.py
scripts/e2e-playlists.sh
scripts/e2e-console.sh
npm ci --prefix console/frontend
scripts/test-console.sh
```

- The playlist test injects 23:59, 00:00 and 00:01 UTC into three timer
  processes. The midnight job changed the genre and selected shuffle.
  The next run found it already applied. The same connection decoded
  440 then 880 Hz. Invalid roots were refused, deletion was audited and
  a trashed file was restored. During a simulated storage outage the
  scanner dropped the inaccessible root and rediscovered it after return.
  The other root stayed indexed and its original listener decoded 880 Hz
  during the outage. After a full release restart a fresh connection to the
  restored playlist decoded 880 Hz. The outage test covers an independent
  healthy source. It cannot preserve audio from an inaccessible file.
- The Console preview resolved a draft against the running library without
  saving or changing the on-air playlist. Unit tests cover weekday overrides,
  clock changes, order-only changes, empty selections, invalid imports and
  preservation of the current program. The guide only offers calendar
  events for real future instants.
- [Release tests](../../../console/backend/tests/test_release.py) exercise
  signed-out, observer and out-of-scope DJ requests across registered
  operator routes. Other tests cover assigned skips and operator writes.
  A changed DJ assignment rejected that session after restart and left the
  operator signed in. Restoring the assignment or removing and re-adding
  the account did not revive the old cookie. A memory-only Console ends
  all sessions on restart. Audit history retained 10,000 rows and exposed the
  newest 100. The first upgrade requires a new login. See
  [account setup](../../../deploy/README.md#console-storage-and-accounts).
- The Console suite passed 64 backend tests and 54 frontend tests, plus
  the production build. Chromium layout checks covered 13 views at 360,
  768, 900, 980 and 1360 px, including dark mode at 980 px. The full server tree passed 257 EUnit tests and
  xref. Test counts include local playout work present during the run.

## v0.8 · Studio and listener controls

With a built frontend, installed Playwright and Chromium, run the following
using a path to the Playwright module if it is installed outside the repo.

```sh
node scripts/check-fleet.cjs /path/to/playwright
STATION_MEASURE_STUDIO=1 node scripts/check-radio.cjs /path/to/playwright
```

Headless Chromium 149.0.7827.55 on macOS used an 850 px high viewport.
After resuming motion the check skipped five frames, then recorded 60
animation frame intervals. The heap reading is for JavaScript only.

| Width | Median | 95th percentile | Heap |
| --- | ---: | ---: | ---: |
| 390 px | 49.9 ms | 66.6 ms | 16.3 MiB |
| 1280 px | 133.3 ms | 166.6 ms | 17.1 MiB |

These short, slow runs include startup. The measurement spans fewer
than the 90 frames needed to evaluate hardware scale adaptation. The player retried a failed connection,
kept one audio element playing through reduced motion, denied location
and simulated context loss, then switched channels and stopped. The
check exercised camera key handling and a simulated native picker.
Test steady frame times, battery drain, real receivers, screen lock,
background playback and OS controls on physical phones and desktops
before signing off. A narrow desktop viewport cannot establish those.

## v0.9 · Compatibility and capacity

```sh
rebar3 as core release
rebar3 as prod release
python3 scripts/check-capacity.py --listeners 32 --seconds 30 --formats
python3 scripts/check-capacity.py --listeners 64 --seconds 300
```

| Client or fixture | Coverage | Scope |
| --- | --- | --- |
| FFmpeg 5.1.9 source, curl 7.88.1 and Python HTTP listeners | Icecast source login, MP3, ICY response header, byte counts, decoded 440 Hz | Both assembled releases |
| FFmpeg AAC/ADTS and Opus/Ogg sources | MIME types and decoded 660 Hz soon after connection | Both releases, early join only |
| EUnit sockets | SOURCE, PUT, occupied mounts, Shoutcast v1, basic, htpasswd and URL authentication including denials | Core wire tests in the full tree |
| Chromium | Generated MP3, retry, guide, channel switching, regional handoff | Local browser fixtures |
| Station Radio and Console | Optional routing, managed membership and playout | Station extensions outside the standalone Icecast core |

This matrix does not establish byte parity with Icecast 2.4.4. A side-by-side
reference run, late joins after Ogg headers leave the burst buffer and
additional native clients are still open. Console programming, agent
membership and channel selection use separate interfaces. They do not
extend the Icecast client protocol.

The sustained run used Linux 7.3.7 OrbStack aarch64, eight visible CPUs,
OTP 27 with `ERL_FLAGS="+S 3:3"` and one local FFmpeg 128 kb/s MP3 source.
Each release ran separately with 64 concurrent connections for 300 seconds.
CPU is BEAM process time divided by elapsed time, in percent of one CPU.
RSS is the process high-water mark. One full recording per profile was
decoded with FFmpeg error checking. Initial burst data can extend its duration.

| Profile | CPU | Peak KiB | Slowest first KiB | Largest 4 KiB interval | Min bytes per client | Decoded | Disconnects |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| core | 11.9% | 116,240 | 8 ms | 295 ms | 4,834,304 | 302.16 s | 0 |
| prod | 11.9% | 122,156 | 14 ms | 297 ms | 4,834,304 | 302.16 s | 0 |

The script fails on early EOF, wrong HTTP status or type, a first KiB or
read interval above three seconds, less than 14,000 bytes per second on
average, failed tone detection or decoded duration more than one second
short. First byte delivery and time to audible playback differ. This run
does not determine a safe public listener limit. Run a longer soak on
target hardware with TLS, realistic network delays and growing concurrency.
The CI workflow adds a shorter 32-listener check and preserves JSON lines.
A local run of that check passed both formats on each release with no
disconnects. Its largest read intervals were 287 ms on core and 1,429 ms
on prod. The latter warrants investigation under repeatable host load.

## v1.0 · Release decision

```sh
scripts/test-entrypoint.sh
scripts/test-upgrade.sh
scripts/build-release.sh
(cd _build/releases && sha256sum station-*.tar.gz > SHA256SUMS && sha256sum --check SHA256SUMS)
```

The entrypoint test passed. The locally assembled fresh-install archive
and the built frontend each passed their local SHA-256 manifest checks. Use a fresh workspace for the archive step because
an existing archive for the same version is protected from replacement.

The isolated upgrade test installed 0.1.0, installed 0.1.1 live, rolled
back and advanced through 0.1.2. The listener continued receiving data and
metadata during hot changes. Bytes advanced from 3,098,036 to 3,903,772
through rollback. Restart verification was separate. State layout,
supervision and application changes require [upgrade review](../../../deploy/UPGRADES.md).
The Console suite restored SQLite into a fresh path. Fleet tooling tested
a simulated rollout rollback.

Keep promotion manual. Run hosted CI on the exact candidate, verify both
downloaded manifests, install the same artifacts on isolated staging hosts,
restore media, playlists and Console state, and record playback during an
actual rolling rollback. Complete the physical device and network tests
above before making a production-readiness claim.
