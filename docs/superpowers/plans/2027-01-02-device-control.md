# v1.1 device management verification

The operator starts in Fleet. A Linux agent joins with a single-use
invitation and displays a confirmation code. Library, Playlists and
Programming select an immutable membership ID. The existing gateway
workflow also works without an agent.

## Control path

1. Install on an isolated release with the [fleet runbook](../../../deploy/FLEET.md#connect-a-device).
   Check the installer checksum, hidden invitation prompt, confirmation
   code, agent unit and local permissions.
2. Keep the five-second lease renewal independent of work polling. An
   agent with programming enabled pulls a bounded, short-lived operation
   over HTTPS. A mutation requires a second confirmation of the nonce,
   member, membership revision, mode and any relevant schedule revision.
   The agent issues only known requests to its local management port.
   Pending operations disappear on restart. A response can be lost
   after the write, so inspect live state before repeating a command.
3. Check that revocation blocks new work, removal persists and reapproval
   produces a new ID. The gateway checks exclusions on peer join and
   rechecks disconnects after a retry. A still-authorized transport can
   attempt another connection. Withdraw network access when retiring a host.
4. Playlists and approved roots carry content revisions. A remote save
   previews the device selection again. Only one agent should write to
   each node. Concurrent direct API writers can race the final local write.
   Standby copies selectors only and requires independently available media.
5. Host tasks need a private local plan, a fresh request and an administrator
   to execute the plan. Never give Console SSH credentials or a Docker socket.

## Reproduce locally

| Check | Evidence |
| --- | --- |
| `scripts/test-console.sh` | Package checksum and dry run, pairing expiry and attempt limit, operator isolation, interrupted requests, stale revisions, standby and host task guards, UI tests and bundle |
| `node scripts/check-fleet.cjs` with Playwright and Chromium installed | Fixture navigation, invitation command, switching device and gateway, folder and playlist requests, responsive views at 360, 390 and 1280 pixels |
| `python3 scripts/test-fleet-tools.py` | Simulated Docker command and image rollback, root filtering, local publication and certificate fixtures |
| `STATION_TEST_AGENT=1 scripts/e2e-cluster.sh` | Two releases, TLS and an actual HTTPS agent. Pair a hybrid, mount a generated library, create a playlist, decode 880 Hz through the gateway, reject stale edits, skip, remove, then exercise drain, fallback, revocation and reapproval |
| `rebar3 eunit && rebar3 xref` | OTP 27 socket suite and cross-reference analysis |

On 2027-01-02 the staged release passed three OTP 27 runs of 256 tests
and xref. The Console suite passed 68 backend and 54 frontend tests, and all eight
fleet tool tests passed. The browser fixture passed at all three widths.

During two earlier removal rehearsals the peers appeared connected after
the five-second retry while the gateway still excluded the source. The
cluster now checks both node and group joins and verifies disconnection
again after 250 ms. Two consecutive two-release rehearsals then passed.
The test requires three consecutive disconnected observations from both
sides before lease expiry and checks mount exclusion on each observation.

A fallback capture can produce MP3 frame warnings at the splice. The test
requires the generated primary and fallback tones in order on the same
socket. It makes no guarantee of gapless switching.

## Release checks still required

- Install from an empty Linux amd64 host and an empty Linux arm64 host
  using pinned images and dedicated test transport credentials. Verify
  a reboot and a clean recovery after interrupted enrollment.
- Rehearse image change and rollback against an isolated Compose inventory,
  verify the actual image IDs and decode playback again after recovery.
- Exercise the actual deployment's proxy body limits, libraries and
  corporate or cloud firewall policy. No production hosts are used by
  the local checks.
