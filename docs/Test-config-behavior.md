# Test Configuration Behavior

Test configuration provides the ability to configure guest/host before/after specific test runs.

## Where it lives

Test configuration is the **`tests_config`** array in a driver file,
`lib/engines/hcktest/drivers/<driver>.json`. Each element of the array is one
configuration block matched against test names.

```json
{
  "name": "VirtIO SCSI Driver",
  "device": "virtio-scsi-pci",
  "inf": "vioscsi.inf",
  "tests_config": [
    {
      "tests": ["Flush Test"],
      "kits": ["HLK2004", "HLK2022"],
      "skip_retry": true,
      "errata": "Flush Test - known HLK failure on Windows Server 2022 and Windows 10 22H2"
    },
    {
      "tests": [".*"],
      "pre_test_commands": [
        {
          "desc": "Initialize Disk",
          "guest_run": "Initialize-Disk -Number 1 -PartitionStyle GPT -ErrorAction SilentlyContinue; exit 0"
        }
      ]
    }
  ]
}
```

Blocks are matched by regex, so several can apply to the same test. Use
`"tests": [".*"]` for configuration that should apply to every test of that
driver.

For the authoritative field list and types, see `lib/models/test_config.rb`.

## Configuration Options

Test configuration has the following options:

- **tests** - List of tests where config should be applied (string parsed as a regex)
- **secure** - Optional boolean to run guest in Secure Boot
- **kits** - Optional list of kit names (e.g. `HLK2022`) limiting this block to those kits. Omit to apply to all kits
- **parameters** - Array of HLK test parameter name/value pairs
- **skip_retry** - Boolean (default `false`). When `true`, a matching test is not retried even if `--auto-retry-failed-tests` is in effect
- **errata** - Optional string recording a known-failure justification for the matching test. Appears in the results and marks the failure as expected
- **pre_test_commands** - Array of commands to run before test execution
- **post_test_commands** - Array of commands to run after test execution

### Pre and Post Test Commands Options

- **desc** - String description of the command
- **host_run** - Optional string command to run on the host
- **guest_run** - Optional string command to run on each client VM
- **guest_reboot** - This option is only applicable to post-start commands and is ignored for pre and post test commands. It controls whether the guest VM should be rebooted after certain operations, but has no effect in this context.
- **files_action** - Array of file operations to perform

### File Action Configuration Options

- **remote_path** - Path to file or directory on client VM
- **local_path** - Path to file or directory on the host running AutoHCK
- **direction** - Direction of the file action (default: `remote-to-local`)
- **move** - Boolean flag to move file/directory (default: `false`, means copy)
- **allow_missing** - Boolean flag to allow missing file/directory (default: `false`)

## Test Configuration Execution Order

Test configuration is executed in the following order:

1. **Pre test commands**
   1. Guest command is executed on each client VM
   2. Host command is executed on the host
   3. Files action is executed
2. **Test execution**
3. **Post test commands**
   1. Guest command is executed on each client VM
   2. Host command is executed on the host
   3. Files action is executed

## File Action Behavior

- If `allow_missing` flag is set to `false` and source file/directory is missing, an error is raised
- If `move` flag is set to `true`, file/directory is moved according to the direction
- If `move` flag is set to `false`, file/directory is copied according to the direction

- If `remote_path` is empty, files will be copied to C:\ drive
- If `local_path` is empty, files will be copied to the current workspace

### Path Replacements

Local path can use the following replacements:

- `@workspace@` - Path to current workspace
- `@safe_test_name@` - Safe name of current test
- `@client_name@` - Client name
- `@run_number@` - The current run number of a test that is executed multiple times

Guest run command can use the following replacements:

- `@workspace@` - Path to current workspace
- `@safe_test_name@` - Safe name of current test
- `@client_name@` - Client name
- `@run_number@` - The current run number of a test that is executed multiple times
- `@<driver_short_name>.driver_dir@` - Path to uploaded driver binary
- `@driver_short_name@` - Short name of driver (defined only in case of one driver is in test)
- `@driver_dir@` - Path to uploaded driver binary (defined only in case of one driver is in test)
