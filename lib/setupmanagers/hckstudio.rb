# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # HCKStudio class
  class HCKStudio
    attr_reader :tools

    CONNECT_RETRIES = 5
    CONNECT_RETRY_SLEEP = 10

    def initialize(setup_manager, scope, run_opts, &ip_getter)
      @project = setup_manager.project
      @tag = @project.engine_tag
      @ip_getter = ip_getter
      @logger = @project.logger
      @logger.info('Starting studio')
      @runner = setup_manager.run_studio(scope, run_opts)
      scope << self
    end

    def up?
      !@ip_getter.call.nil?
    end

    def create_pool
      @logger.info('Creating pool')
      @tools.create_pool(@tag)
    end

    def create_project
      @logger.info('Creating project')
      @tools.create_project(@tag)
    end

    def list_pools
      @tools.list_pools
    end

    def update_filters
      filters_path = @project.engine.config.filters_path

      return unless File.file?(filters_path)

      @logger.info('Updating HCK filters')
      @tools.update_filters(filters_path)
    end

    def connect(local_accounts: false)
      retries ||= 0
      begin
        @logger.info('Initiating connection to studio')
        # Use the same client credentials for domain setup and driver uploads.
        local_user = @project.config.fetch('windows_username') if local_accounts
        endpoints = Tools.client_endpoints(@clients, local_user:)
        @tools = Tools.new(@project, @ip_getter.call, clients_addrs: endpoints)
      rescue Errno::ECONNREFUSED, Errno::EHOSTUNREACH, RToolsHCKConnectionError
        raise StudioConnectError, 'Initiating connection to studio failed'
      end
    rescue StudioConnectError => e
      @logger.warn(e.message)
      raise unless (retries + 1) < CONNECT_RETRIES

      sleep CONNECT_RETRY_SLEEP
      @logger.info('Trying again to initiate connection to studio')
      retry
    end

    def verify_tools
      return if @tools.connection_check

      raise StudioConnectError, 'Tools did not pass the connection check'
    end

    def keep_snapshot
      @runner.keep_snapshot
    end

    def configure(clients, local_accounts: false)
      @clients = clients
      @logger.info('Waiting for studio to load...')
      sleep 5 until up?
      connect(local_accounts:)
      verify_tools
      update_filters
      return if @project.restored?

      create_pool
      create_project
    end

    def shutdown
      @logger.info('Shutting down studio')
      @tools.shutdown
    end

    def close
      @tools&.close
    end
  end
end
