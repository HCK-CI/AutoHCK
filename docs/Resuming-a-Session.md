# Resuming a previous session

AutoHCK can bring a finished test session back up — boot the same studio and
client VMs, in the state the run left them, with the HLK environment reconnected.
This is how you investigate a failure after the fact: retrieve a crash dump,
re-read logs on the guest, inspect the HLK Studio UI, or re-run a single test by
hand.

## Commands

```bash
bin/auto_hck test --latest-session              # resume the most recent session
bin/auto_hck test --session <workspace path>    # resume a specific session
```

`--latest-session` follows the `latest` symlink under `workspace_path`.
`--session` takes the timestamped run directory, for example:

```bash
bin/auto_hck test --session \
  ~/HCK-CI/workspace/hcktest/vioserial-Win2022x64/2026_12_29_00_28_26
```

> **Run this in a real terminal.** Resuming always ends in an interactive
> console, so it must have a TTY. Under `nohup`, CI, or with stdin redirected
> from `/dev/null`, the console sees end-of-file immediately and the session
> tears itself down within a second. See [Caveats](#caveats).

## Requirements

A session can be resumed only if its workspace still holds:

- `session.json` — the saved command line, written when the run started.
- the run's `*-snapshot.qcow2` **overlays** — the VM disks.

Both live in the run's timestamped workspace directory. AutoHCK keeps the
overlays deliberately for this purpose, which is why they are not deleted when a
run finishes (see [Gold images and overlays](Gold-Images.md)).

**Deleting a workspace directory — or running with `--cleanup-workspace`, or
letting `bin/cleanup_workspace` sweep it — makes that session permanently
unresumable.** The gold images are unaffected, but the run's state is gone. Copy
anything you care about out first.

Check before you rely on it:

```bash
ls ~/HCK-CI/workspace/hcktest/<tag>/<timestamp>/session.json
ls ~/HCK-CI/workspace/hcktest/<tag>/<timestamp>/*-snapshot.qcow2
```

## What gets restored

`session.json` holds the original invocation — platform, drivers, driver path and
every other option:

```json
{
  "test": { "platform": "Win2022x64", "drivers": ["vioserial"],
            "driver_path": "/home/user/HCK-CI/drivers/...", "manual": false, ... },
  "common": { "workspace_path": "/home/user/HCK-CI/workspace/hcktest/...", ... },
  "mode": "test",
  "command_line": "bin/auto_hck -w ... test -d vioserial -p Win2022x64 --driver-path ..."
}
```

Two things are overridden on load (`lib/session.rb`):

| Field | Override | Consequence |
|---|---|---|
| `test.manual` | forced to **`true`** | The session **parks** instead of re-running tests — regardless of what the original run recorded |
| `common.workspace_path` | set to the **original** run directory | Output is written back into the same directory, not a new one |

The first is the important one: resuming does **not** repeat the test run. It
restores the environment and hands it to you.

## What a resume looks like

A typical resume takes about five minutes:

```
Restoring workspace from .../2026_12_29_00_28_26
Starting QemuMachine0002_CL00          studio, booted from its overlay
Waiting for studio to load...
Starting QemuMachine0002_CL01          client, booted from its overlay
Initiating connection to studio
... toolsHCK transferred ...
Applying custom rejected test names, selected 23 tests
AutoHCK switched in manual mode. Waiting for manual exit.
Type 'exit' and press ENTER to exit manual mode
```

Only the clients the run actually used are booted. A driver whose JSON sets
`"support": false` never starts CL2, so you get the studio and one client.

At the prompt the VMs are live and reachable. Each VM's QEMU command line is
recorded in the run log and includes its VNC display and monitor port, e.g.
`-vnc :13` and `-monitor telnet::10012`. Grep the log for `-vnc` to find them,
then connect a VNC client to inspect the desktop or drive the HLK Studio UI
directly.

## The manual console

"Manual mode" is an interactive **Ruby console** — `binding.irb`, opened inside
the running test engine (`pause_run` in
`lib/engines/hcktest/hcktest.rb`). It is not merely a "press a key to continue"
pause, and that makes it considerably more useful than the name suggests.

The prompt shows what you are bound to:

```
irb(#<AutoHCK::HCKTest:0x00007f...>):001>
```

Because the console is bound inside the `HCKTest` instance, its live objects are
in scope:

| Object | Class | What it is |
|---|---|---|
| `@project` | `AutoHCK::Project` | The run: options, workspace path, logger, engine |
| `@studio` | `AutoHCK::HCKStudio` | The HLK studio VM |
| `@studio.tools` | `AutoHCK::Tools` | Studio tools connection |
| `@clients` | Hash | Client VMs, keyed by name — e.g. `["CL1"]` |
| `@tests` | `AutoHCK::HCKTest::Tests` | The test set, including results |
| `@driver_path` | `String` | Path to the driver under test |

Useful starting points:

```ruby
@project.workspace_path            # where artifacts are being written
@project.options.test.platform     # restored platform, e.g. "Win2022x64"
@project.options.test.drivers      # e.g. ["vioserial"]
@project.options.test.session      # the restored session path
@clients.keys                      # which clients are up
```

> **The console does not print results.** AutoHCK redirects `$stdout` to its
> logger, so inside the console `puts` produces no visible output and IRB's
> `=> value` result line is not shown either — the prompt simply advances. The
> expressions *are* evaluated; you just cannot see what they returned.
>
> Write what you need to a file instead:
>
> ```ruby
> File.write('/tmp/probe.txt', @project.workspace_path)
> ```
>
> then read it from another shell. This catches people out immediately, because
> the console looks broken when it is working fine.

Treat it as a debugging aid. Anything you invoke runs against live VMs.

### Leaving the console

Type `exit` and press ENTER. AutoHCK then shuts the VMs down cleanly, generates
the result reports, and exits:

```
Manual exit. AutoHCK will continue.
Exiting HLKClient CL1
Sending powerdown signal to QemuMachine0002_CL01 via QMP
Generating HTML results report
```

The same teardown runs if the console reaches end-of-file.

## Retrieving a crash dump

Resuming is the supported way to get at a dump after a run has ended. With the
session up:

1. Find the dump location. Test entries in `results.yaml` carry a `dump_path`
   field, and per-test log archives (`<timestamp>-<testid>.zip`) are already in
   the workspace.
2. Connect to the client VM over VNC and collect the dump from the guest
   (`C:\Windows\MEMORY.DMP` and `C:\Windows\Minidump\` by default), or pull it
   through the studio's file transfer.
3. Copy it somewhere outside the workspace before exiting, so a later cleanup
   cannot remove it.

Related but distinct: `bin/auto_hck test --dump` is a *different* feature. It
generates per-VM shell scripts that let you relaunch the test machines by hand
(`bin/run_dump <script>`), rather than resuming a finished session. Use
`--latest-session` to investigate a run that already happened; use `--dump` to
reproduce a setup manually.

## Caveats

**Resuming rewrites the run's result reports.** On exit AutoHCK regenerates
`results.html` and `results.yaml` into the same workspace — even though no tests
were re-run. Verdicts are re-read from the studio and stay correct, but
per-test detail recorded during the original run is not reproduced: execution
times come back as `0.0` and `dump_path` entries come back empty. Observed on a
23-test run, `results.yaml` dropped from ~58 KB to ~10 KB.

**Resuming also replaces the run log.** `<tag>.log` is reopened under the same
name on every invocation, so the original run's log is overwritten wholesale —
not appended to. A 234 KB log from an 11-hour certification run was replaced by
a 19 KB log of the resume, with nothing from the test day left in it.

Files that survive a resume, because their names carry a timestamp:

| Survives | Overwritten |
|---|---|
| `junit.xml` | `results.yaml` |
| `<timestamp>_<tag>.hlkx` | `results.html` |
| `<timestamp>-<testid>.zip` per-test archives | `<tag>.log` |
| `<timestamp>_toolsHCK.log` | |

**Copy the whole run directory elsewhere before resuming** if the original
results, timings or log matter to you:

```bash
cp -a <workspace>/<tag>/<timestamp> ~/keep/   # before bin/auto_hck test --session ...
```

**It needs a TTY.** The console is `binding.irb`; end-of-file on stdin ends it
immediately. Launching detached (`nohup`, `setsid`, `< /dev/null`, most CI
runners) causes the session to come all the way up and then tear straight back
down, with no error — it looks like a crash but is simply EOF. Use a terminal, or
`tmux` / `screen` if you need to detach.

**Overlays grow.** Each resume writes to the same overlays, so they expand.
Budget a few GiB per run.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Failed to load session from <path>` | `session.json` missing or malformed | Confirm the path is the timestamped run directory, and that the original run got far enough to save a session |
| Session comes up, then immediately exits | Console hit EOF — no TTY | Run in a real terminal; see Caveats |
| `Could not open backing file` | A gold image was moved, renamed or deleted after the run | Restore the gold image path, or start a fresh run |
| `--latest-session` resumes the wrong run | The `latest` symlink points at a different session | Use `--session <path>` explicitly |
| No `*-snapshot.qcow2` in the workspace | Overlays were cleaned up | Not resumable — start a new run |
| Only one client boots | The driver sets `"support": false`, so CL2 was never used | Expected |
