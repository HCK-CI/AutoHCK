# typed: true
# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # QemuHCK class
  class QemuHCK
    extend T::Sig
    extend AutoloadExtension

    autoload_relative :Ns, 'ns'
    autoload_relative :DomainController, 'domain_controller'

    include Helper

    attr_reader :kit, :project

    QEMUHCK_INFO_LOG_FILE = 'qemuhck.txt'
    OPT_NAMES = %w[viommu_state s3_state s4_state enlightenments_state vhost_state machine_type fw_type cpu
                   ctrl_net_device vbs_state tpm_state numa_state pcie_spare_root_ports
                   vsm_state attach_debug_net].freeze

    def initialize(project)
      @platform = T.let(project.engine_platform, Models::HLKPlatform)
      initialize_project project

      @clients_vm = {}
      @clients_vm_runners = {}
      @package_manager = PackageManager.new(@logger)
      initialize_studio_vm
      initialize_clients_vm
      create_qemuhck_log_file
    end

    def initialize_devices
      @devices = @drivers&.map(&:device)
      @devices ||= []

      @devices.concat(@platform.attach_devices)
      @devices.concat(@project.options.common.attach_devices)
    end

    def initialize_project(project)
      @project = project

      @id = project.id
      @workspace_path = project.workspace_path
      @logger = project.logger

      @drivers = project.engine.drivers
      initialize_devices

      @kit = @platform.kit
    end

    def studio_vm_options
      {
        'id' => @id.to_i,
        'client_id' => 0,
        'workspace_path' => @workspace_path,
        'image_name' => @platform.st_image,
        'logger' => @logger,
        'iso_path' => @project.config['iso_path'],
        'share_on_host_path' => @project.options.common.share_on_host_path,
        'attach_debug_net' => @project.options.common.attach_debug_net
      }.merge(platform_options)
    end

    def initialize_studio_vm
      @studio_vm = QemuMachine.new(@project, studio_vm_options)
    end

    def drivers_options
      options = {}
      @drivers&.each do |driver|
        OPT_NAMES.each do |name|
          # We should check that driver has the requested option.
          # OPT_NAMES contains options from driver, platform, etc.
          # So, it is normal that drivers do not have all the options.
          options[name] = driver.send(name) if driver.respond_to?(name) && !driver.send(name).nil?
        end
      end
      options
    end

    def platform_options
      options = {}
      OPT_NAMES.each do |name|
        options[name] = @platform.send(name) if @platform.respond_to?(name) && !@platform.send(name).nil?
      end
      options
    end

    def platform_client_options
      options = platform_options
      clients_options = @platform.clients_options
      OPT_NAMES.each do |name|
        if clients_options.respond_to?(name) && !clients_options.send(name).nil?
          options[name] =
            clients_options.send(name)
        end
      end
      options
    end

    # There is no way to reduce the length of this method
    # without just creating a new method for each option
    # that makes the code more complex and less readable
    # These are just the options that are used for all clients
    # and should be kept together for readability
    # rubocop:disable Metrics/AbcSize,Metrics/MethodLength
    def client_vm_common_options(client_info)
      common = @project.options.common
      test_opt = @project.options.test
      role_devices = @platform.clients_options.attach_devices_by_role&.fetch(client_info.role.to_s, []) || []
      {
        'id' => @id.to_i,
        'workspace_path' => @workspace_path,
        'devices_list' => @devices + role_devices,
        'logger' => @logger,
        'iso_path' => @project.config['iso_path'],
        'client_world_net' => common.client_world_net,
        'attach_debug_net' => common.attach_debug_net ? true : nil,
        'share_on_host_path' => common.share_on_host_path,
        'boot_device' => test_opt.boot_device,
        'fs_test_image_format' => test_opt.fs_test_image_format,
        'net_test_speed' => test_opt.net_test_speed,
        'drive_aio_state' => test_opt.drive_aio_state,
        'discard_unmap' => test_opt.discard_unmap,
        'discard_granularity' => test_opt.discard_granularity,
        'fs_daemon_cache_mode' => test_opt.fs_daemon_cache_mode,
        'virtio_vectors' => test_opt.virtio_vectors,
        'virtio_queues' => test_opt.virtio_queues,
        'pcie_spare_root_ports' => test_opt.pcie_spare_root_ports,
        'cpu_maxcpus' => test_opt.cpu_maxcpus,
        'extend_max_cpu' => test_opt.extend_max_cpu,
        # Do not override the platform's vbs_state when the CLI flag is absent.
        'vbs_state' => test_opt.enable_vbs ? true : nil,
        'ctrl_net_device' => common.client_ctrl_net_dev,
        'world_net_device' => common.client_world_net_dev,
        'device_options' => common.device_options
      }.compact
    end
    # rubocop:enable Metrics/AbcSize,Metrics/MethodLength

    sig { params(client_info: Models::HLKClient, index: Integer).returns(T::Hash[String, T.untyped]) }
    def client_vm_options(client_info, index)
      options = drivers_options.merge(platform_client_options)
      options.merge({
        'client_id' => index + 1,
        'image_name' => client_info.image,
        'cpu_count' => client_info.cpus,
        'memory_gb' => client_info.memory_gb,
        'arch' => client_info.arch || @platform.client_arch || Project::DEFAULT_ARCH
      }.merge(client_vm_common_options(client_info)))
    end

    def initialize_clients_vm
      @platform.clients.each_with_index do |(_k, v), i|
        vm_options = client_vm_options(v, i)
        @logger.debug("Creating client VM #{v.name} with options: #{vm_options}")
        @clients_vm[v.name] = QemuMachine.new(@project, vm_options)
      end
    end

    def create_qemuhck_log_file
      qemuhck_log = "#{@workspace_path}/#{QEMUHCK_INFO_LOG_FILE}"
      File.write(qemuhck_log, collect_environment_info)
      @project.result_uploader.upload_file(qemuhck_log, QEMUHCK_INFO_LOG_FILE)
    end

    def collect_environment_info
      logs = String.new
      append_host_info(logs)
      append_vms_info(logs)
      logs.freeze
    end

    def hypervisor_info
      T.must(`#{@studio_vm.config['qemu_bin']} --version`.lines.first).strip
    end

    def hypervisor_package_info
      binary_path = @studio_vm.config['qemu_bin']
      @package_manager.query_package(binary_path) || "Unknown package for #{binary_path}"
    end

    sig { returns(T::Hash[Symbol, String]) }
    def swtpm_package_info
      binary_path = `which #{@studio_vm.config['swtpm_bin']} 2>/dev/null`.strip
      swtpm = if binary_path.empty?
                'swtpm binary not found'
              else
                @package_manager.query_package(binary_path) || "Unknown package for #{binary_path}"
              end

      { name: 'swtpm package', value: swtpm }
    end

    sig { params(fw_binaries: T::Hash[String, String]).returns(T::Hash[Symbol, String]) }
    def ovmf_package_info(fw_binaries)
      binary_path = fw_binaries.values.first
      {
        name: 'OVMF package',
        value: @package_manager.query_package(binary_path) || "Unknown package for #{binary_path}"
      }
    end

    sig { returns(T::Array[T::Hash[Symbol, String]]) }
    def hypervisor_dependencies_package_info
      data = T.let([], T::Array[T::Hash[Symbol, String]])
      data << swtpm_package_info

      fw_binaries = @studio_vm.fw['binary']
      data << ovmf_package_info(fw_binaries) if fw_binaries&.any?

      data
    end

    def host_info
      `uname -a`.strip
    end

    def append_host_info(logs)
      logs << <<~HOST_INFO
        System information: #{host_info}
        QEMU version: #{hypervisor_info}
        QEMU package: #{hypervisor_package_info}
      HOST_INFO

      hypervisor_dependencies_package_info.each do |info|
        logs << "#{info[:name]}: #{info[:value]}\n"
      end
      logs << "\n"
    end

    def append_vms_info(logs)
      logs << <<~STUDIO_INFO
        Studio Properties:
          #{@studio_vm.dump_config}
      STUDIO_INFO
      @platform.clients.each_with_index do |(_k, v), i|
        logs << <<~CLIENT_INFO
          Client #{i + 1} Properties:
            #{@clients_vm[v.name].dump_config}
        CLIENT_INFO
      end
    end

    def client_post_start_commands
      @clients_vm.each_value.first.post_start_commands
    end

    def check_studio_image_exist
      @studio_vm.check_image_exist
    end

    def create_studio_image
      @studio_vm.create_image
    end

    def images_path
      Pathname.new(@studio_vm.config.fetch('images_path')).expand_path
    end

    def domain_controller_id
      machine_id = @platform.clients.size + 1
      if machine_id > QemuMachine::MAX_CLIENT_ID
        raise InvalidConfigFile, 'No free QEMU machine ID for the domain controller'
      end

      machine_id
    end

    def dc_install_machine(image)
      QemuMachine.new(@project, domain_controller_vm_options(image))
    end

    def domain_controller_vm_options(image)
      studio_vm_options.merge(
        'client_id' => domain_controller_id, 'image_name' => image.to_s,
        'arch' => @platform.client_arch || Project::DEFAULT_ARCH,
        'attach_debug_net' => false, 'share_on_host_path' => false,
        'client_world_net' => false, 'tpm_state' => false
      )
    end

    def domain_controller_ip
      "192.168.100.#{domain_controller_id + 1}"
    end

    def dc_image_directory
      images_path.join("#{@platform.name}-dc")
    end

    def dc_image_stem
      "#{@platform.kit}-DC-#{@platform.client_iso}".tr('/', '-')
    end

    def run_domain_controller(scope)
      DomainController.new(self, T.must(@platform.domain_controller)).start(scope)
    end

    def save_studio_image_metadata(metadata)
      @studio_vm.save_image_metadata(metadata)
    end

    def check_client_image_exist(name)
      @clients_vm[name].check_image_exist
    end

    def create_client_image(name)
      @clients_vm[name].create_image
    end

    def save_client_image_metadata(name, metadata)
      @clients_vm[name].save_image_metadata(metadata)
    end

    def studio_option_config(option)
      @studio_vm.option_config(option)
    end

    def client_option_config(name, option)
      @clients_vm[name].option_config(option)
    end

    def run_studio(scope, run_opts = nil)
      @studio_vm.run(scope, run_opts)
    end

    def run_hypervisor_client_command(name, cmd, arguments = nil)
      @clients_vm_runners[name].qmp.run_cmd(cmd, arguments)
    end

    def wait_for_hypervisor_client_event(name, events, timeout: 60)
      @clients_vm_runners[name].qmp.wait_for('event', events, timeout)
    end

    def run_client(scope, name, run_opts = nil)
      @clients_vm_runners[name] = @clients_vm[name].run(scope, client_run_opts(run_opts))
    end

    # Stops the client's VM (if running) and boots a new one with run_opts.
    def power_cycle_client(scope, name, run_opts = nil)
      stop_client(name)
      @clients_vm_runners[name] = @clients_vm[name].run(scope, client_run_opts(run_opts))
    end

    def client_run_opts(run_opts)
      options = run_opts.to_h.dup
      secure_boot = @platform.clients_options.secure_boot
      options[:secure] = secure_boot unless secure_boot.nil? || options.key?(:secure)
      options
    end

    # Stops the client's VM without deleting its disk, so the disk can
    # still be read or saved as a snapshot afterwards.
    def stop_client(name)
      @clients_vm_runners[name]&.vm_abort
    end

    def client_save_snapshot(name, tag)
      @clients_vm[name].save_snapshot(tag)
    end

    # Raises an error if the snapshot tag does not exist for the given client.
    def client_snapshot_tag(name, tag)
      path = @clients_vm[name].snapshot_path(tag)
      raise AutoHCKError, "Unknown snapshot tag '#{tag}' for client #{name}" unless File.exist?(path)
    end

    def run_hck_studio(scope, run_opts)
      HCKStudio.new(self, scope, run_opts) { @studio_vm.find_world_ip }
    end

    def run_hck_client(scope, studio, name, run_opts)
      @clients ||= {}
      @clients[name] = HCKClient.new(self, scope, studio, name, run_opts)
    end

    def run_functest_client(scope, name, run_opts = nil)
      @clients ||= {}
      @clients[name] = FunctestClient.new(self, scope, name, run_opts)
    end

    def client_replacement_map(name)
      client = @clients&.[](name)
      return client.replacement_map if client

      @clients_vm[name].replacement_map
    end

    def self.enter(workspace_path)
      $stderr.write "[qemuhck.rb] Entering namespace: #{workspace_path}\n" if ENV['AUTOHCK_NS_VERBOSE']
      T.unsafe(Ns).enter workspace_path, Dir.pwd, 'bin/auto_hck', '-w',
                         workspace_path, *ARGV
    end
  end
end
