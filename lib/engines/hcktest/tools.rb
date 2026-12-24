# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # Tools class
  class Tools
    LOCAL_ACCOUNT_WINRM_OPTIONS = { transport: :negotiate, basic_auth_only: false }.freeze
    ACTION_RETRIES = 5
    HLK_ACTION_RETRY_SLEEP = 30
    ACTION_RETRY_SLEEP = 90
    def initialize(project, ip_addr = nil, clients = nil, no_studio: false, clients_addrs: nil)
      @logger = project.logger
      @config = project.config

      conn = {
        user: @config['windows_username'],
        pass: @config['windows_password'],
        logger: @logger,
        outp_dir: project.workspace_path
      }

      if no_studio
        @clients_addrs = clients_addrs || {}
        conn.merge!(no_studio: true, clients_addrs: @clients_addrs)
      else
        conn.merge!(addr: ip_addr, clients_addrs: clients_addrs || Tools.client_endpoints(clients), timeout: 120)
      end

      connect(conn)
      @machine_locks = MachineLocks.new
    end

    # A custom ToolsHCK error exception
    class ToolsHCKError < AutoHCKError; end

    # A custom ZipTestResultLogs error exception
    class ZipTestResultLogsError < ToolsHCKError; end

    # A custom RestartMachine error exception
    class RestartMachineError < ToolsHCKError; end

    # A custom RunOnMachine error exception
    class RunOnMachineError < ToolsHCKError; end

    # A custom RunOnStudio error exception
    class RunOnStudioError < ToolsHCKError; end

    # A custom UploadToMachineError error exception
    class UploadToMachineError < ToolsHCKError; end

    # A custom DownloadFromMachineError error exception
    class DownloadFromMachineError < ToolsHCKError; end

    # A custom ExistsOnMachineError error exception
    class ExistsOnMachineError < ToolsHCKError; end

    # A custom DeleteOnMachineError error exception
    class DeleteOnMachineError < ToolsHCKError; end

    # A custom ShutdownMachine error exception
    class ShutdownMachineError < ToolsHCKError; end

    # A custom SystemInfoMachineError error exception
    class SystemInfoMachineError < ToolsHCKError; end

    # A custom InstallMachineDriverPackage error exception
    class InstallMachineDriverPackageError < ToolsHCKError; end

    # A thread safe class that wraps an object instace with critical data
    class ThreadSafe < BasicObject
      def initialize(object, mutex)
        @delegate = object
        @mutex = mutex
      end

      def synchronize
        @mutex.synchronize { yield @delegate }
      end

      # For calls that open their own connection per invocation (see
      # #act_with_tools_on_machine) and so don't need this object's lock.
      def unsynchronized
        yield @delegate
      end
    end

    # Hands out one mutex per machine name, created on first use. Lets
    # actions on different machines run concurrently while still
    # serializing actions against the same machine.
    class MachineLocks
      def initialize
        @mutex = Mutex.new
        @locks = {}
      end

      def for_machine(machine)
        @mutex.synchronize { @locks[machine] ||= Mutex.new }
      end
    end

    def connect(conn)
      @tools = ThreadSafe.new(RToolsHCK.new(conn), Mutex.new)
    end

    def self.client_endpoints(clients, local_user: nil, winrm_options: LOCAL_ACCOUNT_WINRM_OPTIONS)
      clients.each_value.to_h do |client|
        endpoint = { addr: client.winrm_addr, port: client.winrm_port }
        endpoint.merge!(user: local_username(client.name, local_user), winrm_options:) if local_user
        [client.name, endpoint]
      end
    end

    def self.local_username(machine, username)
      return "#{machine}\\#{username.delete_prefix('.\\')}" if username.start_with?('.\\')
      return username if username.include?('\\') || username.include?('@')

      "#{machine}\\#{username}"
    end

    def prep_stream_for_log(stream)
      stream.strip.lines.map { |line| "\n   -- #{line.rstrip}" }.join
    end

    def act_with_tools(&)
      process_tools_result(@tools.synchronize(&))
    end

    # For actions scoped to one machine: each call opens its own WinRM
    # connection (see RToolsHCK#machine_connection), so different machines
    # can run concurrently; only same-machine calls are serialized.
    def act_with_tools_on_machine(machine, &)
      process_tools_result(@machine_locks.for_machine(machine).synchronize { @tools.unsynchronized(&) })
    end

    def process_tools_result(results)
      if results['result'] == 'Failure'
        failure_message = ''
        failure_message = prep_stream_for_log(results['message']) if results['message']
        raise ToolsHCKError, "Running HLK tools command failed#{failure_message}"
      else
        results['content'].nil? || results['content']
      end
    end

    def retry_tools_command(action)
      attempts = 0
      begin
        attempts += 1
        yield
      rescue StandardError => e
        @logger.warn("Running HLK tools command (#{action}) failed with #{e}")
        raise unless attempts < ACTION_RETRIES

        sleep HLK_ACTION_RETRY_SLEEP
        @logger.info("Trying again to run HLK tools command (#{action})")
        retry
      end
    end

    def create_pool(tag)
      retry_tools_command(__method__) do
        act_with_tools { _1.create_pool(tag) }
      end
    end

    def delete_pool(tag)
      retry_tools_command(__method__) do
        act_with_tools { _1.delete_pool(tag) }
      end
    end

    def create_project(tag)
      retry_tools_command(__method__) do
        act_with_tools { _1.create_project(tag) }
      end
    end

    def delete_project(tag)
      retry_tools_command(__method__) do
        act_with_tools { _1.delete_project(tag) }
      end
    end

    def list_pools
      retry_tools_command(__method__) do
        act_with_tools(&:list_pools)
      end
    end

    def create_project_target(key, tag, machine)
      retry_tools_command(__method__) do
        act_with_tools { _1.create_project_target(key, tag, machine, tag) }
      end
    end

    def list_machine_targets(machine, pool)
      retry_tools_command(__method__) do
        act_with_tools { _1.list_machine_targets(machine, pool) }
      end
    end

    def delete_machine(machine, pool)
      retry_tools_command(__method__) do
        act_with_tools { _1.delete_machine(machine, pool) }
      end
    end

    def run_on_studio(command)
      retries ||= 0
      act_with_tools { _1.run_on_studio(command) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      raise RunOnStudioError, "Running command (#{command}) on studio failed" unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again to run command (#{command}) on studio")
      retry
    end

    def run_on_machine(machine, desc, cmd, retry_on_failure: true)
      retries ||= 0
      act_with_tools_on_machine(machine) { _1.run_on_machine(machine, cmd) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      unless retry_on_failure && (retries += 1) < ACTION_RETRIES
        raise RunOnMachineError, "Running command (#{desc}) on machine #{machine} failed"
      end

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again to run command (#{desc}) on machine #{machine}")
      retry
    end

    def upload_to_machine(machine, l_directory, r_directory = nil)
      retries ||= 0
      act_with_tools_on_machine(machine) { _1.upload_to_machine(machine, l_directory, r_directory) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      raise UploadToMachineError, "Upload to machine #{machine} failed" unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again upload to machine #{machine}")
      retry
    end

    def upload_to_studio(l_path, r_path)
      retries ||= 0
      act_with_tools { _1.upload_to_studio(l_path, r_path) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      raise UploadToMachineError, 'Upload to studio failed' unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info('Trying again upload to studio')
      retry
    end

    def download_from_machine(machine, r_path, l_path)
      retries ||= 0
      act_with_tools_on_machine(machine) { _1.download_from_machine(machine, r_path, l_path) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      raise DownloadFromMachineError, "Download from machine #{machine} failed" unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again download from machine #{machine}")
      retry
    end

    def exists_on_machine?(machine, r_path)
      retries ||= 0
      act_with_tools_on_machine(machine) { _1.exists_on_machine?(machine, r_path) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      raise ExistsOnMachineError, "Checking exists on machine #{machine} failed" unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again check exists on machine #{machine}")
      retry
    end

    def delete_on_machine(machine, r_path)
      retries ||= 0
      act_with_tools_on_machine(machine) { _1.delete_on_machine(machine, r_path) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      raise DeleteOnMachineError, "delete_on_machine #{machine} failed" unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again delete_on_machine #{machine}")
      retry
    end

    def restart_machine_and_wait(_machine)
      raise ToolsHCKError, 'Unimplemented method: restart_machine_and_wait'
    end

    def restart_machine(machine)
      retries ||= 0
      act_with_tools_on_machine(machine) { _1.machine_shutdown(machine, restart: true) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      raise RestartMachineError, "Restarting machine #{machine} failed" unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again to restart machine #{machine}")
      retry
    end

    def shutdown_machine(machine)
      retries ||= 0
      act_with_tools_on_machine(machine) { _1.machine_shutdown(machine) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      raise ShutdownMachineError, "Shuting down machine #{machine} failed" unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again to shutdown machine #{machine}")
      retry
    end

    def get_machine_system_info(machine, output_format = 'CSV')
      retries ||= 0
      act_with_tools_on_machine(machine) { _1.get_machine_system_info(machine, output_format) }
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      unless (retries += 1) < ACTION_RETRIES
        raise SystemInfoMachineError,
              "Getting machine #{machine} system info failed"
      end

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again to get machine #{machine} system info")
      retry
    end

    def machine_system_summary(machine)
      info = SysInfoParser.new.parse(get_machine_system_info(machine))
      {
        'Host' => info['Host Name'],
        'OS' => "#{info['OS Name']} #{info['OS Version']}",
        'System' => "#{info['System Manufacturer']} #{info['System Model']} #{info['System Type']}",
        'CPU' => info['Processor(s)'].join(' '),
        'Memory' => info['Total Physical Memory'],
        'BIOS' => info['BIOS Version']
      }
    end

    def shutdown
      retry_tools_command(__method__) do
        act_with_tools(&:shutdown)
      end
    end

    def move_machine(machine, from, to)
      retry_tools_command(__method__) do
        # HLK's MoveMachineTo commits the new pool before it sets the machine's
        # WHCK\CrashDumpControllerSetting property and can fail in that second
        # step ("Could not set this property on machine"). A retry from the old
        # pool then fails with "Provided machine's name is not valid", so a
        # machine that is in the destination pool already counts as moved.
        if machine_in_pool?(machine, to)
          @logger.warn("Machine #{machine} is in pool #{to} already")
        else
          act_with_tools { _1.move_machine(machine, from, to) }
        end
      end
    end

    def machine_in_pool?(machine, pool)
      act_with_tools(&:list_pools).any? do |entry|
        entry['name'] == pool && entry['machines'].any? { _1['name']&.casecmp?(machine) }
      end
    end

    # Timeout for setting a machine state to the Ready state
    SET_MACHINE_READY_TIMEOUT = 120

    def set_machine_ready(machine, pool)
      retry_tools_command(__method__) do
        act_with_tools { _1.set_machine_state(machine, pool, 'ready', SET_MACHINE_READY_TIMEOUT) }
      end
    end

    def install_machine_driver_package(machine, method, driver_path, file, options = {})
      retries ||= 0
      act_with_tools_on_machine(machine) do |tools|
        tools.install_machine_driver_package(machine, method, driver_path, file, options)
      end
    rescue ToolsHCKError => e
      @logger.warn(e.message)
      unless (retries += 1) < ACTION_RETRIES
        raise InstallMachineDriverPackageError, "Installing driver package on machine #{machine} failed"
      end

      sleep ACTION_RETRY_SLEEP
      @logger.info("Trying again to install driver package on machine #{machine}")
      retry
    end

    def list_tests(key, machine, tag, playlist)
      tests = retry_tools_command(__method__) do
        act_with_tools { _1.list_tests(key, tag, machine, tag, nil, nil, playlist) }
      end

      tests.map { Models::HLK::Test.from_hash(_1) }
    end

    def list_test_results(test_id, target_key, machine, tag)
      retry_tools_command(__method__) do
        act_with_tools { _1.list_test_results(test_id, target_key, tag, machine, tag) }
      end
    end

    def list_all_results(target_key, machine, tag)
      retry_tools_command(__method__) do
        act_with_tools { _1.list_test_results(nil, target_key, tag, machine, tag) }
      end
    end

    def get_test_info(id, key, machine, tag)
      retry_tools_command(__method__) do
        act_with_tools { _1.get_test_info(id, key, tag, machine, tag) }
      end
    end

    def queue_test(test_id:, target_key:, tag:, machine:, support:, parameters:) # rubocop:disable Metrics/ParameterLists
      retry_tools_command(__method__) do
        act_with_tools { _1.queue_test(test_id, target_key, tag, machine, tag, support, parameters) }
      end
    end

    def update_filters(filters_path)
      retry_tools_command(__method__) do
        act_with_tools { _1.update_filters(filters_path) }
      end
    end

    def apply_project_filters(project)
      retry_tools_command(__method__) do
        act_with_tools { _1.apply_project_filters(project) }
      end
    end

    def zip_test_result_logs(...)
      retries ||= 0
      act_with_tools { _1.zip_test_result_logs(...) }
    rescue ToolsHCKError => e
      # Results archiving might fail because they requested before they are done
      # or when the test itself didn't run and there are no results.
      @logger.warn(e.message)
      raise ZipTestResultLogsError, 'Archiving tests results failed' unless (retries += 1) < ACTION_RETRIES

      sleep ACTION_RETRY_SLEEP
      @logger.info('Trying again to archive tests results')
      retry
    end

    def create_project_package(project, playlist = nil, handler = nil, driver_path = nil, supplemental_path = nil, # rubocop:disable Metrics/ParameterLists
                               remove_driver_signatures: false)
      retry_tools_command(__method__) do
        act_with_tools do |tools|
          tools.create_project_package(project, playlist, handler, driver_path, supplemental_path,
                                       remove_driver_signatures:)
        end
      end
    end

    def connection_check
      retry_tools_command(__method__) do
        act_with_tools(&:connection_check)
      end
    end

    def reconnect
      retry_tools_command(__method__) do
        act_with_tools(&:reconnect)
      end
    end

    def close
      @tools&.synchronize(&:close)
      @tools = nil
    end
  end
end
