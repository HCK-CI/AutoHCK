# typed: true
# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # QemuMachine class
  # rubocop:disable Metrics/ClassLength
  class QemuMachine
    extend T::Sig
    extend AutoHCK::AutoloadExtension

    autoload_relative :NetworkManager, 'network_manager'
    autoload_relative :QMP, 'qmp'
    autoload_relative :StorageManager, 'storage_manager'
    autoload_relative :PciManager, 'pci_manager'

    # Runner is a class that represents a run.
    class Runner
      include Helper

      # machine soft abort trials before force abort
      SOFT_ABORT_RETRIES = 3
      # machine abort sleep for each trial
      ABORT_SLEEP = 30

      attr_reader :qmp

      def initialize(scope, logger, machine, run_name, run_opts)
        @logger = logger
        @machine = machine
        @run_name = run_name
        @run_opts = run_opts
        @keep_alive = run_opts[:keep_alive]
        @delete_snapshot = run_opts[:create_snapshot]
        @logger.info(@machine.dump_config)
        @qemu_thread = Thread.new do
          loop do
            run_vm
            break unless @keep_alive
          end
        end
        scope << self
      end

      def keep_snapshot
        @delete_snapshot = false
      end

      def try_with_qmp
        yield @qmp unless @qmp.nil?
      rescue IOError, QMPError
        # @qmp is closed.
      end

      def run_qemu(scope, pgroup:)
        @logger.info("Starting #{@run_name}")
        @qmp = QMP.new(scope, @run_name, @logger)
        qemu = @machine.run_qemu(scope, @qmp, pgroup:)
        @logger.info("#{@run_name} started with PID #{qemu.pid}")
        # Auto negotiate QMP to allow receiving events before any command is sent
        @qmp.negotiate
        qemu
      end

      def check_fails_too_quickly(status)
        if status&.zero?
          @first_fail_time = nil
          false
        elsif @first_fail_time.nil?
          @first_fail_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          false
        else
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - @first_fail_time <= 10
        end
      end

      def run_vm
        ResourceScope.open do |scope|
          pgroup = Pgroup.new(scope).pid
          begin
            @machine.run_pre_start_commands(pgroup:)

            qemu = run_qemu(scope, pgroup:)
            begin
              fails_quickly = check_fails_too_quickly(qemu.close.exitstatus)
              raise QemuRunError, 'QEMU fails repeated too quickly' if fails_quickly
            ensure
              if qemu.status.nil?
                Process.kill 'KILL', qemu.pid
                qemu.close
              end
            end
          ensure
            @machine.run_post_stop_commands(pgroup:)
          end
        end
      end

      def wait(...)
        @qemu_thread.join(...)
      end

      def alive?
        @qemu_thread.alive?
      end

      def soft_abort
        SOFT_ABORT_RETRIES.times do
          try_with_qmp(&:powerdown)

          return true unless @qemu_thread.join(ABORT_SLEEP).nil?

          @logger.debug("Powerdown was sent, but #{@run_name} is still alive :(")
        end
        false
      end

      def hard_abort
        try_with_qmp(&:quit)

        return true unless @qemu_thread.join(ABORT_SLEEP).nil?

        @logger.debug("Quit was sent, but #{@run_name} is still alive :(")
        false
      end

      def vm_abort
        @keep_alive = false

        return unless @qemu_thread.alive?

        return if soft_abort

        @logger.info("#{@run_name} soft abort failed, hard aborting...")

        return if hard_abort

        @logger.info("#{@run_name} hard abort failed, force aborting...")

        @qemu_thread.kill
        @qemu_thread.join
      end

      def close
        return if @run_opts[:dump_only]

        vm_abort
        @machine.delete_snapshot if @delete_snapshot
      end
    end

    include Helper

    attr_reader :config, :fw, :run_opts

    MONITOR_BASE_PORT = 10_000
    VNC_BASE_PORT = 5900
    MAX_RUN_ID = 999
    # https://learn.microsoft.com/en-us/windows-hardware/test/hlk/testref/test-server-configuration
    # 0 - Studio
    # 1 - Active Directory (SVVP-only but mandatory)
    # 2 - SUT / DUT
    # 3 - Master client / Support client for DUT
    # 4 - Stress Client 1
    # 5 - Stress Client 2
    # 6 - Stress Client 3
    # 7 - Stress Client 4
    # 8 - Stress Client 5
    # 9 - Stress Client 6
    # 10 - Stress Client 7 (LoadGen supports up to 64 SC machines, but 8 is usually sufficient, QE uses 4)
    MAX_CLIENT_ID = 10

    DEFAULT_RUN_OPTIONS = {
      keep_alive: false,
      first_time: false,
      create_snapshot: true,
      boot_from_snapshot: false,
      boot_from_tag: nil,
      attach_iso_list: [],
      temporary_devices: [],
      dump_only: false,
      secure: false
    }.freeze

    MACHINE_JSON = 'lib/setupmanagers/qemuhck/machine.json'
    FW_JSON = 'lib/setupmanagers/qemuhck/fw.json'
    DEVICES_JSON_DIR = 'lib/setupmanagers/qemuhck/devices'
    CONFIG_JSON = 'lib/setupmanagers/qemuhck/qemu_machine.json'
    STATES_JSON = 'lib/setupmanagers/qemuhck/states.json'

    def initialize(project, options)
      define_local_variables

      @project = project
      load_options(options)
      init_config
      init_ports

      @pcim = PciManager.new(@logger)
      @nm = NetworkManager.new(@id, @client_id, @machine, @options, @logger)
      @sm = StorageManager.new(@id, @client_id, @config, @options, @logger)

      @devices_list.flatten!
      @devices_list.compact!
      @device_infos = load_devices
      @base_device_infos = @device_infos.dup.freeze
    end

    def define_local_variables
      @post_start_commands = []
      @devices_list = []
      @device_commands = []
      @machine_options = %w[@machine_name@]
      @cpu_options = %w[@cpu@]
      @drive_cache_options = []
      @define_variables = {}
      @run_opts = {}
      @configured = false
      @spare_pcie_root_ports = []
      @effective_cpu_maxcpus = T.let(nil, T.nilable(Integer))
    end

    sig { returns(T::Array[Models::CommandInfo]) }
    def post_start_commands
      @post_start_commands.map { Models::CommandInfo.from_hash(_1) }
    end

    def load_options(options)
      @options = options

      @logger = @options['logger'] || MonoLogger.new($stderr)

      @id = format('%04d', @options['id'])
      @client_id = format('%02d', @options['client_id'])
      @run_name = "QemuMachine#{@id}_CL#{@client_id}"

      @devices_list << @options['devices_list']
      @workspace_path = @options['workspace_path']

      @devices_list.flatten!
      @devices_list.compact!
    end

    def init_ports
      port_offset = ((MAX_CLIENT_ID + 1) * (@options['id'] - 1)) + @options['client_id']
      @monitor_port = MONITOR_BASE_PORT + port_offset
      @vnc_id = 1 + port_offset
      @vnc_port = VNC_BASE_PORT + @vnc_id
    end

    def read_machine
      machines = Json.read_json(MACHINE_JSON, @logger)
      @logger.info("Loading machine: #{@machine_name}")
      res = machines[@machine_name]
      @logger.fatal("#{@machine_name} does not exist") unless res
      res || raise(InvalidConfigFile, "#{@machine_name} does not exist")
    end

    def load_fw
      fws = Json.read_json(FW_JSON, @logger)
      @logger.info("Loading FW: #{@fw_name}")
      @fw = fws[@fw_name]

      unless @fw
        @logger.fatal("#{@fw_name} does not exist")
        raise(InvalidConfigFile, "#{@fw_name} does not exist")
      end

      @machine_options << 'pflash0=pflash_code' if @fw['binary']

      return unless @fw['nvram']

      nvram = "#{@workspace_path}/#{@fw_name}_#{@id}_cl#{@client_id}.nvram"
      @logger.info("FW #{@fw_name} has NVRAM. Creating local copy #{@fw['nvram']} -> #{nvram}")
      FileUtils.cp(@fw['nvram'], nvram)
      @fw['nvram'] = nvram
      @machine_options << 'pflash1=pflash_vars'
    end

    # Use a compatible workspace NVRAM for the next VM start.
    def select_nvram(path)
      raise QemuRunError, 'Cannot select NVRAM while QEMU is running' if @runner&.alive?

      path = File.realpath(path)
      unless File.dirname(path) == File.realpath(@workspace_path) && File.writable?(path) &&
             File.size(path) == File.size(@fw.fetch('nvram'))
        raise InvalidConfigFile, "NVRAM must be a compatible writable file directly in the workspace: #{path}"
      end

      @logger.info("Selecting NVRAM for #{@run_name}: #{path}")
      @fw['nvram'] = path
    end

    def option_config(option)
      config_data = if @options.keys.include? option
                      @options[option]
                    else
                      @config['platforms_defaults'][option]
                    end

      # If config_data is not a hash, return it as is.
      # Otherwise, try to return the value for the architecture or the default one or the hash itself.
      # This allows using the hash itself as a default value or overriding the value for a specific architecture.
      return config_data unless config_data.is_a?(Hash)

      return config_data[@options['arch']] if config_data.key?(@options['arch'])
      return config_data['default'] if config_data.key?('default')

      config_data
    end

    def apply_state(name, state)
      state_value = option_config(name)
      @logger.debug("Processing state #{name}, value #{state_value}")

      state[state_value.to_s]&.each do |key, value|
        var = :"@#{key}"
        @logger.debug("State key variable #{var}")

        next unless defined? var

        case (var_value = instance_variable_get var)
        when Hash
          var_value.merge! value
        when Array
          var_value |= value
          instance_variable_set var, var_value
        else
          raise(QemuHCKError, "Variable #{var} has unsupported type")
        end
      end
    end

    def init_config
      @config = Json.read_json(CONFIG_JSON, @logger)

      @machine_name = option_config('machine_type')
      @fw_name = option_config('fw_type')
      @machine = read_machine
      load_fw

      @states_config = Json.read_json(STATES_JSON, @logger)
      @states_config.each { |name, state| apply_state name, state }
      apply_drive_aio_state
      validate_drive_aio_state
      apply_cpu_options_config
      resolve_cpu_maxcpus
      validate_cpu_maxcpus
      validate_vsm_state
      apply_vsm_state
    end

    def apply_drive_aio_state
      case option_config('drive_aio_state')
      when 'native' then @drive_cache_options << ',cache=none,aio=native'
      when 'threads' then @drive_cache_options << ',cache=none,aio=threads'
      end
    end

    # cache=unsafe has cache.direct=off, which conflicts with the cache=none (cache.direct=on)
    # forced by drive_aio_state above, so QEMU would fail to start with both applied at once.
    def validate_drive_aio_state
      return unless %w[native threads].include?(option_config('drive_aio_state'))
      return unless option_config('drive_unsafe_cache_state')

      raise QemuHCKError, "drive_aio_state=#{option_config('drive_aio_state')} is incompatible with " \
                          'drive_unsafe_cache_state=true (both set a conflicting cache= mode)'
    end

    def apply_cpu_options_config
      extra = option_config('cpu_options')
      return if extra.nil? || extra.empty?

      if extra.is_a?(Hash)
        raise(
          QemuHCKError,
          'cpu_options must resolve to a comma-separated String; ' \
          "hash configuration requires a matching arch key (#{@options['arch']}) or 'default'"
        )
      end

      extra.split(',').each { |opt| @cpu_options << opt unless opt.empty? }
    end

    # Effective -smp maxcpus: either the absolute --cpu-maxcpus value or the
    # platform cpu_count extended by the relative --extend-max-cpu value.
    # Computed once in init_config and used by every maxcpus consumer.
    sig { returns(T.nilable(Integer)) }
    attr_reader :effective_cpu_maxcpus

    def resolve_cpu_maxcpus
      maxcpus = option_config('cpu_maxcpus')
      extend_max_cpu = option_config('extend_max_cpu')
      @effective_cpu_maxcpus = maxcpus

      return if extend_max_cpu.nil?

      raise QemuHCKError, '--extend-max-cpu cannot be combined with --cpu-maxcpus' unless maxcpus.nil?
      raise QemuHCKError, '--extend-max-cpu must be a non-negative integer' if extend_max_cpu.negative?

      @effective_cpu_maxcpus = option_config('cpu_count').to_i + extend_max_cpu
    end

    def validate_cpu_maxcpus
      maxcpus = effective_cpu_maxcpus
      return unless maxcpus

      raise QemuHCKError, 'maxcpus must be a positive integer' unless maxcpus.positive?

      cpu_count = option_config('cpu_count')
      return unless cpu_count

      raise QemuHCKError, "maxcpus (#{maxcpus}) must be >= cpu_count (#{cpu_count})" if maxcpus < cpu_count
    end

    # This VSM configuration is supported only for 64-bit Windows guests.
    def validate_vsm_state
      return unless option_config('vsm_state')
      return unless option_config('arch') == 'x86'

      raise QemuHCKError, 'vsm_state is not supported for x86 (32-bit) guests'
    end

    # The IOMMU device already enables SMM, so do not add it twice.
    def apply_vsm_state
      return unless option_config('vsm_state')

      @machine_options |= ['smm=on'] unless option_config('viommu_state')
    end

    def config_replacement_map
      {
        '@qemu_bin@' => @config['qemu_bin'],
        '@qemu_img_bin@' => @config['qemu_img_bin'],
        '@ivshmem_server_bin@' => @config['ivshmem_server_bin'],
        '@fs_daemon_bin@' => @config['fs_daemon_bin'],
        '@fs_daemon_share_path@' => @config['fs_daemon_share_path'],
        '@swtpm_setup_bin@' => @config['swtpm_setup_bin'],
        '@swtpm_bin@' => @config['swtpm_bin'],
        '@images_path@' => @config['images_path'],
        '@fs_test_image@' => @config['fs_test_image']
      }
    end

    def machine_replacement_map
      {
        '@bus_name@' => @machine['bus_name'],
        '@ctrl_bus_name@' => @machine['ctrl_dev_bus_name'],
        '@disable_s3_param@' => @machine['disable_s3_param'],
        '@disable_s4_param@' => @machine['disable_s4_param'],
        '@machine_name@' => @machine_name
      }
    end

    def replacement_map
      ReplacementMap.new(@project.project_replacement_map, config_replacement_map, machine_replacement_map, {
                           '@client_id@' => @client_id,
                           '@test_netdev_id@' => @nm.test_device_ifname,
                           '@storage_dev_id@' => format('%02d', @sm.dev_id)
                         }, device_define_variables,
                         spare_pcie_root_port_replacement_map)
    end

    # Exposes each spare pcie-root-port's bus id (e.g. @spare_pcie_root_port_0@ => "root5.0")
    # so test steps (e.g. qmp_command device_add) can hotplug onto it.
    def spare_pcie_root_port_replacement_map
      @spare_pcie_root_ports.each_with_index.to_h do |bus_name, i|
        ["@spare_pcie_root_port_#{i}@", "#{bus_name}.0"]
      end
    end

    def memory_replacement_map
      memory_gb = option_config('memory_gb')

      pluggable_memory_gb = @device_infos.sum(&:pluggable_memory_gb)

      {
        '@memory@' => "#{memory_gb}G",
        '@pluggable_memory@' => "#{pluggable_memory_gb}G",
        '@max_memory@' => "#{memory_gb + pluggable_memory_gb}G"
      }
    end

    def options_replacement_map
      {
        '@machine_options@' => (@machine_options + device_machine_options).join(','),
        '@device_options@' => '',
        '@iommu_device_param@' => device_iommu_device_param.join,
        '@cpu_options@' => @cpu_options.join(','),
        '@drive_cache_options@' => @drive_cache_options.join
      }
    end

    # Formats CLI --device-option values for @device_options@ in device JSON.
    # Always includes a leading comma when options are present (QEMU property style).
    sig { params(device_name: String).returns(T::Hash[String, String]) }
    def device_options_replacement_map(device_name)
      options = @options['device_options']
      raw = options.is_a?(Hash) ? options[device_name].to_s : ''
      raw = raw.delete_prefix(',')
      { '@device_options@' => raw.empty? ? '' : ",#{raw}" }
    end

    sig { params(device_info: Models::QemuHCKDevice).returns(ReplacementMap) }
    def device_command_replacement_map(device_info)
      full_replacement_map.merge(device_options_replacement_map(device_info.name))
    end

    DISCARD_GRANULARITY_FORMAT = /\A(\d+)([KMG])?\z/i
    DISCARD_GRANULARITY_UNITS = { 'K' => 1024, 'M' => 1024**2, 'G' => 1024**3 }.freeze

    # Sets discard=unmap on drive backends that include @drive_discard_param@
    # (currently virtio-blk-pci and virtio-scsi-pci) when --discard-unmap is active.
    # Implied automatically by --discard-granularity via the CLI setter.
    def drive_discard_replacement_map
      unmap = option_config('discard_unmap')
      { '@drive_discard_param@' => (unmap ? ',discard=unmap' : '') }
    end

    # Sets discard_granularity (in bytes) on the virtio-blk-pci device when
    # --discard-granularity is given.
    def discard_granularity_replacement_map
      value = option_config('discard_granularity')
      return { '@blk_discard_granularity_param@' => '' } if value.nil?

      match = DISCARD_GRANULARITY_FORMAT.match(value.to_s)
      unless match
        raise QemuHCKError, "discard_granularity value '#{value}' is invalid; " \
                            'expected a size such as 4096, 4K, 256K, or 32M'
      end

      bytes = match[1].to_i * DISCARD_GRANULARITY_UNITS.fetch(match[2]&.upcase, 1)

      { '@blk_discard_granularity_param@' => ",discard_granularity=#{bytes}" }
    end

    FS_DAEMON_CACHE_MODES = %w[auto always never].freeze

    # virtiofsd cache mode for the virtio-fs device; defaults to 'always'
    def fs_daemon_cache_mode_replacement_map
      mode = option_config('fs_daemon_cache_mode')
      mode = 'always' unless FS_DAEMON_CACHE_MODES.include?(mode)

      { '@fs_daemon_cache_mode@' => mode }
    end

    # Builds MQ/vectors placeholders from --virtio-queues / --virtio-vectors.
    #
    # @virtio_vectors_param@        : ,vectors=N  — all virtio-pci devices;
    #                                 QEMU auto-assigns vectors when omitted
    # @virtio_net_queues_param@     : ,mq=on        (virtio-net-pci, when queues > 1)
    # @virtio_scsi_queues_param@    : ,num_queues=N  (virtio-scsi-pci)
    # @virtio_blk_queues_param@     : ,num-queues=N  (virtio-blk-pci)
    # @netdev_mq_param@             : ,queues=N      (on -netdev tap, when queues > 1)
    def virtio_extra_param_replacement_map
      queues  = option_config('virtio_queues')
      vectors = option_config('virtio_vectors')

      raise QemuHCKError, '--virtio-vectors must be >= 0' if vectors&.negative?

      {
        '@virtio_vectors_param@' => vectors ? ",vectors=#{vectors}" : '',
        '@virtio_net_queues_param@' => net_mq_queues_param(queues),
        '@virtio_scsi_queues_param@' => queues ? ",num_queues=#{queues}" : '',
        '@virtio_blk_queues_param@' => queues ? ",num-queues=#{queues}" : '',
        '@netdev_mq_param@' => netdev_mq_queues_param(queues)
      }
    end

    def net_mq_queues_param(queues)
      queues && queues > 1 ? ',mq=on' : ''
    end

    def netdev_mq_queues_param(queues)
      queues && queues > 1 ? ",queues=#{queues}" : ''
    end

    def numa_replacement_map
      return {} unless option_config('numa_state')

      cpu_count = option_config('cpu_count').to_i
      raise "NUMA topology requires at least 2 vCPUs (got #{cpu_count})" if cpu_count < 2

      memory_gb = option_config('memory_gb')
      raise "NUMA topology requires at least 2 GB memory (got #{memory_gb})" if memory_gb < 2

      total_cpus = effective_cpu_maxcpus || cpu_count
      half_total = total_cpus / 2
      half_mem = memory_gb / 2

      # Every CPU slot through maxcpus-1 must belong to a NUMA node;
      # QEMU's cpus= accepts only a single contiguous range, so split
      # all slots (boot + hotplug) evenly across the two nodes.
      {
        '@numa_node0_memory@' => "#{half_mem}G",
        '@numa_node1_memory@' => "#{memory_gb - half_mem}G",
        '@numa_node0_max_cpu@' => (half_total - 1).to_s,
        '@numa_node1_min_cpu@' => half_total.to_s,
        '@numa_node1_max_cpu@' => (total_cpus - 1).to_s
      }
    end

    sig { returns(T::Array[String]) }
    def device_config_commands
      @device_infos.map(&:config_commands).flatten.compact
    end

    sig { returns(T::Array[String]) }
    def device_pre_start_commands
      @device_infos.map(&:pre_start_commands).flatten.compact
    end

    sig { returns(T::Array[String]) }
    def device_post_stop_commands
      @device_infos.map(&:post_stop_commands).flatten.compact
    end

    sig { returns(T::Hash[String, String]) }
    def device_define_variables
      @device_infos.map(&:define_variables).reduce({}, :merge)
    end

    sig { returns(T::Array[String]) }
    def device_machine_options
      @device_infos.map(&:machine_options).flatten.compact
    end

    sig { returns(T::Array[String]) }
    def device_iommu_device_param
      @device_infos.filter_map(&:iommu_device_param)
    end

    def full_replacement_map
      @project.project_replacement_map.merge({
                                               '@client_id@' => @client_id,
                                               '@cpu@' => option_config('cpu'),
                                               '@cpu_options@' => option_config('cpu_options'),
                                               '@cpu_count@' => option_config('cpu_count'),
                                               '@cpu_maxcpus@' => effective_cpu_maxcpus&.to_s,
                                               '@vnc_id@' => @vnc_id,
                                               '@vnc_port@' => @vnc_port,
                                               '@qemu_monitor_port@' => @monitor_port
                                             }, config_replacement_map,
                                             machine_replacement_map,
                                             memory_replacement_map,
                                             options_replacement_map,
                                             drive_discard_replacement_map,
                                             discard_granularity_replacement_map,
                                             fs_daemon_cache_mode_replacement_map,
                                             virtio_extra_param_replacement_map,
                                             device_define_variables,
                                             numa_replacement_map,
                                             @define_variables)
    end

    def read_dynamic_device(device)
      begin
        device_path = Pathname.new(DEVICES_JSON_DIR).join("#{device}.rb").realpath
      rescue Errno::ENOENT
        return nil
      end

      require device_path.to_s

      raise InvalidConfigFile, "#{device} does not exist" unless QemuHCK::Devices.respond_to?(device)

      QemuHCK::Devices.public_send(device, @logger)
    end

    sig { params(device: String).returns(Models::QemuHCKDevice) }
    def read_device(device)
      @logger.info("Loading device: #{device}")

      dynamic_device = read_dynamic_device(device)
      return dynamic_device if dynamic_device

      Models::QemuHCKDevice.from_json_file("#{DEVICES_JSON_DIR}/#{device}.json", @logger)
    end

    def normalize_lists
      [@device_commands, @machine_options,
       @cpu_options, @drive_cache_options].each do |arr|
        arr.flatten!
        arr.compact!
      end
    end

    sig { params(device_info: Models::QemuHCKDevice, bus_name: T.nilable(String)).returns(String) }
    def regular_device_command(device_info, bus_name = nil)
      replacement_map = device_command_replacement_map(device_info)
      replacement_map = replacement_map.merge({ '@bus_name@' => bus_name }) unless bus_name.nil?

      dirty_cmd = device_info.command_line.join(' ')
      replacement_map.create_cmd(dirty_cmd)
    end

    sig { params(device_info: Models::QemuHCKDevice, bus_name: T.nilable(String)).returns(String) }
    def generate_device_bus(device_info, bus_name)
      if device_info.need_pci_bus
        pci_dev, bus_name = @pcim.create_pci_root_port
        @device_commands << pci_dev
      end

      bus_name
    end

    sig { params(device_info: Models::QemuHCKDevice).void }
    def process_device_command(device_info)
      bus_name = generate_device_bus(device_info, @machine['bus_name'])
      replacement_map = device_command_replacement_map(device_info)

      dev = case device_info.type
            when 'network'
              @nm.test_device_command(device_info, bus_name, replacement_map)
            when 'storage'
              @sm.test_device_command(device_info, bus_name, replacement_map)
            else
              regular_device_command(device_info, bus_name)
            end

      @logger.debug("Device command: #{dev}")
      @device_commands << dev
    end

    def process_optional_hck_network
      path = @options['share_on_host_path'] || @config['share_on_host_path']
      return unless path

      device_info = read_device(@config['transfer_net_device'])
      bus_name = generate_device_bus(device_info, @machine['bus_name'])

      # Transfer device is internal one,
      # so we don't need to apply device command replacement map
      dev = @nm.transfer_device_command(device_info,
                                        @config['share_on_host_net'],
                                        path,
                                        bus_name,
                                        full_replacement_map)
      @device_commands << dev
    end

    sig { params(device_infos: T::Array[Models::QemuHCKDevice]).void }
    def add_missing_default_devices(device_infos)
      unless device_infos.any? { |d| d.type == 'vga' }
        vga_info = read_device(@config['platforms_defaults']['vga_device'])
        device_infos << vga_info
      end

      return if device_infos.any? { |d| d.type == 'mouse' }

      tablet_info = read_device(@config['platforms_defaults']['tablet_device'])
      device_infos << tablet_info
    end

    def process_generic_hck_network(device_key, network_command)
      @logger.debug("Processing generic HCK network command for #{device_key}")
      device_info = read_device(option_config(device_key))
      bus_name = generate_device_bus(device_info, @machine['bus_name'])

      dev = @nm.public_send(network_command, device_info, bus_name,
                            device_command_replacement_map(device_info))
      @device_commands << dev
    end

    def process_hck_network_command
      device_info = read_device(option_config('ctrl_net_device'))
      # Control device is internal one,
      # so we don't need to apply device command replacement map
      dev = @nm.control_device_command(device_info, full_replacement_map)
      @device_commands << dev

      process_generic_hck_network('debug_net_device', :debug_device_command) if option_config('attach_debug_net')

      process_optional_hck_network

      return unless @options['client_id'].zero? || option_config('client_world_net')

      process_generic_hck_network('world_net_device', :world_device_command)
    end

    def process_storage_command
      device_info = read_device(option_config('boot_device'))
      bus_name = generate_device_bus(device_info, @machine['bus_name'])

      dev, @image_path = @sm.boot_device_command(device_info, @run_opts, bus_name,
                                                 device_command_replacement_map(device_info))
      @device_commands << dev

      devs = @sm.iso_commands(@run_opts, full_replacement_map)
      @device_commands << devs
    end

    sig { returns(T::Array[Models::QemuHCKDevice]) }
    def load_devices
      device_infos = @devices_list.map { |device| read_device(device) }

      add_missing_default_devices(device_infos)

      device_infos
    end

    def temporary_device_names
      @run_opts.fetch(:temporary_devices, []).uniq - @devices_list
    end

    # Keep additional test devices limited to the current VM run.
    def load_run_devices
      @device_infos = @base_device_infos + temporary_device_names.map { |device| read_device(device) }
    end

    def process_device_commands
      @device_commands = []
      @pcim.reset

      process_hck_network_command
      process_storage_command

      @device_infos.each do |device_info|
        @logger.debug("Processing device: #{device_info.name}")
        process_device_command(device_info)
      end

      allocate_spare_pcie_root_ports
    end

    sig { returns(Integer) }
    def pcie_spare_root_port_count
      count = (option_config('pcie_spare_root_ports') || 0).to_i
      return count if count.zero?

      if @machine['pcie_root_port'].nil?
        raise QemuHCKError, "pcie_spare_root_ports requires a PCIe-capable machine type (got '#{@machine_name}')"
      end

      count
    end

    # Creates empty pcie-root-ports with no device attached, so a later QMP
    # device_add can hotplug onto a real bus instead of pcie.0 directly.
    sig { void }
    def allocate_spare_pcie_root_ports
      @spare_pcie_root_ports = Array.new(pcie_spare_root_port_count) do
        cmd, bus_name = @pcim.create_pci_root_port
        @device_commands << cmd
        bus_name
      end
    end

    def smp_option
      maxcpus = effective_cpu_maxcpus
      if maxcpus && maxcpus > option_config('cpu_count').to_i
        '-smp @cpu_count@,maxcpus=@cpu_maxcpus@,sockets=@cpu_maxcpus@,cores=1,threads=1'
      else
        '-smp @cpu_count@,cores=@cpu_count@'
      end
    end

    # With some Windows versions, we have a problem with the boot order.
    # Add boot menu timeout (splash-time) to allow us to manually workaround
    # this behavior.
    # Known affected versions: Win2022 (on PC) and Win11_24H2 (on Q35)
    def base_cmd
      [
        '@qemu_bin@ -enable-kvm -machine @machine_options@ ',
        "-m @memory@,maxmem=@max_memory@@memory_slots@ #{smp_option} ",
        '-cpu @cpu_options@ -boot menu=on,splash-time=10000 ',
        '-nodefaults -no-user-config -usb -vnc :@vnc_id@ ',
        '-global kvm-pit.lost_tick_policy=discard -rtc base=localtime,clock=host,driftfix=slew ',
        '-global @disable_s3_param@=@disable_s3_value@ -global @disable_s4_param@=@disable_s4_value@ ',
        '-monitor telnet::@qemu_monitor_port@,server,nowait -monitor vc'
      ]
    end

    def fw_cmd
      cmd = []

      if @fw['binary']
        file = @fw['binary'][@run_opts[:secure] ? 'secure' : 'insecure']
        cmd << "-blockdev node-name=pflash_code,driver=file,filename=#{file},read-only=on"
      end

      if @fw['nvram']
        cmd << "-blockdev node-name=pflash_vars,driver=file,filename=#{@fw['nvram']}"
        cmd << '-global driver=cfi.pflash01,property=secure,value=on'
      end

      cmd
    end

    def qemu_cmd
      [
        full_replacement_map.create_cmd([
          *base_cmd,
          *fw_cmd,
          @machine['machine_uuid'],
          @machine['pcie_root_port'],
          "-name #{@run_name}"
        ].compact.join(' ')),
        *@device_commands
      ].join(" \\\n")
    end

    def find_world_ip
      @nm.find_world_ip option_config('world_net_device'), full_replacement_map
    end

    def format_dump_config_line(name, value)
      "   #{name} ".ljust(34, '.') + " #{value}"
    end

    def dump_base_config
      [
        format_dump_config_line('Setup ID', '@run_id@'),
        format_dump_config_line('Machine type', '@machine_name@'),
        format_dump_config_line('QEMU binary', '@qemu_bin@'),
        format_dump_config_line('FW type', @fw_name),
        format_dump_config_line('Test devices', (@devices_list + temporary_device_names).join(', ')),
        format_dump_config_line('VM ID', '@client_id@'),
        format_dump_config_line('VM image', @image_path),
        format_dump_config_line('VM VCPU', '@cpu@'),
        format_dump_config_line('VM VCPUs', '@cpu_count@'),
        format_dump_config_line('VM Memory', '@memory@'),
        format_dump_config_line('VM pluggable memory', '@pluggable_memory@'),
        format_dump_config_line('VM display port', 'Vnc @vnc_id@/@vnc_port@'),
        format_dump_config_line('VM monitor port', 'Telnet @qemu_monitor_port@')
      ]
    end

    def state_name_for_dump(name)
      name.tr('_', ' ').capitalize
    end

    def dump_state_config
      @states_config.map { |name, _| format_dump_config_line(state_name_for_dump(name), option_config(name)) }
    end

    def dump_config
      config = [
        'Setup configuration:'
      ].concat(dump_base_config).concat(dump_state_config)
      #  Test suite type............ ${TEST_DEV_TYPE}
      #  Test device extra config... ${EXTRA_PARAMS}
      #  Graphics................... ${VIDEO_TYPE}
      #  Test network backend....... ${TEST_NET_TYPE}
      #  SMB share on host.......... ${SHARE_ON_HOST}
      #  Client world access........ ${CLIENT_WORLD_ACCESS_NOTIFY}
      #  World network device....... ${WORLD_NET_DEVICE}
      #  Control network device..... ${CTRL_NET_DEVICE}
      #  Snapshot mode.............. ${SNAPSHOT}
      full_replacement_map.replace(config.join("\n"))
    end

    def create_run_script(file_name, file_content)
      File.write(file_name, file_content)
      FileUtils.chmod(0o755, file_name)
    end

    def save_run_script(file_name, file_content)
      file_path = Pathname.new(@workspace_path).join(file_name)
      create_run_script(file_path, file_content)
    end

    def run_config_commands
      device_config_commands.each do |dirty_cmd|
        cmd = full_replacement_map.create_cmd(dirty_cmd)
        run_cmd(cmd)
      end
    end

    def run_pre_start_commands(pgroup:)
      Timeout.timeout(60) do
        device_pre_start_commands.each do |dirty_cmd|
          cmd = full_replacement_map.create_cmd(dirty_cmd)
          run_cmd(cmd, chdir: @workspace_path, pgroup:)
        end
      end
    end

    def run_post_stop_commands(pgroup:)
      Timeout.timeout(60) do
        device_post_stop_commands.each do |dirty_cmd|
          cmd = full_replacement_map.create_cmd(dirty_cmd)
          run_cmd(cmd, chdir: @workspace_path, exception: false, pgroup:)
        end
      end
    end

    def run_qemu(scope, qmp, pgroup:)
      cmd = qemu_cmd
      cmd += " -chardev socket,id=qmp,fd=#{qmp.socket.fileno},server=off -mon chardev=qmp,mode=control"
      CmdRun.new(scope, @logger, cmd,
                 chdir: @workspace_path, exception: false, pgroup:,
                 qmp.socket.fileno => qmp.socket.fileno)
    end

    def check_image_exist
      @sm.check_image_exist
    end

    def create_image
      @sm.create_boot_image
    end

    def save_image_metadata(metadata)
      @sm.save_image_metadata(metadata)
    end

    def delete_snapshot
      @sm.delete_boot_snapshot
    end

    def snapshot_path(tag)
      @sm.tag_snapshot_path(tag)
    end

    # Renames the current boot overlay to a named tag. The VM must already
    # be stopped.
    def save_snapshot(tag)
      @sm.save_boot_snapshot_as_tag(tag)
    end

    def validate_run_opts(run_opts)
      extra_keys = (run_opts.keys - DEFAULT_RUN_OPTIONS.keys)
      raise(MachineRunError, "Undefined run options: #{extra_keys.join(', ')}.") unless extra_keys.empty?

      DEFAULT_RUN_OPTIONS.merge(run_opts)
    end

    def merge_commands_array(arr)
      arr.reduce('') do |sum, dirty_cmd|
        "#{sum}#{full_replacement_map.create_cmd(dirty_cmd)}\n"
      end
    end

    def dump_commands
      @logger.info(dump_config)

      file_name = "#{@workspace_path}/#{@run_name}_manual.yaml"
      content = YAML.dump(
        'cmd' => <<~BASH,
          # QEMU pre start commands
          #{merge_commands_array(device_pre_start_commands)}

          # QEMU command line
          #{qemu_cmd}

          # QEMU post stop commands
          #{merge_commands_array(device_post_stop_commands)}
        BASH
        'ports' => [@monitor_port, @vnc_port]
      )

      create_run_script file_name, <<~YAML
        #!#{File.absolute_path('bin/run_dump')}
        #{content}
      YAML

      return if device_config_commands.empty?

      file_name = "#{@workspace_path}/#{@run_name}_config.sh"
      content = [
        "#!/usr/bin/env bash\n",

        "\n\n# QEMU config commands\n",
        merge_commands_array(device_config_commands)
      ]

      create_run_script(file_name, content.join)
    end

    def prepare_run(run_opts)
      raise QemuRunError, 'Cannot start QEMU while it is already running' if @runner&.alive?

      @run_opts = validate_run_opts(run_opts.to_h)
      @keep_alive = @run_opts[:keep_alive]

      load_run_devices
      process_device_commands
      normalize_lists
    end

    def run(scope, run_opts = nil)
      prepare_run(run_opts)
      if @run_opts[:dump_only]
        dump_commands
      else
        unless @configured || @run_opts[:boot_from_snapshot]
          run_config_commands
          @configured = true
        end

        scope.transaction do |tmp_scope|
          hostfwd = QemuHCK::Ns::Hostfwd.new(@logger, @workspace_path, [@monitor_port, @vnc_port])
          tmp_scope << hostfwd
          @runner = Runner.new(tmp_scope, @logger, self, @run_name, @run_opts)
        end
      end
    end
  end
  # rubocop:enable Metrics/ClassLength
end
