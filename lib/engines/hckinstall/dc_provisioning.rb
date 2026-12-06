# typed: true
# frozen_string_literal: true

require 'rexml/document'

module AutoHCK
  class HCKInstall
    class DCProvisioning
      include Helper

      SCRIPTS = Pathname.new(__dir__).join('domain_controller')
      READY_TIMEOUT = 600

      def initialize(installer, project, controller)
        @installer = installer
        @project = project
        @logger = project.logger
        @platform = project.engine_platform
        @manager = project.setup_manager
        @dc = controller
        @force = project.options.install.force
        @ip = "192.168.100.#{@manager.domain_controller_id + 1}"
        stem = "#{@platform.kit}-DC-#{@platform.client_iso}".tr('/', '-')
        @disk_name = "#{stem}.qcow2"
        @nvram_name = "#{stem}.nvram"
      end

      def run(timeout)
        @phase = 'DC image preparation'
        Timeout.timeout(timeout) { provision }
      rescue Timeout::Error
        raise EngineError, "Timed out during #{@phase} (#{timeout}s)"
      end

      private

      def provision
        target = @manager.images_path.join("#{@platform.name}-dc")
        return if reuse_pair?(target)

        prepare_config
        Dir.mktmpdir("#{target.basename}-", target.dirname) do |tmp|
          stage = Pathname.new(tmp)
          pair = stage.join('pair')
          pair.mkdir(0o700)
          build(pair)
          publish(pair, target)
          @logger.info("HCKInstall: verified DC disk and NVRAM available at #{target}")
        end
      end

      def reuse_pair?(target)
        if target.exist? && !target.symlink?
          raise InvalidConfigFile, "DC output path already exists and is not a build symlink: #{target}"
        end

        return false unless target.symlink? && !@force
        raise InvalidConfigFile, "Incomplete DC pair at #{target}. Use --force." unless published_pair?(target)

        @logger.info("HCKInstall: reusing the DC image pair at #{target}")
        true
      end

      def published_pair?(target)
        [@disk_name, @nvram_name].all? { |name| target.join(name).file? && target.join(name).size? }
      end

      def publish(pair, target)
        # Replacing one symlink publishes the disk and its matching NVRAM together.
        name = "#{pair.dirname.basename}-verified"
        generation = target.dirname.join(name)
        File.rename(pair, generation)
        begin
          if @force
            current = pair.dirname.join('current')
            File.symlink(name, current)
            File.rename(current, target)
          else
            File.symlink(name, target)
          end
        rescue SystemCallError => e
          File.rename(generation, pair)
          return if e.is_a?(Errno::EEXIST) && reuse_pair?(target)

          raise
        end
      end

      def prepare_config
        @dc.validate!
        @password = @project.config['domain_password']
        raise InvalidConfigFile, 'HCKInstall: set domain_password in the host override' if @password.to_s.strip.empty?

        load_windows_media
      end

      def load_windows_media
        raise InvalidConfigFile, 'HCKInstall: DC requires platform.client_iso' unless @platform.client_iso

        iso = @installer.read_iso(@platform.client_iso)
        @edition = iso['client']
        if iso.dig('client', 'windows_image_names').to_s.empty?
          raise InvalidConfigFile, 'DC Windows ISO is missing client.windows_image_names'
        end

        @windows_iso = Pathname.new(File.expand_path(iso.fetch('path'), @project.config.fetch('iso_path')))
        raise InvalidPathError, "DC Windows ISO not found: #{@windows_iso}" unless @windows_iso.file?
      end

      def build(pair)
        disk = pair.join(@disk_name)
        machine = @manager.dc_install_machine(disk)
        nvram = machine.fw['nvram']
        raise InvalidConfigFile, 'DC provisioning requires UEFI with writable NVRAM' unless nvram

        machine.create_image
        install_windows(machine)
        verify_installation(machine, disk)
        raise EngineError, 'Missing DC firmware variables after shutdown' unless File.size?(nvram)

        FileUtils.cp(nvram, pair.join(@nvram_name))
        completed = true
      ensure
        retain_failed_disk(pair) unless completed
      end

      def retain_failed_disk(pair)
        return unless pair.join(@disk_name).file?

        failed = "#{pair.dirname}-failed"
        File.rename(pair, failed)
        @logger.error("Retained DC disk at #{File.join(failed, @disk_name)}. " \
                      'Guest setup transcript: C:\Windows\Temp\AutoHCK-DC-install.log')
      rescue SystemCallError => e
        @logger.error("Could not retain the failed DC disk: #{e.message}")
      end

      def verify_installation(machine, disk)
        @phase = 'DC cold-boot verification'
        @logger.info("Cold-booting #{@dc.name} without installation media to verify #{@dc.domain} at #{@ip}")
        ResourceScope.open do |scope|
          runner = machine.run(scope, create_snapshot: false, secure: true)
          verify_and_shutdown(runner)
          runner.wait_for_success(120)
        end
        run_cmd(machine.config.fetch('qemu_img_bin'), 'check', '-f', 'qcow2', disk.to_s)
      end

      def install_windows(machine)
        @phase = 'DC Windows installation or forest promotion'
        Dir.mktmpdir('dc-setup-', @project.workspace_path) do |tmp|
          iso = build_setup_iso(Pathname.new(tmp), machine)
          @logger.info("Installing Windows and promoting #{@dc.name}; waiting for guest shutdown")
          ResourceScope.open do |scope|
            machine.run(scope, create_snapshot: false, secure: true,
                               attach_iso_list: [iso, @windows_iso]).wait_for_success
          end
        end
      end

      def build_setup_iso(tmp, machine)
        payload = tmp.join('payload')
        payload.mkdir
        FileUtils.cp(SCRIPTS.dirname.join('setup-scripts', 'auxiliary.ps1'), payload)
        FileUtils.cp(SCRIPTS.join('dc.ps1'), payload)
        create_setup_scripts_config(payload, dc_name: @dc.name, dc_domain: @dc.domain, dc_ip: @ip,
                                             debug: @project.options.install.debug)
        write_dc_answer(payload, machine)
        iso = tmp.join('setup-dc.iso')
        create_iso(iso, [payload])
        iso
      end

      def write_dc_answer(payload, machine)
        layout = @installer.load_fw_disk_config(machine.option_config('fw_type'))
        arch = @platform.client_arch || Project::DEFAULT_ARCH
        @installer.write_answer_files(payload, @edition, 'dc', @password, arch) do |file|
          @installer.build_answer_file_path(file, layout)
        end
        combine_answer_files(payload)
      end

      # Windows Setup reads all passes from Autounattend.xml on the DC setup ISO.
      def combine_answer_files(payload)
        pe = payload.join('autounattend.xml')
        oobe = payload.join('unattend.xml')
        answer = REXML::Document.new(pe.read)
        settings = REXML::Document.new(oobe.read)
        configure_first_logon(settings)
        settings.get_elements('unattend/settings').each { |pass| T.must(answer.root).add_element(pass) }
        pe.write(answer.to_s)
        oobe.unlink
      end

      def configure_first_logon(settings)
        answer_element(settings, '//AutoLogon/LogonCount').text = '5'
        command = answer_element(settings, '//FirstLogonCommands/SynchronousCommand')
        answer_element(command, 'RequiresUserInput').text = 'false'
        specialize = answer_element(settings, "//settings[@pass='specialize']/component[CopyProfile]")
        specialize.add_element('ComputerName').text = @dc.name
      end

      def answer_element(document, path)
        document.elements[path] || raise(InvalidConfigFile, "DC unattended setup requires #{path}")
      end

      def verify_and_shutdown(runner)
        connection = WinRM::Connection.new(endpoint: "http://#{@ip}:5985/wsman", transport: :negotiate,
                                           user: "#{@dc.netbios_name}\\Administrator", password: @password,
                                           operation_timeout: 20, receive_timeout: 30, retry_limit: 1)
        wait_for_ready(runner, connection)
        result = connection.shell(:powershell) { |sh| sh.run('shutdown.exe /s /t 10 /f; exit $LASTEXITCODE') }
        raise EngineError, "DC shutdown failed: #{result.stderr}" unless result.exitcode.zero?
      end

      def wait_for_ready(runner, connection)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + READY_TIMEOUT
        script = "& {\n#{File.read(SCRIPTS.join('verify.ps1'))}\n} '#{@dc.name}' '#{@dc.domain}' '#{@ip}'"
        loop do
          unless runner.alive?
            runner.wait_for_success
            raise EngineError, 'DC exited before domain verification'
          end
          error = readiness_error(connection, script)
          return unless error
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            raise EngineError, "DC verification timed out: #{error}"
          end

          sleep 5
        end
      end

      def readiness_error(connection, script)
        result = connection.shell(:powershell) { |sh| sh.run(script) }
        return if result.exitcode.zero? && result.stdout.strip == 'DC verified'

        "WinRM exit #{result.exitcode}: #{result.stderr.strip}"
      rescue WinRM::WinRMError, SystemCallError, IOError,
             HTTPClient::TimeoutError, HTTPClient::KeepAliveDisconnected => e
        e.message
      end
    end
  end
end
