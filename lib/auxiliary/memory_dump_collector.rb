# frozen_string_literal: true

module AutoHCK
  # Collects Windows crash dumps from all guests into one archive.
  #
  # Used by both HCKTest and FunctestEngine after each test so that BSOD
  # evidence is captured regardless of which engine is running.
  class MemoryDumpCollector
    include Helper

    MINIDUMP_PATH = '${env:SystemRoot}/Minidump'
    MEMORY_DUMP_PATH = '${env:SystemRoot}/MEMORY.DMP'

    def initialize(tools, machine_names, workspace_path, logger)
      @tools = tools
      @machine_names = machine_names
      @workspace_path = workspace_path
      @logger = logger
    end

    # Returns the zip path if dumps were collected, nil otherwise.
    def collect(id)
      Dir.mktmpdir('memory_dump_', @workspace_path) do |tmp_path|
        dumps_path = File.join(tmp_path, 'dumps')
        downloads = @machine_names.flat_map do |machine|
          fetch_machine_dumps(machine, dumps_path).map { |path| [machine, path] }
        end
        next if downloads.empty?

        zip_path = File.join(@workspace_path, "memory_dump_#{id}.zip")
        staged_zip = File.join(tmp_path, 'memory_dump.zip')
        create_zip_from_directory(staged_zip, dumps_path)
        File.rename(staged_zip, zip_path)
        downloads.each { |machine, path| delete_dump(machine, path) }
        zip_path
      end
    end

    private

    def fetch_machine_dumps(machine, dumps_path)
      machine_path = File.join(dumps_path, "#{machine}_#{current_timestamp}")
      memory_dump_path = File.join(machine_path, File.basename(MEMORY_DUMP_PATH))
      [
        fetch_dump(machine, MINIDUMP_PATH, machine_path),
        fetch_dump(machine, MEMORY_DUMP_PATH, memory_dump_path)
      ].compact
    end

    def fetch_dump(machine, remote_path, local_path)
      exists = @tools.exists_on_machine?(machine, remote_path)
      @logger.debug("Checking #{remote_path} on #{machine}: #{exists}")
      return unless exists

      @logger.info("Downloading #{remote_path} from #{machine}")
      FileUtils.mkdir_p(File.dirname(local_path))
      @tools.download_from_machine(machine, remote_path, local_path)
      remote_path
    rescue Tools::ExistsOnMachineError, Tools::DownloadFromMachineError => e
      @logger.warn("Could not collect #{remote_path} from #{machine}: #{e.message}")
      FileUtils.rm_rf(local_path)
      nil
    end

    def delete_dump(machine, path)
      @tools.delete_on_machine(machine, path)
    rescue Tools::DeleteOnMachineError => e
      @logger.warn("Could not delete #{path} from #{machine}: #{e.message}")
    end
  end
end
