# typed: true
# frozen_string_literal: true

require 'resolv'

module AutoHCK
  class QemuHCK
    # Runs a DC on a workspace overlay for the lifetime of the HLK session.
    class DomainController
      POLL_INTERVAL = 5
      PROBE_TIMEOUT = 2
      BOOT_TIMEOUT = 600

      def initialize(manager, config)
        @manager = manager
        @project = manager.project
        @logger = @project.logger
        @config = config
        @ip = manager.domain_controller_ip
        @directory = manager.dc_image_directory
        @stem = manager.dc_image_stem
      end

      def start(scope)
        scope.transaction do |resources|
          restore = @project.restored?
          machine = prepare_machine(restore:)
          @logger.info("Starting DC #{@config.name} from #{machine.snapshot_path}")
          runner = machine.run(resources, create_snapshot: !restore, boot_from_snapshot: restore, secure: true)
          runner.keep_snapshot
          wait_ready(runner)
          runner
        end
      end

      private

      def prepare_machine(restore:)
        base = restore ? @directory : published_generation
        disk = base.join("#{@stem}.qcow2")
        template = base.join("#{@stem}.nvram")
        nvram = Pathname.new(@project.workspace_path).join("#{@stem}.nvram")
        options = @manager.domain_controller_vm_options(disk).merge('nvram_path' => nvram.to_s)
        machine = QemuMachine.new(@project, options)
        snapshot = machine.snapshot_path
        restore ? verify_saved_state(snapshot, nvram) : create_session_state(snapshot, nvram, disk, template)
        machine
      end

      def published_generation
        # Resolve once so a concurrent rebuild cannot pair a new disk with old firmware.
        @directory.realpath
      rescue Errno::ENOENT
        raise InvalidConfigFile, "No published DC images at #{@directory}. Run HCKInstall."
      end

      def verify_saved_state(snapshot, nvram)
        [snapshot, nvram].each do |path|
          next if File.file?(path) && File.size?(path)

          raise InvalidConfigFile, "Missing saved DC state: #{path}. Start a fresh session."
        end
      end

      def create_session_state(snapshot, nvram, disk, template)
        [disk, template].each do |path|
          next if path.file? && path.size?

          raise InvalidConfigFile, "Missing DC image file: #{path}. Run HCKInstall for the platform."
        end

        raise existing_state_error(snapshot) if File.exist?(snapshot) || File.symlink?(snapshot)

        File.open(nvram, 'wbx', 0o600) { |file| IO.copy_stream(template, file) }
      rescue Errno::EEXIST
        raise existing_state_error(nvram)
      end

      def existing_state_error(path)
        InvalidConfigFile.new("DC state already exists at #{path}. Restore the session or use a new workspace.")
      end

      # Check reachability before Studio starts. Domain preparation verifies AD over WinRM.
      def wait_ready(runner)
        deadline = monotonic_time + BOOT_TIMEOUT
        @logger.info("Waiting for DC #{@config.name} at #{@ip}: DNS, Kerberos, LDAP and SMB")
        loop do
          verify_running(runner)
          if services_reachable?
            @logger.info("DC #{@config.name} is reachable: domain DNS records, Kerberos, LDAP and SMB verified")
            return
          end
          if monotonic_time >= deadline
            raise MachineRunError, "DC readiness timed out after #{BOOT_TIMEOUT}s: #{@last_probe_error}"
          end

          sleep POLL_INTERVAL
        end
      end

      def verify_running(runner)
        return if runner.alive?

        runner.wait_for_success
        raise MachineRunError, 'DC QEMU exited before the domain services became reachable'
      end

      def services_reachable?
        verify_dns
        [88, 389, 445].each do |port|
          Socket.tcp(@ip, port, connect_timeout: PROBE_TIMEOUT, &:close)
        end
        true
      rescue Resolv::ResolvError, Resolv::ResolvTimeout, SystemCallError, IOError, SocketError => e
        @last_probe_error = e.message
        @logger.debug("DC not reachable yet: #{@last_probe_error}")
        false
      end

      def verify_dns
        fqdn = "#{@config.name}.#{@config.domain}"
        Resolv::DNS.open(nameserver: [@ip], search: [], ndots: 1) do |dns|
          dns.timeouts = PROBE_TIMEOUT
          verify_host_record(dns, fqdn)
          verify_locator_record(dns, fqdn)
        end
      end

      def verify_host_record(dns, fqdn)
        addresses = dns.getresources("#{fqdn}.", Resolv::DNS::Resource::IN::A)
        return if addresses.any? { |record| record.address.to_s == @ip }

        raise Resolv::ResolvError, "#{fqdn} does not resolve to #{@ip} on the DC"
      end

      def verify_locator_record(dns, fqdn)
        records = dns.getresources("_ldap._tcp.dc._msdcs.#{@config.domain}.", Resolv::DNS::Resource::IN::SRV)
        return if records.any? { |record| record.port == 389 && record.target.to_s.casecmp?(fqdn) }

        raise Resolv::ResolvError, "Domain LDAP SRV record does not advertise #{fqdn}"
      end

      def monotonic_time
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
