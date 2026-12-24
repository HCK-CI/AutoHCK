# typed: true
# frozen_string_literal: true

module AutoHCK
  class CliCommonOptions < T::Struct
    extend T::Sig

    prop :verbose, T::Boolean, default: false
    prop :config, T.nilable(String)
    prop :client_world_net, T::Boolean, default: false
    prop :id, Integer, factory: -> { Integer(ENV.fetch('AUTOHCK_DEFAULT_ID', 2)) }
    prop :share_on_host_path, T.nilable(String)
    prop :workspace_path, T.nilable(String)
    prop :client_ctrl_net_dev, T.nilable(String)
    prop :client_world_net_dev, T.nilable(String)
    prop :attach_debug_net, T::Boolean, default: false
    prop :whiteboard, T.nilable(String)
    prop :cleanup_workspace, T::Boolean, default: false
    prop :attach_devices, T::Array[String], default: []
    prop :device_options, T::Hash[String, String], default: {}

    # Parses QEMU-style DEVICE,prop=value[,prop=value...] and concatenates
    # when the same DEVICE is specified more than once.
    sig { params(spec: String).void }
    def apply_device_option(spec)
      device, options = parse_device_option_spec(spec)
      existing = device_options[device]
      merged = existing.nil? || existing.empty? ? options : "#{existing},#{options}"
      self.device_options = device_options.merge(device => merged)
    end

    sig { params(spec: String).returns([String, String]) }
    def parse_device_option_spec(spec)
      parts = spec.split(',', 2)
      if parts.size < 2 || parts[0].to_s.empty? || parts[1].to_s.empty?
        raise AutoHCKError, "Invalid --device-option format: #{spec} " \
                            '(expected DEVICE,prop=value[,prop=value...])'
      end

      [T.must(parts[0]), T.must(parts[1]).delete_prefix(',')]
    end

    def create_parser(sub_parser)
      OptionParser.new do |parser|
        parser.banner = 'Usage: auto_hck.rb [common options] <command> [command options]'
        parser.separator ''
        define_options(parser)
        parser.on_tail('-h', '--help', 'Show this message') do
          puts parser
          sub_parser&.each_value do |v|
            puts v
          end
          exit
        end
      end
    end

    # rubocop:disable Metrics/AbcSize,Metrics/MethodLength
    def define_options(parser)
      parser.on('--share-on-host-path <path>', String,
                'For using Transfer Network specify the directory to share on host machine',
                &method(:share_on_host_path=))

      parser.on('--verbose', TrueClass,
                'Enable verbose logging',
                &method(:verbose=))

      parser.on('--config <override.json>', String,
                'Path to custom override.json file',
                &method(:config=))

      parser.on('--client_world_net', TrueClass,
                'Attach world bridge to clients VM',
                &method(:client_world_net=))

      parser.on('--client-ctrl-net-dev <client-ctrl-net-dev>', String,
                'Client VM control network device (make sure that driver is installed)',
                &method(:client_ctrl_net_dev=))

      parser.on('--client-world-net-dev <client-world-net-dev>', String,
                'Client VM world NIC model (default: e1000e; ensure its driver is installed).',
                'Applies to --client_world_net and tests that request world networking.',
                'Example: virtio-net-pci (NetKVM world/L3)',
                &method(:client_world_net_dev=))

      parser.on('--attach-debug-net', TrueClass,
                'Attach debug network to all VMs',
                &method(:attach_debug_net=))

      parser.on('--id <id>', Integer,
                'Set ID for AutoHCK run',
                &method(:id=))

      parser.on('-v', '--version',
                'Display version information and exit') do
        puts "AutoHCK Version: #{AutoHCK::VERSION}"
        exit
      end

      parser.on('-w <path>', String,
                'Internal use only',
                &method(:workspace_path=))

      parser.on('--whiteboard <text>', String,
                'Custom text logged, added to HTML results and JUnit properties',
                &method(:whiteboard=))

      parser.on('--cleanup-workspace', TrueClass,
                'Remove this run\'s workspace directory before exiting, after all',
                'results have been generated and uploaded',
                &method(:cleanup_workspace=))

      parser.on('--attach-devices <devices_list>', Array,
                'Comma-separated list of devices to attach to the Client system. Bypasses driver processing.',
                'Use carefully, as invalid/duplicate devices can break the test environment.',
                &method(:attach_devices=))

      parser.on('--device-option DEVICE,prop=value[,...]', String,
                'Add QEMU device properties for DEVICE (can be repeated; concatenated per device).',
                'Example: --device-option virtio-net-pci,disable-legacy=on',
                &method(:apply_device_option))
    end
    # rubocop:enable Metrics/AbcSize,Metrics/MethodLength
  end

  class CliTestOptions < T::Struct
    extend T::Sig

    prop :platform, T.nilable(String)
    prop :drivers, T::Array[String], default: []
    prop :driver_path, T.nilable(String)
    prop :test_binaries_path, T.nilable(String)
    prop :supplemental_path, T.nilable(String)
    prop :package_with_driver, Symbol, default: :none
    prop :commit, T.nilable(String)
    prop :svvp, T::Boolean, default: false
    prop :dump, T::Boolean, default: false
    prop :gthb_context_prefix, T.nilable(String)
    prop :gthb_context_suffix, T.nilable(String)
    prop :playlist, T.nilable(String)
    prop :select_test_names, T.nilable(String)
    prop :reject_test_names, T.nilable(String)
    prop :reject_report_sections, T::Array[String], default: []
    prop :boot_device, T.nilable(String)
    prop :allow_test_duplication, T::Boolean, default: false
    prop :manual, T::Boolean, default: false
    prop :auto_manual, T::Boolean, default: false
    prop :package_with_playlist, T::Boolean, default: false
    prop :enable_vbs, T::Boolean, default: false
    prop :tag_suffix, T.nilable(String)
    prop :fs_test_image_format, String, default: 'qcow2'
    prop :extensions, T::Array[String], default: []
    prop :net_test_speed, Integer, default: 10_000
    prop :auto_retry_failed_tests, Integer, default: 0
    prop :query, T.nilable(String)
    prop :query_output_file, T.nilable(String)
    prop :session, T.nilable(String)
    prop :latest_session, T::Boolean, default: false
    prop :category, T.nilable(String)
    prop :testcase, T.nilable(String)
    # Property name => environment variable. Defaults keep the historical
    # JUnit names (fmf_node, tmt_job_id, testing_farm_request_id).
    JUNIT_ENV_DEFAULTS = {
      'fmf_node' => 'TMT_TEST_NAME',
      'tmt_job_id' => 'TMT_JOB_ID',
      'testing_farm_request_id' => 'TESTING_FARM_REQUEST_ID'
    }.freeze
    prop :junit_env, T::Hash[String, String], factory: -> { JUNIT_ENV_DEFAULTS.dup }
    prop :drive_aio_state, T.nilable(String)
    prop :discard_unmap, T::Boolean, default: false
    prop :discard_granularity, T.nilable(String)
    prop :fs_daemon_cache_mode, T.nilable(String)
    prop :virtio_vectors, T.nilable(Integer)
    prop :virtio_queues, T.nilable(Integer)
    prop :pcie_spare_root_ports, T.nilable(Integer)
    prop :cpu_maxcpus, T.nilable(Integer)
    prop :extend_max_cpu, T.nilable(Integer)
    prop :test_params, T::Hash[String, String], default: {}

    def apply_discard_granularity(value)
      self.discard_unmap = true if value
      self.discard_granularity = value
    end

    # ENV records the variable under its own name. PROPERTY=ENV sets the
    # property name, which is how the defaults differ from the variable names.
    sig { params(spec: String).void }
    def apply_junit_env(spec)
      property, env_name = spec.include?('=') ? spec.split('=', 2) : [spec.downcase, spec]
      if property.to_s.empty? || env_name.to_s.empty?
        raise AutoHCKError, "Invalid --junit-env format: #{spec} (expected ENV or PROPERTY=ENV)"
      end

      self.junit_env = junit_env.merge(property => env_name)
    end

    # Absolute maxcpus. Mutually exclusive with the relative --extend-max-cpu,
    # which derives maxcpus from the platform's cpu count.
    sig { params(value: Integer).void }
    def apply_cpu_maxcpus(value)
      raise(AutoHCKError, '--cpu-maxcpus cannot be combined with --extend-max-cpu') unless extend_max_cpu.nil?
      raise(AutoHCKError, '--cpu-maxcpus must be a positive integer') unless value.positive?

      self.cpu_maxcpus = value
    end

    # CPU hotplug headroom relative to the platform's cpu count, so callers do
    # not need to know how many CPUs a platform defines. 0 is a valid no-op.
    sig { params(value: Integer).void }
    def apply_extend_max_cpu(value)
      raise(AutoHCKError, '--extend-max-cpu cannot be combined with --cpu-maxcpus') unless cpu_maxcpus.nil?
      raise(AutoHCKError, '--extend-max-cpu must be a non-negative integer') if value.negative?

      self.extend_max_cpu = value
    end

    def aio_native=(value)
      raise(AutoHCKError, '--aio-native cannot be combined with --aio-threads') if value && drive_aio_state == 'threads'

      self.drive_aio_state = 'native' if value
    end

    def aio_threads=(value)
      raise(AutoHCKError, '--aio-threads cannot be combined with --aio-native') if value && drive_aio_state == 'native'

      self.drive_aio_state = 'threads' if value
    end

    sig { params(name: String).returns(OptionParser) }
    def create_parser(name)
      OptionParser.new do |parser|
        parser.banner = "Usage: auto_hck.rb #{name} [test options]"
        parser.separator ''
        define_options(parser)
        parser.on_tail('-h', '--help', 'Show this message') do
          puts parser
          exit
        end
      end
    end

    # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
    def define_options(parser)
      parser.on('-p', '--platform <platform_name>', String,
                'Platform for run test',
                &method(:platform=))

      parser.on('-d', '--drivers <drivers_list>', Array,
                'List of driver for run test',
                &method(:drivers=))

      parser.on('--driver-path <driver_path>', String,
                'Path to the location of the driver wanted to be tested',
                &method(:driver_path=))

      parser.on('--test-binaries-path <test_binaries_path>', String,
                'Path to arbitrary binaries/content needed by the test (e.g. a third-party installer);',
                'available to test steps as @test_binaries_path@ (used with functest engine).',
                'When set without --driver-path, driver installation is skipped and configured',
                'devices are attached without installing their driver package.',
                &method(:test_binaries_path=))

      parser.on('--supplemental-path <supplemental_path>', String,
                'Path to the supplemental content folder (e.g. for README)',
                &method(:supplemental_path=))

      parser.on('--package-with-driver [package_action]', %i[keep unsigned],
                'Include driver files in HLKX package (requires --driver-path)',
                'Use --package-with-driver or --package-with-driver=keep to include driver with original signature',
                'Use --package-with-driver=unsigned to remove signature from the driver before including') do |pa|
        self.package_with_driver = pa || :keep
      end

      parser.on('-c', '--commit <commit_hash>', String,
                'Commit hash for CI status update',
                &method(:commit=))

      parser.on('--svvp', TrueClass,
                'Run SVVP tests for specified platform instead of driver tests',
                &method(:svvp=))

      parser.on('--dump', TrueClass,
                'Create machines snapshots and generate scripts for run it manually',
                &method(:dump=))

      parser.on('--gthb_context_prefix <gthb_context_prefix>', String,
                'Add custom prefix for GitHub CI results context',
                &method(:gthb_context_prefix=))

      parser.on('--gthb_context_suffix <gthb_context_suffix>', String,
                'Add custom suffix for GitHub CI results context',
                &method(:gthb_context_suffix=))

      parser.on('--playlist <playlist>', String,
                'Use custom Microsoft XML playlist',
                &method(:playlist=))

      parser.on('--select-test-names <select_test_names>', String,
                'Use custom user text playlist',
                &method(:select_test_names=))

      parser.on('--reject-test-names <reject_test_names>', String,
                'Use custom CI text ignore list',
                &method(:reject_test_names=))

      parser.on('--enable-vbs', TrueClass,
                'Enable Windows guest VBS, HVCI, and Credential Guard on clients',
                &method(:enable_vbs=))

      parser.on('--reject-report-sections <reject_report_sections>', Array,
                'List of section to reject from HTML results',
                '(use "--reject-report-sections=help" to list sections)') do |reject_report_sections|
        if reject_report_sections.first == 'help'
          puts ResultReport::DEFAULT_SECTIONS.join("\n")
          exit
        end

        extra_keys = reject_report_sections - ResultReport::DEFAULT_SECTIONS

        raise(AutoHCKError, "Unknown report sections: #{extra_keys.join(', ')}.") unless extra_keys.empty?

        self.reject_report_sections = reject_report_sections
      end

      parser.on('--boot-device <boot_device>', String,
                'VM boot device',
                &method(:boot_device=))

      parser.on('--allow-test-duplication', TrueClass,
                'Allow run the same test several times.',
                'Works only with custom user text playlist.',
                'Test results table can be broken. (experimental)',
                &method(:allow_test_duplication=))

      parser.on('--manual', TrueClass,
                'Run AutoHCK in manual mode',
                &method(:manual=))

      parser.on('--auto-manual', TrueClass,
                'Run AutoHCK in normal mode and switch to manual mode only when failure is detected',
                &method(:auto_manual=))

      parser.on('--package-with-playlist', TrueClass,
                'Load playlist into HLKX project package',
                &method(:package_with_playlist=))

      parser.on('--tag-suffix <tag_suffix>', String,
                'Add custom suffix to HCK-CI tag to prevent name conflicts when using shared controller',
                &method(:tag_suffix=))

      parser.on('--fs-test-image-format <fs_test_image_format>', String,
                'Filesystem test image format (qcow2/raw). Default is qcow2.',
                'Has effect only when testing storage drivers.',
                &method(:fs_test_image_format=))

      parser.on('--extensions <extensions_list>', Array,
                'List of extensions for run test',
                &method(:extensions=))

      parser.on('--net-test-speed <net_test_speed>', Integer,
                'Network test speed (in Mbps). Default is 10000.',
                'Has effect only when testing virtio-net-pci network device.',
                &method(:net_test_speed=))

      parser.on('--auto-retry-failed-tests <auto_retry_failed_tests>', Integer,
                'Automatically retry failed tests specified number of times to mitigate transient failures.',
                'Use with caution, it can hide real issues if used excessively.',
                'Results files (like HLKX, results.html, results.xml) contain information about test objects,',
                'so if a failed test is retried and passed on retry, it will be marked as passed in results files,',
                'without any indication that it was failed at the beginning. It is recommended to check logs for',
                'failed tests if this option is used.',
                'Possible values:',
                '  -1 - retry indefinitely until all tests pass;',
                '  0 - do not retry failed tests;',
                '  N - retry failed tests up to N times.',
                &method(:auto_retry_failed_tests=))

      parser.on('--query <query>', String,
                'Run a query and exit without starting a test session.',
                'Supported queries: images-names',
                &method(:query=))

      parser.on('--query-output-file <path>', String,
                'Write query output to the specified file in addition to the log',
                &method(:query_output_file=))

      parser.on('--session <path>', String,
                'Bring up a previous test session from its workspace path',
                &method(:session=))

      parser.on('--latest-session', TrueClass,
                'Bring up the most recent test session',
                &method(:latest_session=))

      parser.on('--category <test_suite_name>', String,
                'Run functest test suite (used with functest engine)',
                &method(:category=))

      parser.on('--testcase <test_case_names>', String,
                'Run specific functest test cases, comma-separated (used with functest engine)',
                &method(:testcase=))

      parser.on('--aio-native', TrueClass,
                'Use aio=native for virtual disks (forces cache=none, cannot combine with --aio-threads)',
                &method(:aio_native=))

      parser.on('--aio-threads', TrueClass,
                'Use aio=threads for virtual disks (forces cache=none, cannot combine with --aio-native)',
                &method(:aio_threads=))

      parser.on('--discard-unmap', TrueClass,
                'Enable discard=unmap on all virtual drives (virtio-blk-pci and virtio-scsi-pci)',
                &method(:discard_unmap=))

      parser.on('--discard-granularity <size>', String,
                'Set discard_granularity on virtio-blk-pci devices (implies --discard-unmap)',
                'Size can be a plain byte count or use a K/M/G suffix (e.g. 4096, 4K, 256K, 32M)',
                &method(:apply_discard_granularity))

      parser.on('--virtiofs-cache <mode>', %w[auto always never],
                'Set virtiofsd cache mode for the virtio-fs device (default: always)',
                &method(:fs_daemon_cache_mode=))

      parser.on('--virtio-vectors <N>', Integer,
                'Set MSI-X vectors on the virtio device under test.',
                'Supported by all virtio-pci devices.',
                'QEMU auto-assigns vectors; use this to override.',
                &method(:virtio_vectors=))

      parser.on('--virtio-queues <N>', Integer,
                'Set virtqueues on the virtio device under test.',
                'Supported devices: virtio-net-pci, virtio-scsi-pci, virtio-blk-pci.',
                &method(:virtio_queues=))

      parser.on('--pcie-spare-root-ports <N>', Integer,
                'Allocate N extra empty pcie-root-ports at boot for later hotplug (q35 only, default: 0)',
                'Max N depends on QEMU',
                &method(:pcie_spare_root_ports=))
      parser.on('--cpu-maxcpus <N>', Integer,
                'Set maxcpus for -smp (enables CPU hotplug when N > platform cpus)',
                'Cannot be combined with --extend-max-cpu',
                &method(:apply_cpu_maxcpus))
      parser.on('--extend-max-cpu <N>', Integer,
                'Add N CPU hotplug slots on top of the platform cpus (maxcpus = platform cpus + N)',
                'Use this instead of --cpu-maxcpus to stay platform independent.',
                'N must be >= 0; 0 is a no-op. Cannot be combined with --cpu-maxcpus',
                &method(:apply_extend_max_cpu))
      parser.on('--test-param KEY=VALUE', String,
                'Set a test parameter (can be repeated, available as @KEY@ in test JSON)') do |kv|
        key, value = kv.split('=', 2)
        raise AutoHCKError, "Invalid --test-param format: #{kv}" if key.to_s.empty? || value.nil?

        self.test_params = test_params.merge(key => value)
      end

      parser.on('--junit-env <ENV|PROPERTY=ENV>', String,
                'Copy an environment variable into JUnit properties (can be repeated).',
                'ENV records the variable under its own name; PROPERTY=ENV sets the property name.',
                'Defaults: fmf_node=TMT_TEST_NAME, tmt_job_id=TMT_JOB_ID,',
                'testing_farm_request_id=TESTING_FARM_REQUEST_ID. Unset variables are omitted.',
                &method(:apply_junit_env))
    end
    # rubocop:enable Metrics/AbcSize, Metrics/MethodLength
  end

  class CliInstallOptions < T::Struct
    extend T::Sig

    prop :platform, T.nilable(String)
    prop :force, T::Boolean, default: false
    prop :skip_client, T::Boolean, default: false
    prop :drivers, T::Array[String], default: []
    prop :driver_path, T.nilable(String)
    prop :debug, T::Boolean, default: false
    prop :no_reboot_after_bugcheck, T::Boolean, default: false

    def create_parser
      OptionParser.new do |parser|
        parser.banner = 'Usage: auto_hck.rb install [install options]'
        parser.separator ''
        define_options(parser)
        parser.on_tail('-h', '--help', 'Show this message') do
          puts parser
          exit
        end
      end
    end

    def define_options(parser)
      parser.on('--debug', TrueClass, 'Enable debug mode',
                &method(:debug=))

      parser.on('-p', '--platform <platform_name>', String,
                'Install VM for specified platform',
                &method(:platform=))

      parser.on('-f', '--force', TrueClass,
                'Install all VM, replace studio if exist',
                &method(:force=))

      parser.on('--skip_client', TrueClass,
                'Skip client images installation',
                &method(:skip_client=))

      parser.on('-d', '--drivers <drivers_list>', Array,
                'List of driver attach in install',
                &method(:drivers=))

      parser.on('--driver-path <driver_path>', String,
                'Path to the location of the driver wanted to be installed',
                &method(:driver_path=))

      parser.on('--no-reboot-after-bugcheck', TrueClass,
                'Keep system in crashed state after crash for debugging (disables automatic reboot)',
                &method(:no_reboot_after_bugcheck=))
    end
  end

  class CLI < T::Struct
    extend AutoHCK::Models::JsonHelper
    extend T::Sig

    prop :test, CliTestOptions, factory: -> { CliTestOptions.new }
    prop :common, CliCommonOptions, factory: -> { CliCommonOptions.new }
    prop :install, CliInstallOptions, factory: -> { CliInstallOptions.new }
    prop :mode, T.nilable(String), default: nil
    prop :command_line, T.nilable(String), default: nil

    sig { returns(T::Hash[String, OptionParser]) }
    def sub_parser
      @sub_parser ||= {
        'test' => test.create_parser('test'),
        'install' => install.create_parser,
        'functest' => test.create_parser('functest')
      }
    end

    sig { returns(OptionParser) }
    def parser
      @parser ||= common.create_parser(sub_parser)
    end

    sig { params(args: T::Array[String]).returns(T::Array[String]) }
    def parse(args)
      self.command_line = Shellwords.join([$PROGRAM_NAME, *args])
      left = parser.order(args)
      self.mode = left.shift
      if mode.nil?
        left
      else
        sub_parser[T.must(mode)]&.order!(left)
      end
    end
  end
end
