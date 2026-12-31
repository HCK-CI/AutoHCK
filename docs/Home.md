# AutoHCK

[![CircleCI](https://circleci.com/gh/HCK-CI/AutoHCK.svg?style=svg)](https://circleci.com/gh/HCK-CI/AutoHCK)

AutoHCK is a tool for automating [HCK](https://docs.microsoft.com/en-us/windows/win32/w8cookbook/windows-hardware-certification-kit)/[HLK](https://docs.microsoft.com/en-us/windows-hardware/test/hlk/), test frameworks for Windows hardware drivers (WHQL certification), doing all the boilerplate steps in the process leaving you with simply choosing which driver you want to test on what OS.

## What is WHQL

The Windows Hardware Quality Labs (WHQL) certification is intended to help ensure that hardware and drivers for devices meet certain quality and compatibility standards. By obtaining WHQL certification, a device manufacturer is able to demonstrate that their products have been tested and found to be compatible with the Windows operating system.

In general, the WHQL certification process can be helpful for both device manufacturers and users. For manufacturers, obtaining WHQL certification can help to ensure that their products will work properly with the Windows operating system, which can improve the user experience and help to build trust with customers.

For users, the WHQL certification process can help to ensure that the hardware and drivers they are using are of high quality and are compatible with the Windows operating system. This can help to reduce the risk of errors and other problems, and can help to improve the overall stability and performance of the user's system.

Overall, the WHQL certification process can be helpful in ensuring that hardware and drivers for devices are compatible with the Windows operating system and are of high quality. This can benefit both device manufacturers and users.


## Getting Started

See [Getting Started](Getting-Started.md) for prerequisites, dependency clones, configuration, and first-time validation steps.

| Page | Covers |
|---|---|
| [Getting Started](Getting-Started.md) | Host prerequisites, dependencies, configuration |
| [Naming convention](Naming-convention.md) | Choosing a platform; what the name suffixes mean |
| [Image Installation](Image-Installation.md) | ISOs, product keys, answer files, running `install` |
| [Gold images and overlays](Gold-Images.md) | What `install` produces, disk sizing, safe inspection |
| [Resuming a session](Resuming-a-Session.md) | Bringing a finished run back up, retrieving dumps |
| [Test config behavior](Test-config-behavior.md) | How test selection and filtering resolve |
| [Functest engine](Functest-Engine.md) | The functional-test engine |
| [Network namespace design](Network-Namespace-Design.md) | How AutoHCK runs QEMU without root |

## Usage

Once everything is installed and configured, run AutoHCK from the repository root:

```bash
bin/auto_hck <command> [options]
```

For all options, run:

```bash
bin/auto_hck --help
bin/auto_hck test --help
bin/auto_hck install --help
```

### CLI reference

The listing below is a **snapshot** and can lag the code. `bin/auto_hck --help`
is always authoritative — if an option here is missing or differs, trust
`--help`:

```bash
bin/auto_hck --help
bin/auto_hck test --help
bin/auto_hck install --help
```

Common options plus subcommand summaries:

```text
Usage: auto_hck.rb [common options] <command> [command options]

        --share-on-host-path <path>  For using Transfer Network specify the directory to share on host machine
        --verbose                    Enable verbose logging
        --config <override.json>     Path to custom override.json file
        --client_world_net           Attach world bridge to clients VM
        --client-ctrl-net-dev <client-ctrl-net-dev>
                                     Client VM control network device (make sure that driver is installed)
        --client-world-net-dev <client-world-net-dev>
                                     Client VM world network device (default: e1000e; make sure that driver is
                                     installed). Ignored unless --client_world_net. Example: virtio-net-pci
                                     (NetKVM world/L3)
        --attach-debug-net           Attach debug network to all VMs
        --id <id>                    Set ID for AutoHCK run
    -v, --version                    Display version information and exit
    -w <path>                        Internal use only
        --whiteboard <text>          Custom text logged, added to HTML results and JUnit properties
        --cleanup-workspace          Remove this run's workspace directory before exiting, after all
                                     results have been generated and uploaded
    -h, --help                       Show this message
Usage: auto_hck.rb test [test options]

    -p, --platform <platform_name>   Platform for run test
    -d, --drivers <drivers_list>     List of driver for run test
        --driver-path <driver_path>  Path to the location of the driver wanted to be tested
        --supplemental-path <supplemental_path>
                                     Path to the supplemental content folder (e.g. for README)
        --package-with-driver [package_action]
                                     Include driver files in HLKX package (requires --driver-path)
                                     Use --package-with-driver or --package-with-driver=keep to include driver with original signature
                                     Use --package-with-driver=unsigned to remove signature from the driver before including
    -c, --commit <commit_hash>       Commit hash for CI status update
        --svvp                       Run SVVP tests for specified platform instead of driver tests
        --dump                       Create machines snapshots and generate scripts for run it manually
        --gthb_context_prefix <gthb_context_prefix>
                                     Add custom prefix for GitHub CI results context
        --gthb_context_suffix <gthb_context_suffix>
                                     Add custom suffix for GitHub CI results context
        --playlist <playlist>        Use custom Microsoft XML playlist
        --select-test-names <select_test_names>
                                     Use custom user text playlist
        --reject-test-names <reject_test_names>
                                     Use custom CI text ignore list
        --enable-vbs                 Enable VBS, HVCI, and Credential Guard on clients: sets the guest registry
                                     keys, enables hypervisor launch (bcdedit), reboots, and verifies that VBS
                                     and both security services are configured and running. Requires
                                     hypervisor-level support, e.g. a VSM platform
                                     (e.g. -p Win2025x64_gui_vsm) providing the required Hyper-V VSM CPU
                                     features, SMM, and TPM TIS device.
        --reject-report-sections <reject_report_sections>
                                     List of section to reject from HTML results
                                     (use "--reject-report-sections=help" to list sections)
        --boot-device <boot_device>  VM boot device
        --allow-test-duplication     Allow run the same test several times.
                                     Works only with custom user text playlist.
                                     Test results table can be broken. (experimental)
        --manual                     Run AutoHCK in manual mode
        --auto-manual                Run AutoHCK in normal mode and switch to manual mode only when failure is detected
        --package-with-playlist      Load playlist into HLKX project package
        --tag-suffix <tag_suffix>    Add custom suffix to HCK-CI tag to prevent name conflicts when using shared controller
        --fs-test-image-format <fs_test_image_format>
                                     Filesystem test image format (qcow2/raw). Default is qcow2.
                                     Has effect only when testing storage drivers.
        --aio-native                  Use aio=native for virtual disks (forces cache=none, cannot combine with --aio-threads)
        --aio-threads                 Use aio=threads for virtual disks (forces cache=none, cannot combine with --aio-native)
        --discard-unmap               Enable discard=unmap on all virtual drives (virtio-blk-pci and virtio-scsi-pci)
        --discard-granularity <size>  Set discard_granularity on virtio-blk-pci devices (implies --discard-unmap)
                                     Size can be a plain byte count or use a K/M/G suffix (e.g. 4096, 4K, 256K, 32M)
        --virtiofs-cache <mode>       Set virtiofsd cache mode for the virtio-fs device (default: always)
        --pcie-spare-root-ports <N>   Allocate N extra empty pcie-root-ports at boot for later hotplug (q35 only, default: 0)
                                     Max N depends on QEMU
        --cpu-maxcpus <N>             Set maxcpus for -smp (enables CPU hotplug when N > platform cpus)
                                     Cannot be combined with --extend-max-cpu
        --extend-max-cpu <N>          Add N CPU hotplug slots on top of the platform cpus (maxcpus = platform cpus + N)
                                     Use this instead of --cpu-maxcpus to stay platform independent.
                                     N must be >= 0; 0 is a no-op. Cannot be combined with --cpu-maxcpus
        --extensions <extensions_list>
                                     List of extensions for run test
        --net-test-speed <net_test_speed>
                                     Network test speed (in Mbps). Default is 10000.
                                     Has effect only when testing virtio-net-pci network device.
        --auto-retry-failed-tests <auto_retry_failed_tests>
                                     Automatically retry failed tests specified number of times to mitigate transient failures.
                                     Use with caution, it can hide real issues if used excessively.
                                     Results files (like HLKX, results.html, results.xml) contain information about test objects,
                                     so if a failed test is retried and passed on retry, it will be marked as passed in results files,
                                     without any indication that it was failed at the beginning. It is recommended to check logs for
                                     failed tests if this option is used.
                                     Possible values:
                                       -1 - retry indefinitely until all tests pass;
                                       0 - do not retry failed tests;
                                       N - retry failed tests up to N times.
        --query <query>              Run a query and exit without starting a test session.
                                     Supported queries: images-names
        --query-output-file <path>   Write query output to the specified file in addition to the log
        --session <path>             Bring up a previous test session from its workspace path
        --latest-session             Bring up the most recent test session
        --attach-devices <devices_list>
                                     Comma-separated list of devices to attach to the Client system. Bypasses driver processing.
                                     Use carefully, as invalid/duplicate devices can break the test environment.
        --device-option DEVICE,prop=value[,...]
                                     Add QEMU device properties for DEVICE (can be repeated; concatenated per device).
                                     Example: --device-option virtio-net-pci,disable-legacy=on
        --test-binaries-path <test_binaries_path>
                                     Path to arbitrary binaries/content needed by the test (e.g. a third-party installer);
                                     available to test steps as @test_binaries_path@ (used with functest engine).
                                     When set without --driver-path, driver installation is skipped and configured
                                     devices are attached without installing their driver package.
        --category <test_suite_name> Run functest test suite (used with functest engine)
        --testcase <test_case_names> Run specific functest test cases, comma-separated (used with functest engine)
        --virtio-vectors <N>         Set MSI-X vectors on the virtio device under test.
                                     Supported by all virtio-pci devices.
                                     QEMU auto-assigns vectors; use this to override.
        --virtio-queues <N>          Set virtqueues on the virtio device under test.
                                     Supported devices: virtio-net-pci, virtio-scsi-pci, virtio-blk-pci.
        --test-param KEY=VALUE       Set a test parameter (can be repeated, available as @KEY@ in test JSON)
        --junit-env <ENV|PROPERTY=ENV>
                                     Copy an environment variable into JUnit properties (can be repeated).
                                     ENV records the variable under its own name; PROPERTY=ENV sets the property name.
                                     Defaults: fmf_node=TMT_TEST_NAME, tmt_job_id=TMT_JOB_ID,
                                     testing_farm_request_id=TESTING_FARM_REQUEST_ID. Unset variables are omitted.
    -h, --help                       Show this message
Usage: auto_hck.rb install [install options]

        --debug                      Enable debug mode
    -p, --platform <platform_name>   Install VM for specified platform
    -f, --force                      Install all VM, replace studio if exist
        --skip_client                Skip client images installation
    -d, --drivers <drivers_list>     List of driver attach in install
        --driver-path <driver_path>  Path to the location of the driver wanted to be installed
        --no-reboot-after-bugcheck   Keep system in crashed state after crash for debugging (disables automatic reboot)
    -h, --help                       Show this message
```

### Selective CI (`triggers_check`)

`--diff` and `--triggers` are **not** on `bin/auto_hck test`. Use the standalone helper to decide whether CI should run tests:

```bash
bin/triggers_check --diff /path/to/diff.txt --triggers /path/to/triggers.yml
```

Exit code `0` means at least one trigger matched (run tests); exit code `1` means skip tests.

```text
Usage: triggers_check [--help] <options>

        --debug                      Printing debug information (optional)
        --diff <diff_file>           Path to text file containing a list of changed source files
        --triggers <trigger_file>    Path to text file containing a list of triggers
        --trigger_keys <trigger_keys>
                                     List of trigger keys
    -h, --help                       Show this message
```

### Dump mode

In dump mode, AutoHCK generates bash script files for each VM with all preparation steps. You can edit these files, update the QEMU command line, and then run it.

### Manual mode

In manual mode (`--manual`), AutoHCK performs the following steps:

- Run VMs
- Configure HLK environment (if driver binary present)
- Run selected tests (if driver binary present)
- Stop automatic test runs and start waiting for a manual exit
- Stop VMs and save all run logs

The "manual exit" wait is an interactive **Ruby console** (`binding.irb`) opened
inside the running test engine, with the live `@project`, `@studio`, `@clients`
and `@tests` objects in scope. While it is open the VMs stay up and reachable —
each VM's VNC display and monitor port are recorded in the run log.

Type `exit` and press ENTER to leave the console; AutoHCK then shuts the VMs down
and writes the results.

> Manual mode needs a **TTY**. Because the wait is `binding.irb`, end-of-file on
> stdin ends it immediately — under `nohup`, CI, or with stdin redirected from
> `/dev/null`, the session comes up and then tears straight back down within a
> second, with no error. Use a real terminal, or `tmux` / `screen`.

> The console **does not print results**. AutoHCK redirects `$stdout` to its
> logger, so `puts` shows nothing and IRB's `=> value` line never appears — the
> prompt simply advances. Expressions are still evaluated; write what you need
> to a file, e.g. `File.write('/tmp/x', @project.workspace_path)`, and read it
> from another shell.

### Resuming a previous session

```bash
bin/auto_hck test --latest-session              # most recent session
bin/auto_hck test --session <workspace path>    # a specific session
```

Resuming boots the same VMs from the run's retained overlays and reconnects the
HLK environment, so you can investigate a finished run — retrieve a crash dump,
read guest logs, or drive the HLK Studio UI. Resuming always forces manual mode,
so it parks in the console rather than re-running tests.

See [Resuming a session](Resuming-a-Session.md) for requirements, the IRB
console, dump retrieval, and important caveats — in particular, resuming
**overwrites** the run's `results.html`, `results.yaml` and log.

### Examples

```bash
bin/auto_hck install -p Win11_25H2x64
bin/auto_hck install -p Win2019x64 --force
bin/auto_hck test -d Balloon -p Win10_2004x86_bios --driver-path /path/to/driver
bin/auto_hck test -d NetKVM -p Win10_2004x64 --driver-path /path/to/driver -c ec3da560827922e5a82486cf19cd9c27e95455a9
bin/auto_hck test --svvp -p Win10_2004x64 --driver-path /path/to/virtio-drv
bin/auto_hck test -d NetKVM -p Win10_2004x64 --driver-path /path/to/driver --manual
bin/auto_hck test -d NetKVM -p Win10_2004x64 --manual
bin/auto_hck test --latest-session
bin/triggers_check --diff /path/to/diff.txt --triggers /path/to/triggers.yml
```

### Workspace

When starting AutoHCK a session workspace will be created inside the workspace directory configured in `config.json` at the path:
  + in test mode: `workspace/[engine-type]/[devices-list]-[platform]/[timestamp]/`
  + in test svvp mode: `workspace/[engine-type]/svvp-[platform]/[timestamp]/`
  + in install mode: `workspace/[engine-type]/[platform]/[timestamp]/`

A `latest` symlink under `workspace/` points at the most recent session directory.

Inside AutoHCK will save the following files:
* qcow2 snapshots of the backing setup images: `[filename]-snapshot.qcow2`
* AutoHCK log file: `[devices-list]-[platform].log`
* toolsHCK guest log file: `[timestamp]_toolsHCK.log`
* archived tests log files: `[timestamp]-[testid].zip`
* archived driver binary: `[devices-list]-[platform].zip`
* Executables: `pre_start_[id].sh` `QemuMachine[id]_CL[id].sh` `post_stop_[id].sh` to rerun test setup machines manually.
* HLKX/HCKX file (after tests session ended): `[devices-list]-[platform].hlkx`

## Utils

### Cleanup

Workspaces are **not** self-cleaning. Each test run retains its VM disk overlays
(roughly 3 GB for a single-driver run, more if a crash dump is captured) so that
the session can be resumed later. Left alone they accumulate until the
filesystem fills, which will stall every QEMU process on the host mid-write.

Two ways to control this:

```bash
# 1. delete this run's workspace on exit, after results are generated and uploaded
bin/auto_hck test -d <driver> -p <platform> --driver-path <path> --cleanup-workspace

# 2. sweep run directories older than 30 days — suitable as a cron job
bin/cleanup_workspace
```

`bin/cleanup_workspace` reads `workspace_path` from your configuration and
removes timestamped run directories older than its cleanup interval (30 days by
default).

Deleting a workspace directory by hand is also safe. It only forfeits the
ability to resume that session with `--latest-session` / `--session`; gold images
live in `images_path` and are never touched by cleanup. See
[Gold images and overlays](Gold-Images.md) and
[Resuming a session](Resuming-a-Session.md).

## Authors

* **Lior Haim** - *Development* - [Daynix Computing LTD](https://github.com/Daynix)
* **Bishara AbuHattoum** - *Development* - [Daynix Computing LTD](https://github.com/Daynix)
* **Basil Salman** - *Development* - [Daynix Computing LTD](https://github.com/Daynix)
* **Kostiantyn Kostiuk** - *Development* - [Daynix Computing LTD](https://github.com/Daynix)
* **Vitalii Chulak** - *Development* - [Daynix Computing LTD](https://github.com/Daynix)
