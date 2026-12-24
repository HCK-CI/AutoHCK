# typed: true
# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # HCKTest class
  class HCKTest
    extend T::Sig
    extend AutoloadExtension
    include Helper

    autoload_relative :Tests, 'tests'
    autoload_relative :DomainAccount, 'domain_account'
    autoload_relative :DomainPreparation, 'domain_preparation'

    attr_reader :config, :drivers, :platform, :extensions, :platform_clients

    PLATFORMS_JSON_DIR = 'lib/engines/hcktest/platforms'
    CONFIG_JSON = 'lib/engines/hcktest/hcktest.json'
    DRIVERS_JSON_DIR = 'lib/engines/hcktest/drivers'
    EXTENSIONS_JSON_DIR = 'lib/engines/hcktest/extensions'
    SVVP_JSON = 'svvp.json'
    ENGINE_MODE = 'test'
    AUTOHCK_RETRIES = 5

    # Maps platform roles to the HLK machine-set role names used in QueueTest.
    HLK_ROLE_MAP = {
      Models::ClientRole::Support => 'Support',
      Models::ClientRole::Master => 'MC',
      Models::ClientRole::Stress => 'SC'
    }.freeze

    # Roles that are the primary test target
    PRIMARY_ROLES = [Models::ClientRole::Dut, Models::ClientRole::Sut].freeze

    def initialize(project)
      @project = project
      @logger = project.logger
      @project.append_multilog("#{project.engine_tag}.log")
      @config = Models::HCKTestConfig.from_json_file(CONFIG_JSON, @logger)
      @driver_path = @project.options.test.driver_path
      @drivers = find_drivers
      @extensions = find_extensions
      prepare_extra_sw
      validate_paths unless @driver_path.nil?
      @platform_clients = build_platform_clients
    end

    sig { returns(PlatformClients) }
    def build_platform_clients
      PlatformClients.new(@project.engine_platform, logger: @logger, svvp: @project.options.test.svvp)
    end

    def test_steps
      ((@tests&.tests || []) + (@tests&.rejected_tests || [])).map { |t| Models::TestResult.from_hlk_test(t) }
    end

    sig { returns(T::Hash[String, T.untyped]) }
    def clients_system_info
      @tests&.clients_system_info || {}
    end

    def prepare_extra_sw
      extra_softwares = []
      extra_softwares += @drivers.flat_map(&:extra_software)
      extra_softwares += @extensions.flat_map(&:extra_software)
      extra_softwares += @project.engine_platform.extra_software

      @project.extra_sw_manager.prepare_software_packages(
        extra_softwares, @project.engine_platform.kit, ENGINE_MODE
      )
    end

    def validate_paths
      normalize_paths
      @drivers.each do |driver|
        if driver.install_method == Models::DriverInstallMethods::NoDrviver
          @project.logger.info("Driver paths validation skipped for #{driver.name}")
          next
        end

        paths = [
          "#{@driver_path}/#{driver.inf}",
          "#{@driver_path}/#{driver.short}/#{driver.inf}"
        ]
        next if paths.any? { |p| File.exist?(p) }

        @project.logger.fatal('Driver paths are not valid')
        raise(InvalidPathError, "Driver paths #{paths.join(', ')} are not valid")
      end
    end

    def normalize_paths
      @driver_path.chomp!('/')
    end

    def driver_names
      if @project.options.test.svvp
        @svvp_info = Models::SVVPConfig.from_json_file(SVVP_JSON, @project.logger)
        driver_names = @svvp_info.drivers
      else
        driver_names = @project.options.test.drivers
        raise(AutoHCKError, 'Unsupported configuration. Drivers count is not equals 1') if driver_names.count != 1
      end

      driver_names
    end

    sig { params(driver: String).returns(Models::Driver) }
    def read_driver(driver)
      driver_json = "#{DRIVERS_JSON_DIR}/#{driver}.json"

      @logger.info("Loading driver: #{driver}")
      Models::Driver.from_json_file(driver_json, @logger)
    end

    sig { params(driver: Models::Driver).returns(T::Boolean) }
    def skip_driver?(driver)
      return true if driver.device == @project.options.test.boot_device
      return true if driver.device == @project.options.common.client_ctrl_net_dev
      return true if driver.device == @project.engine_platform.clients_options.ctrl_net_device

      false
    end

    sig { returns(T::Array[Models::Driver]) }
    def find_drivers
      driver_names.filter_map do |short_name|
        driver = read_driver(short_name)
        if skip_driver?(driver)
          @logger.info("Skipping driver: #{driver.name}")
          next
        end

        driver.short = short_name

        driver
      end
    end

    sig { returns(T::Array[Models::Extension]) }
    def find_extensions
      @project.options.test.extensions.map do |ext_name|
        @logger.info("Loading extension: #{ext_name}")
        Models::Extension.from_json_file("#{EXTENSIONS_JSON_DIR}/#{ext_name}.json", @logger)
      end
    end

    def target
      @project.options.test.svvp ? svvp_target : whql_target
    end

    def domain_mode?
      @project.options.test.svvp && !@project.engine_platform.domain_controller.nil?
    end

    def resolve_test_parameter(value)
      DomainAccount.resolve_parameter(value, @domain_account)
    end

    def svvp_tests_config
      @svvp_info&.tests_config || []
    end

    def svvp_target
      primary_entry = @platform_clients.primary_entry
      raise InvalidConfigFile, 'SVVP platform is missing a sut client' if primary_entry.nil?

      {
        'name' => primary_entry['name'],
        'type' => @svvp_info.type,
        'select_test_names' => @svvp_info.select_test_names,
        'sequence_test_names' => svvp_sequence_tests,
        'reject_test_names' => svvp_rejected_tests
      }
    end

    def svvp_rejected_tests
      return @svvp_info.reject_test_names unless domain_mode?

      Array(@svvp_info.reject_test_names) - loadgen_sequence
    end

    def svvp_sequence_tests
      names = @svvp_info.sequence_test_names
      domain_mode? ? names : names - loadgen_sequence
    end

    def loadgen_sequence
      @svvp_info.sequence_test_names.grep(/\ALoadGen Server Stress - /)
    end

    def whql_target
      driver = drivers.first
      {
        'name' => driver.name,
        'type' => driver.type,
        'select_test_names' => driver.select_test_names,
        'sequence_test_names' => [],
        'reject_test_names' => driver.reject_test_names
      }
    end

    sig { params(logger: MultiLogger, options: CLI).returns(Models::HLKPlatform) }
    def self.platform(logger, options)
      platform_name = options.test.platform
      logger.info("Loading platform: #{platform_name}")
      platform = Models::HLKPlatform.from_json_file("#{PLATFORMS_JSON_DIR}/#{platform_name}.json", logger)

      if options.test.svvp
        svvp_info = Models::SVVPConfig.from_json_file(SVVP_JSON, logger)
        platform.clients_options.merge!(svvp_info.clients_options)
        platform.attach_devices.concat(svvp_info.attach_devices)
      end

      platform
    end

    def run_studio(scope, run_opts = {})
      @studio = @project.setup_manager.run_hck_studio(scope, run_opts)
    end

    def run_clients(scope, run_opts = {})
      @clients = {}
      @platform_clients.entries.each { |client| start_client(scope, client, run_opts) }
      raise InvalidConfigFile, 'Clients configuration for this platform is incorrect' if @clients.empty?
    end

    def start_client(scope, client, run_opts)
      name = client['name']
      role = client['role']
      return if !PRIMARY_ROLES.include?(role) && !@project.options.test.svvp && @drivers.none?(&:support)

      @logger.info("Starting client #{name} (role: #{role})")
      @clients[name] = @project.setup_manager.run_hck_client(scope, @studio, name, run_opts)
    end

    def post_start_commands
      (@drivers.flat_map(&:post_start_commands) +
       @extensions.flat_map(&:post_start_commands) +
        @project.setup_manager.client_post_start_commands).select(&:host_run)
    end

    def run_clients_post_start_host_commands
      post_start_commands.each do |command|
        command_execution_manager.execute(command)
      end
    end

    def command_execution_manager
      @command_execution_manager ||= CommandExecutionManager.new(
        project: @project,
        tools: @studio.tools,
        machines: @clients.values.map(&:name)
      ).tap { |manager| manager.scope_to_test(driver_client_ids) }
    end

    def driver_client_ids
      @platform_clients.entries.each_with_index.filter_map do |entry, index|
        index + 1 if @clients.key?(entry['name']) && !@platform_clients.pool_only?(entry['name'])
      end
    end

    def configure_and_synchronize_clients
      run_only = run_only?
      @clients.each_value do |client|
        client.configure(run_only:)
      end

      run_clients_post_start_host_commands
      @clients.each_value(&:synchronize)
    end

    def configure_setup_and_synchronize(boot_from_snapshot: false, create_snapshot: true, **_options)
      initial_setup = @studio.tools.nil?
      if domain_mode?
        keep_setup_snapshots if initial_setup
        prepare_domain_clients(allow_join: create_snapshot && !boot_from_snapshot)
      else
        configure_hlk_setup
        keep_setup_snapshots if initial_setup
      end
      @project.save_session if initial_setup && !@project.restored?
    end

    def prepare_domain_clients(allow_join:)
      preparation = DomainPreparation.new(@project, @clients.keys, @domain_controller_runner, @domain_account)
      preparation.configure(@studio, allow_join:, wait_for_pool: !run_only?) { configure_hlk_setup }
    end

    def configure_hlk_setup
      @studio.configure(@project.engine_platform.clients, local_accounts: domain_mode?) unless @studio.tools
      configure_and_synchronize_clients
    end

    def keep_setup_snapshots
      @studio.keep_snapshot
      @clients.each_value(&:keep_snapshot)
    end

    def run_only?
      options = @project.options.test
      options.manual && options.driver_path.nil? && !(domain_mode? && @project.restored?)
    end

    def run_clients_and_configure_setup(scope, **opts)
      retries = 0
      begin
        scope.transaction do |tmp_scope|
          run_clients tmp_scope, keep_alive: true, **opts

          configure_setup_and_synchronize(**opts)
        end
      rescue AutoHCKError => e
        @project.logger.warn("Running and configuring setup failed: (#{e.class}) #{e.message}")
        # A failed client join may already have changed the session's AD.
        raise if domain_mode? || (retries += 1) >= AUTOHCK_RETRIES

        remove_clients_from_studio unless opts[:boot_from_snapshot]
        @project.logger.info('Trying again to run and configure setup')
        retry
      end
    end

    # The retry starts the clients from fresh images, without the driver, but
    # the failed attempt may have moved them to the project pool already, and
    # a client in the project pool is not prepared again. Delete the machines,
    # so that each client registers again in the Default Pool and is prepared
    # as on the first attempt.
    def remove_clients_from_studio
      return if @studio.tools.nil?

      @clients.each_value(&:remove_from_studio)
    end

    def upload_driver_package
      @project.logger.info('Uploading driver package')

      r_name = "#{@project.engine_tag}.zip"
      zip_path = "#{@project.workspace_path}/#{r_name}"
      create_zip_from_directory(zip_path, @driver_path)
      @project.result_uploader.upload_file(zip_path, r_name)
    end

    def self.tag(options)
      base_tag = if options.test.svvp
                   "svvp-#{options.test.platform}"
                 else
                   "#{options.test.drivers.sort.join('-')}-#{options.test.platform}"
                 end

      # Append tag_suffix if provided to prevent name conflicts when using shared controller
      suffix = options.test.tag_suffix&.strip
      if suffix && !suffix.empty?
        "#{base_tag}-#{suffix}"
      else
        base_tag
      end
    end

    def dump_run
      ResourceScope.open do |scope|
        run_studio(scope, { dump_only: true })
        run_clients(scope, { dump_only: true })
      end
    end

    def pause_run_if_needed_and_raise(exception)
      pause_run_if_needed(exception)

      # Propagate the exception after pausing, the pause can help to investigate the failure cause
      # Propagating the exception is important to make sure the failure is reflected in the final
      # result and not hidden by the pause
      raise exception
    end

    def pause_run_if_needed(exception = nil)
      test_options = @project.options.test

      # @tests is created in prepare_tests method
      # so it always exists. So we can use @tests.tests instead of @tests&.tests
      auto_manual_need = test_options.auto_manual &&
                         (!exception.nil? || @tests.tests&.any?(&:failed?))

      @logger.debug("Switch to manual mode check: manual=#{test_options.manual} auto_manual_need=#{auto_manual_need}")
      return unless test_options.manual || auto_manual_need

      pause_run
    end

    def pause_run
      @project.logger.info('AutoHCK switched in manual mode. Waiting for manual exit.')
      @project.logger.info("Type 'exit' and press ENTER to exit manual mode")

      # rubocop:disable Lint/Debugger
      binding.irb
      # rubocop:enable Lint/Debugger

      @project.logger.info('Manual exit. AutoHCK will continue.')
    end

    def prepare_tests
      client = primary_client
      aux_clients = aux_clients_by_hlk_role

      @tests = Tests.new(client, @project, client.target, @studio.tools, aux_clients: aux_clients)

      if client.target.nil?
        raise EngineError, 'HLK test target is not defined' unless @project.options.test.manual

        @project.logger.info('HLK test target is not defined, allow in manual mode')
        @test_list = []
        return
      end

      @test_list = @tests.update_tests(log: true)
    end

    def rescue2return
      yield
      nil
    rescue StandardError => e
      @project.logger.error("HCKTest encountered an error: (#{e.class}) #{e.message}")
      e
    end

    def init_vm_options
      return {} unless @project.restored?

      { boot_from_snapshot: true, create_snapshot: false }
    end

    def run_restored_session
      ResourceScope.open do |scope|
        run_clients_and_configure_setup(scope, **init_vm_options)
        prepare_tests
        pause_run
      end
    end

    def run_fresh_session
      # Try to export the project package even if some of the steps fail, it can be
      # used to simplify the HLK process by reusing the created package and just fixing
      # the root cause of the failure without the need to run all other tests
      ex1 = rescue2return { run_tests_without_config }
      ex2 = rescue2return { run_tests_with_config } unless ex1 && domain_mode?
      ex3 = rescue2return { @tests.create_project_package } if @tests

      # Sometimes results file missing filters for last test
      # After creating project package, all filters should be applied
      # Reload tests and update results to make sure the final report is correct
      ex4 = rescue2return { @tests.update_tests_and_results } if @tests

      # Propagate the first exception if any occurred; the most likely other exceptions are just
      # consequences of the first one and will be resolved after fixing the first root cause
      [ex1, ex2, ex3, ex4].each { |e| raise e if e }
    end

    def auto_run
      ResourceScope.open do |scope|
        start_domain_controller(scope) if domain_mode?
        run_studio(scope, **init_vm_options)
        sleep 5 until @studio.up?

        @project.restored? ? run_restored_session : run_fresh_session
      end
    end

    def start_domain_controller(scope)
      @domain_account = DomainPreparation.validate_configuration!(@project)
      manager = @project.setup_manager
      verify_domain_client_images(manager) unless @project.restored?
      @domain_controller_runner = manager.run_domain_controller(scope)
    end

    def verify_domain_client_images(manager)
      names = @project.engine_platform.clients.values.map(&:name)
      missing = names.reject { |name| manager.check_client_image_exist(name) }
      return if missing.empty?

      raise InvalidConfigFile, "Missing images for #{missing.join(', ')}. Run HCKInstall with clients enabled."
    end

    def run_tests_without_config
      ResourceScope.open do |scope|
        run_clients_and_configure_setup(scope, **init_vm_options)
        prepare_tests

        @logger.info('Client ready, running basic tests')
        @tests.run(@test_list - group_tests_by_config.values.flatten)

        pause_run_if_needed
      rescue StandardError => e
        pause_run_if_needed_and_raise(e)
      end
    end

    def run_tests_with_config
      group_tests_by_config.each do |group, tests|
        next if tests.empty?

        ResourceScope.open do |scope|
          run_clients_and_configure_setup(scope, group => true, create_snapshot: false, boot_from_snapshot: true)

          @logger.info("Clients ready, running #{group} tests")
          @tests.run(tests)

          pause_run_if_needed
        rescue StandardError => e
          pause_run_if_needed_and_raise(e)
        end
      end
    end

    def select_test_config
      tests_config = @config.tests_config +
                     @drivers.flat_map(&:tests_config) +
                     @extensions.flat_map(&:tests_config)

      tests_config
        .select { |test_config| test_config.kits.empty? || test_config.kits.include?(@project.engine_platform.kit) }
    end

    def group_tests_by_config
      grouped_tests = { secure: [] }

      select_test_config.each do |test_group|
        selected_tests = @test_list.select { |test| test_group.tests.include?(test.name) }
        grouped_tests[:secure] += selected_tests if test_group.secure
      end

      grouped_tests
    end

    def upload_driver_package_if_needed
      return if @driver_path.nil? || @project.restored?

      upload_driver_package
    end

    def run
      upload_driver_package_if_needed

      if @project.options.test.dump
        @project.logger.info('AutoHCK started in dump only mode')

        dump_run

        @project.logger.info("Find all scripts in folder: #{@project.workspace_path}")
        @project.logger.warn('Dump mode is only for basic tests.')
        @project.logger.warn('For specific configurations (e.g., Secure Boot tests), update scripts manually.')
      else
        auto_run
      end
    end

    def result_uploader_needed?
      true
    end

    private

    sig { returns(T::Hash[String, T::Array[HCKClient]]) }
    def aux_clients_by_hlk_role
      @platform_clients.entries
                       .reject { |e| PRIMARY_ROLES.include?(e['role']) }
                       .each_with_object({}) do |e, result|
                         hlk_role = HLK_ROLE_MAP[e['role']]
                         client = @clients[e['name']]
                         (result[hlk_role] ||= []) << client if hlk_role && client
                       end
    end

    sig { returns(HCKClient) }
    def primary_client
      entry = @platform_clients.primary_entry
      raise InvalidConfigFile, 'Platform is missing a primary client (sut or dut)' if entry.nil?

      client = @clients[entry['name']]
      raise InvalidConfigFile, "Client #{entry['name']} was not started" if client.nil?

      client
    end
  end
end
