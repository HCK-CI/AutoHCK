# typed: true
# frozen_string_literal: true

require_relative '../../auxiliary/powershell'

module AutoHCK
  class HCKTest
    # Prepares clients for the session's domain before HLK setup.
    class DomainPreparation
      class PreparationError < AutoHCKError; end
      class ProbeResultError < PreparationError; end

      SCRIPT_DIR = File.expand_path('domain', __dir__)
      PROBE_AUTH_ATTEMPTS = 3
      READINESS_TIMEOUT = 600
      WINRM_OPTIONS = Tools::LOCAL_ACCOUNT_WINRM_OPTIONS.merge(
        operation_timeout: 20, receive_timeout: 30, retry_limit: 1
      ).freeze

      def self.validate_configuration!(project)
        validate_credential_guard_configuration!(project)

        %w[windows_username windows_password].each do |key|
          next if project.config[key].is_a?(String) && !project.config[key].empty?

          raise InvalidConfigFile, "Domain preparation requires #{key} in config.json (or its host override)"
        end
        DomainAccount.new(project)
      end

      def self.validate_credential_guard_configuration!(project)
        platform = project.engine_platform
        return unless platform.disable_credential_guard_for_domain_clients
        return unless project.options.test.enable_vbs || platform.clients_options.vbs_state

        raise InvalidConfigFile, 'Cannot disable Credential Guard for domain clients with client VBS or --enable-vbs'
      end
      private_class_method :validate_credential_guard_configuration!

      def initialize(project, client_names, runner, account)
        @project = project
        @logger = project.logger
        @config = project.engine_platform.domain_controller
        @ip = project.setup_manager.domain_controller_ip
        @account = account
        @runner = runner
        @clients = project.engine_platform.clients.values.to_h { |client| [client.name, client] }
        validate_clients!(client_names)
        @tools = Tools.new(project, no_studio: true, clients_addrs: endpoints)
      end

      def prepare!(allow_join:)
        @logger.info('Preparing clients against the session DC')
        wait_for('authenticated DC readiness') do
          run_script(@config.name, 'dc_ready', credentials: true)['ready'] == true
        end
        states = client_states(allow_join:)
        # On affected images, Credential Guard can cause a boot loop after LoadGen applies its policies.
        prepare_credential_guard!(states) if @project.engine_platform.disable_credential_guard_for_domain_clients
        states.each do |name, state|
          needs_join = !state.fetch('member')
          if needs_join
            run_script(name, 'client_dns')
            join_client(name)
          end
          verify_client(name, joined: needs_join)
        end
      end

      def configure(studio, allow_join:, wait_for_pool: true)
        prepare!(allow_join:)
        yield
        return unless wait_for_pool

        wait_for('HLK clients Ready') do
          verify_dc_running!
          pool_ready?(studio.list_pools)
        end
        @logger.info("Domain preparation complete: #{@clients.keys.join(', ')} verified and Ready in HLK")
      ensure
        @tools.close
      end

      private

      def client_states(allow_join:)
        states = @clients.to_h do |name, _client|
          [name, wait_for("#{name} authenticated WinRM", auth_attempts: 1) { run_script(name, 'client_state') }]
        end
        # Catch a wrong guest or domain before changing DNS or AD.
        states.each { |name, state| validate_state!(name, state, allow_join:) }
        states
      end

      def validate_clients!(started_names)
        valid_names = @clients.keys.all? { |name| /\A[a-zA-Z0-9][a-zA-Z0-9-]{0,14}\z/.match?(name) }
        return if valid_names && !@clients.empty? && started_names.sort == @clients.keys.sort

        raise InvalidConfigFile, 'Domain preparation requires all configured clients with valid Windows hostnames'
      end

      def endpoints
        addresses = Tools.client_endpoints(@clients, local_user: @project.config.fetch('windows_username'),
                                                     winrm_options: WINRM_OPTIONS)
        addresses[@config.name] = {
          addr: @ip, port: RToolsHCK::WINRM_DEFAULT_PORT,
          user: @account.username, pass: @account.password,
          winrm_options: WINRM_OPTIONS
        }
        addresses
      end

      def validate_state!(name, state, allow_join:)
        unless state.fetch('name').casecmp?(name)
          raise PreparationError, "WinRM endpoint for #{name} returned a different hostname"
        end
        return if state['member'] == true && state.fetch('domain').casecmp?(@config.domain)
        return if state['member'] == false && allow_join

        raise PreparationError,
              "#{name} has unexpected domain membership. Start a fresh session; AD accounts are unchanged."
      end

      def join_client(name)
        @logger.info("#{name}: joining #{@config.domain}")
        result = run_script(name, 'join', credentials: true)
        raise PreparationError, "#{name}: domain join did not complete" unless result['joined'] == true

        restart_machine_and_wait(name)
      end

      def verify_client(name, joined:)
        wait_for("#{name} domain membership, DNS and secure channel") do
          run_script(name, 'client_verify')['verified'] == true
        end
        verify_credential_guard!(name) if joined && @project.engine_platform.disable_credential_guard_for_domain_clients
        @logger.info("#{name}: domain membership, control DNS, DC discovery and secure channel verified")
      end

      def prepare_credential_guard!(states)
        # Fail before changing any client if an image has an incompatible policy.
        workgroup_clients = states.filter_map do |name, state|
          guard_state = credential_guard_state(name)
          if state.fetch('member')
            verify_credential_guard!(name, guard_state, member: true)
            next
          end

          validate_credential_guard_preflight!(name, guard_state)
          name
        end

        workgroup_clients.each { |name| disable_credential_guard!(name) }
      end

      def disable_credential_guard!(name)
        @logger.info("#{name}: disabling Credential Guard before domain join")
        unless run_script(name, 'disable_credential_guard')['configured'] == true
          raise PreparationError, "#{name}: Credential Guard configuration did not complete"
        end

        restart_machine_and_wait(name)
        verify_credential_guard!(name, credential_guard_state(name), member: false)
        @logger.info("#{name}: Credential Guard disabled and pre-join reboot verified")
      rescue Tools::RestartMachineError => e
        raise PreparationError, "#{name}: Credential Guard preparation reboot failed: #{e.message}"
      end

      def credential_guard_state(name)
        wait_for("#{name} Credential Guard state") { run_script(name, 'credential_guard_state') }
      end

      def validate_credential_guard_preflight!(name, state)
        check_client_identity!(name, state, false)
        return unless [state['lsa_cfg'], state['policy_cfg']].compact.any? { |value| value != 0 } ||
                      credential_guard_active?(state)

        raise PreparationError, "#{name}: Credential Guard is already enabled or enforced #{guard_settings(state)}"
      end

      def verify_credential_guard!(name, state = credential_guard_state(name), member: nil)
        check_client_identity!(name, state, member)
        return if state.values_at('lsa_cfg', 'policy_cfg') == [0, 0] && !credential_guard_active?(state)

        raise PreparationError, "#{name}: Credential Guard disable setting was lost #{guard_settings(state)}"
      end

      def check_client_identity!(name, state, member)
        return if state.fetch('name').casecmp?(name) && (member.nil? || state.fetch('member') == member)

        raise PreparationError, "#{name}: Credential Guard probe returned an unexpected hostname or domain membership"
      end

      def credential_guard_active?(state)
        [state.fetch('services_configured'), state.fetch('services_running')].any? { |services| services.include?(1) }
      end

      def guard_settings(state)
        state.slice('lsa_cfg', 'policy_cfg', 'services_configured', 'services_running').inspect
      end

      def pool_ready?(pools)
        pool = pools.find { |entry| entry['name'] == @project.engine_tag }
        return false unless pool

        machines = pool.fetch('machines')
        pool_members_match?(machines) && machines.all? { |machine| machine['state'] == 'Ready' }
      end

      def pool_members_match?(machines)
        expected = @clients.keys.map(&:downcase).sort
        actual = machines.map { |machine| machine.fetch('name').downcase }.sort
        unless (actual - expected).empty?
          raise PreparationError, 'HLK test pool contains unexpected machines; the DC must not be an HLK client'
        end

        actual == expected
      end

      def verify_dc_running!
        raise PreparationError, 'Domain preparation requires a DC runner' unless @runner
        return if @runner.alive?

        raise PreparationError, 'The session DC stopped during domain preparation'
      end

      # Compare boot times because a fast reboot can happen between probes.
      def restart_machine_and_wait(name)
        verify_dc_running!
        timeout = READINESS_TIMEOUT
        Timeout.timeout(timeout) do
          previous_boot = poll_winrm { machine_boot_id(name) }
          @tools.run_on_machine(name, 'schedule reboot',
                                'shutdown.exe /r /t 5 /f; if ($LASTEXITCODE -ne 0) { throw "Reboot failed" }',
                                retry_on_failure: false)
          poll_winrm do
            current_boot = machine_boot_id(name)
            current_boot && current_boot != previous_boot
          end
        end
        @logger.info("#{name} returned after reboot; authenticated WinRM verified")
      rescue Timeout::Error
        raise Tools::RestartMachineError, "#{name} did not complete its reboot within #{timeout}s"
      rescue Tools::ToolsHCKError, WinRM::WinRMError => e
        raise Tools::RestartMachineError, "#{name} reboot failed: #{e.message}"
      end

      def machine_boot_id(name)
        command = '(Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.Ticks'
        timestamp = @tools.run_on_machine(name, 'read boot timestamp', command, retry_on_failure: false).strip
        timestamp if timestamp.match?(/\A\d+\z/)
      end

      # Call within a timeout and poll only read-only checks. WinRM can return 401 during boot.
      def poll_winrm(auth_attempts: PROBE_AUTH_ATTEMPTS)
        failures = 0
        loop do
          begin
            result = yield
            return result if result

            failures = 0
          rescue WinRM::WinRMAuthorizationError
            failures += 1
            raise if failures >= auth_attempts
          rescue Tools::ToolsHCKError, WinRM::WinRMHTTPTransportError, WinRM::WinRMWSManFault,
                 SocketError, Errno::ENETUNREACH, Timeout::Error
            failures = 0
          end
          sleep 5
        end
      end

      def wait_for(description, auth_attempts: PROBE_AUTH_ATTEMPTS)
        @logger.info("Waiting for #{description} (up to #{READINESS_TIMEOUT}s)")
        last_error = T.let(nil, T.nilable(String))
        Timeout.timeout(READINESS_TIMEOUT) do
          poll_winrm(auth_attempts:) do
            yield
          rescue ProbeResultError => e
            last_error = e.message
            @logger.debug(last_error)
            false
          end
        end
      rescue WinRM::WinRMAuthorizationError
        raise PreparationError, "WinRM authentication failed while waiting for #{description}"
      rescue Timeout::Error
        raise PreparationError, "Timed out waiting for #{description}: #{last_error || 'inspect Windows event logs'}"
      end

      def script_variables(client_name)
        variables = {
          'dcName' => @config.name, 'dcIP' => @ip, 'domain' => @config.domain,
          'clientName' => client_name, 'controlIP' => @clients[client_name]&.winrm_addr.to_s
        }
        variables.map { |key, value| "$#{key} = #{PowerShell.string_literal(value)}\n" }.join
      end

      def credential_variables
        [
          "$domainUser = #{PowerShell.string_literal(@account.username)}",
          "$domainPassword = #{PowerShell.string_literal(@account.password)}",
          File.read(File.join(SCRIPT_DIR, 'credential.ps1'))
        ].join("\n")
      end

      def run_script(machine, script, credentials: false)
        verify_dc_running!
        command = "$ErrorActionPreference = 'Stop'\n#{script_variables(machine)}"
        body = File.read(File.join(SCRIPT_DIR, "#{script}.ps1"))
        if credentials
          body = <<~POWERSHELL
            try {
            #{credential_variables}#{body}
            } catch {
              @{ error = $_.Exception.Message } | ConvertTo-Json -Compress
            }
          POWERSHELL
        end
        command += body
        output = Timeout.timeout(READINESS_TIMEOUT) do
          @tools.run_on_machine(machine, "domain #{script}", command, retry_on_failure: false)
        end
        parse_result(output, machine, script)
      rescue Timeout::Error
        raise ProbeResultError, "#{machine}: domain #{script} timed out"
      end

      def parse_result(output, machine, script)
        result = parse_json_result(output)
        unless result.is_a?(Hash)
          raise ProbeResultError, "#{machine}: domain #{script} did not return a valid JSON object"
        end
        return result unless result.key?('error')

        raise ProbeResultError, "#{machine}: domain #{script}: #{result['error']}"
      end

      def parse_json_result(output)
        last_line = output.to_s.lines.reverse_each.find { |line| !line.strip.empty? }
        JSON.parse(last_line.to_s)
      rescue JSON::ParserError
        nil
      end
    end
  end
end
