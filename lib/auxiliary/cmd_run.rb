# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # CmdRun class
  class CmdRun
    attr_reader :pid, :status, :stddata

    def initialize(scope, logger, *args, exception: true, **)
      @cmd = args.size == 1 ? args[0] : args.shelljoin
      @exception = exception
      @logger = logger
      @stddata = { 'stdout' => [], 'stderr' => [], 'both' => [] }

      run_command(scope, *args, **)
    end

    def close
      if @status.nil?
        @status = Process.wait2(@pid)[1]
        e_message = "Failed to run (PID #{@pid}) (exit code #{@status.exitstatus}): #{@cmd}"
        raise CmdRunError, e_message if @exception && !@status.exitstatus.zero?

        log "Command finished with code #{@status.exitstatus}"
      end

      @status
    end

    private

    def run_command(scope, *args, **kwargs)
      scope.transaction do |transaction|
        ResourceScope.open do |tmp|
          out, out_thread = pipe(tmp, 'stdout')
          err, err_thread = pipe(tmp, 'stderr')
          @pid = spawn(*args, out:, err:, pgroup: 0, **kwargs)
          transaction << ThreadScope.new(err_thread)
          transaction << ThreadScope.new(out_thread)
          transaction << self
        end

        log "Run command: #{@cmd}"
      end
    end

    def log(message)
      @logger.info("CmdRun PID:#{@pid}") { message }
    end

    def pipe(scope, name)
      read, write = IO.pipe
      scope << write

      thread = Thread.new do
        read.each(chomp: true) do |data|
          log "#{name}: #{data}".encode('UTF-8', invalid: :replace, undef: :replace, replace: '?')
          @stddata[name] << data
          @stddata['both'] << data
        end
      ensure
        read.close
      end

      [write, thread]
    end
  end
end
