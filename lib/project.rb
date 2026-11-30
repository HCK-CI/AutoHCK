# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # project class
  class Project
    include Helper

    JUNIT_RESULT = 'junit.xml'
    RESULT_REPORT_HTML = 'results.html'
    RESULT_REPORT_YAML = 'results.yaml'
    DEFAULT_ARCH = 'amd64'

    attr_reader :config, :logger, :timestamp, :setup_manager, :engine, :id,
                :workspace_path, :result_uploader, :engine_tag,
                :engine_platform, :engine_type, :options, :extra_sw_manager,
                :run_terminated, :engine_name, :string_log, :status, :whiteboard,
                :project_replacement_map

    def apply_json_override
      Json.update_json_override(@options.common.config) unless @options.common.config.nil?
    end

    def initialize(scope, session)
      @scope = scope
      @options = session.cli
      @session = session
      init_timestamp
      apply_json_override
      init_multilog(@options.common.verbose)
      init_class_variables
      init_workspace
      init_ids
      init_project_replacement_map
      print_whiteboard
      # ResultUploader must be initialized before adding project to scope
      # Project uses ResultUploader on close, so ResultUploader must exist
      # when project is closed
      @result_uploader = ResultUploader.new(@scope, self)

      scope << self
    end

    def init_ids
      @id = @options.common.id

      @run_id = format('%04d', @id)
      @id_first = @run_id[0..1]
      @id_second = @run_id[2..3]
    end

    def init_project_replacement_map
      @project_replacement_map = ReplacementMap.new(
        '@run_id@' => @run_id,
        '@run_id_first@' => @id_first,
        '@run_id_second@' => @id_second,
        '@source@' => Dir.pwd,
        '@workspace@' => @workspace_path
      )
    end

    def print_whiteboard
      return if @options.common.whiteboard.nil?

      whiteboard = @options.common.whiteboard.to_s.strip.gsub(/[[:cntrl:]]+/, ' ').gsub(/\s+/, ' ').strip
      return if whiteboard.empty?

      @whiteboard = whiteboard
      @logger.info("Whiteboard: #{@whiteboard}")
    end

    def images_names_query_output
      lines = ["Studio image: #{@engine_platform.st_image}"]
      @engine_platform.clients.each_value do |client|
        lines << "Client #{client.name}: #{client.image}"
      end
      lines.join("\n")
    end

    def write_query_output_file(output)
      File.write(@options.test.query_output_file, "#{output}\n")
    rescue SystemCallError => e
      raise(AutoHCKError, "Failed to write query output to #{@options.test.query_output_file}: #{e.message}")
    end

    def handle_query(query)
      case query
      when 'images-names'
        output = images_names_query_output
        @logger.info(output)
        write_query_output_file(output) unless @options.test.query_output_file.nil?
      else
        raise(AutoHCKError, "Unknown query: #{query}")
      end
    end

    def prepare
      @extra_sw_manager = ExtraSoftwareManager.new(self)

      query = @options.test.query
      unless query.nil?
        handle_query(query)
        return false
      end

      @engine = @engine_type.new(self)
      Sentry.set_tags('autohck.tag': @engine_tag)

      configure_result_uploader if @engine.result_uploader_needed?
      return false unless github_handling(@options.test.commit)

      @setup_manager = @setup_manager_type&.new(self)

      true
    end

    def run
      generate_result_report
      generate_junit
      @engine.run
    end

    def prep_stream_for_log(stream)
      stream.strip.lines.map { |line| "\n   -- #{line.rstrip}" }.join
    end

    def log_exception(exception, level)
      eclass = exception.class
      emessage = exception.message
      estack = prep_stream_for_log(exception.backtrace.join("\n"))
      @logger.public_send(level, "(#{eclass}) #{emessage}#{estack}")
    end

    def init_multilog(verbose)
      @string_log = StringIO.new
      string_logger = MonoLogger.new(@string_log)
      stderr_logger = MonoLogger.new($stderr)
      @logger = MultiLogger.new(string_logger, stderr_logger)
      @logger.level = verbose ? 'DEBUG' : 'INFO'
    end

    def append_multilog(logfile_name)
      @logfile_name = logfile_name
      @logfile_path = "#{workspace_path}/#{@logfile_name}"
      IO.copy_stream @string_log, @logfile_path
      @logger.add_logger(MonoLogger.new(@logfile_path))
    end

    def init_timestamp
      unless @options.common.workspace_path.nil?
        @timestamp = @options.common.workspace_path.split('/').last
        return
      end

      @timestamp = current_timestamp
    end

    def init_class_variables
      @config = Config.read
      @engine_name = @config["#{@options.mode}_engine"]
      @engine_type = Engine.select(@engine_name)
      @engine_tag = @engine_type.tag(@options)
      @engine_platform = T.let(@engine_type.platform(@logger, @options), T.nilable(Models::HLKPlatform))
      @setup_manager_type = @engine_platform.nil? ? nil : SetupManager.select(@engine_platform.setupmanager)
      @run_terminated = false
      @status = :running
      @junit = JUnit.new(self)
      @result_report = ResultReport.new(self)
    end

    def configure_result_uploader
      @logger.info('Initializing result uploaders')
      @result_uploader.connect
      @result_uploader.create_project_folder
    end

    def github_handling_context
      "HCK-CI/#{@options.test.gthb_context_prefix}#{@engine_tag}#{@options.test.gthb_context_suffix}"
    end

    def initialize_github(commit)
      url = @result_uploader.html_url || @result_uploader.url

      @github = Github.new(@config['repository'], @logger, url,
                           github_handling_context, commit)
      @github.connect
      raise GithubInitializationError unless @github.connected?
    end

    def update_test_stats(tests_stats)
      return unless @github&.connected?

      url = @result_uploader.html_url || @result_uploader.url
      @github.update(tests_stats, url)
    end

    def github_handling(commit)
      return true if commit.to_s.empty?

      initialize_github(commit)

      pr = @github.find_pr

      if pr.nil?
        @logger.warn('Pull request commit hash not valid, terminating CI')
        # Do not raise an exception. If the commit is not valid
        # it can be because PR was force-pushed. Just exit from
        # CI with the corresponding message.
        return false
      end

      @github.log_pr(pr)

      return false if @github.pr_closed?(pr)

      return false unless @github.pr_check_run(pr)

      @github.create_status('pending', 'Tests session initiated')
      true
    end

    def check_run_termination
      return if @github.nil?

      begin
        pr = @github.find_pr
      rescue GithubPullRequestLoadError => e
        @logger.warn("Error while checking PR status: #{e}")
        @logger.warn('Continuing CI run, PR status will be checked later')
        return
      end
      # PR is nil when it was force-pushed
      # PR is closed when it was closed or merged
      @run_terminated = pr.nil? || @github.pr_closed?(pr)

      return unless @run_terminated

      @status = :canceled
      @logger.warn('Pull request changed, terminating CI')
      @github.handle_cancel
    end

    def query_mode?
      @options.mode == 'test' && !@options.test.query.nil?
    end

    def restored?
      !@options.test.session.nil?
    end

    def save_session
      @session.save(@workspace_path, @logger)
    end

    def create_workspace
      engine_base = File.join(@config['workspace_path'], @engine_name, @engine_tag)
      @workspace_path = File.join(engine_base, @timestamp)
      begin
        FileUtils.mkdir_p(@workspace_path)
      rescue Errno::EEXIST
        @logger.warn('Workspace path already exists')
      end
      @logger.info("Workspace path: #{@workspace_path}")

      # Create global 'latest' symlink at workspace root
      begin
        File.delete("#{@config['workspace_path']}/latest")
      rescue Errno::ENOENT
        # firts run, no symlink to delete
      end

      File.symlink(@workspace_path, "#{@config['workspace_path']}/latest")

      # Create engine-tag-specific 'latest' symlink
      latest_link = File.join(engine_base, 'latest')
      begin
        File.delete(latest_link)
      rescue Errno::ENOENT
        # no previous symlink to delete
      end

      File.symlink(@workspace_path, latest_link)
    end

    def restore_workspace
      @workspace_path = @options.test.session
      @logger.info("Restoring workspace from #{@workspace_path}")
    end

    def init_workspace
      return if query_mode?

      unless @options.common.workspace_path.nil?
        @workspace_path = @options.common.workspace_path
        return
      end

      restored? ? restore_workspace : create_workspace
      @setup_manager_type&.enter @workspace_path
    end

    def handle_cancel
      @logger.warn('Project was canceled')

      @github.handle_cancel if @github&.connected?
      @status = :canceled
    end

    def handle_error
      @logger.error('Project error occurred')

      @github.handle_error if @github&.connected?
      @status = :error
    end

    # Returns true when the junit was uploaded (or nothing had to be uploaded
    # for a restored session), false when the upload failed.
    def generate_junit
      return true if restored?

      results_file = "#{@workspace_path}/#{JUNIT_RESULT}"

      @junit.generate(results_file)

      @result_uploader.delete_file(JUNIT_RESULT)
      @result_uploader.upload_file(results_file, JUNIT_RESULT)
    end

    # Returns true when both report files were uploaded, false otherwise.
    def generate_result_report
      html_file = "#{@workspace_path}/#{RESULT_REPORT_HTML}"
      yaml_file = "#{@workspace_path}/#{RESULT_REPORT_YAML}"

      @result_report.generate(html_file, yaml_file)

      @result_uploader.delete_file(RESULT_REPORT_HTML)
      html_ok = @result_uploader.upload_file(html_file, RESULT_REPORT_HTML)

      @result_uploader.delete_file(RESULT_REPORT_YAML)
      yaml_ok = @result_uploader.upload_file(yaml_file, RESULT_REPORT_YAML)

      html_ok && yaml_ok
    end

    def close
      return if query_mode?

      @logger.debug('Closing AutoHCK project')
      # If the session is still :running, derive outcome from completed test steps (vs framework :error / :canceled).
      @status = completion_status_from_test_steps if @status == :running
      uploads_ok = generate_result_report
      uploads_ok &= generate_junit

      uploads_ok &= @result_uploader ? @result_uploader.upload_file(@logfile_path, 'AutoHCK.log') : false

      return unless @options.common.cleanup_workspace

      if uploads_ok
        cleanup_workspace
      else
        @logger.warn('Keeping workspace: a result upload failed, skipping workspace cleanup')
      end
    end

    private

    # Remove this run's workspace directory once everything it holds has been
    # generated and uploaded. Run directories keep VM disk overlays and crash
    # dumps (an fwcfg64 dump alone is ~2.5x client RAM), and CI hosts run many
    # suites against one workspace root, so without this they pile up until
    # the 30-day bin/cleanup_workspace pass frees them — a full filesystem
    # pauses every QEMU on the host mid-write (BLOCK_IO_ERROR nospace).
    # Best effort: a cleanup failure must not turn a finished run into a
    # framework error.
    def cleanup_workspace
      @logger.info("Cleaning up workspace: #{@workspace_path}")
      FileUtils.remove_entry(@workspace_path, true)
      # This run owned the global 'latest' symlink; drop it when it now dangles.
      latest = File.join(@config['workspace_path'], 'latest')
      File.delete(latest) if File.symlink?(latest) && !File.exist?(latest)
    rescue StandardError => e
      @logger.warn("Workspace cleanup failed: #{e.message}")
    end

    def completion_status_from_test_steps
      return :passed unless engine.respond_to?(:test_steps)

      failed = engine.test_steps.any? do |step|
        !step.is_skipped &&
          step.errata.nil? &&
          step.failed? &&
          step.executionstate == Models::HLK::ExecutionState::NotRunning
      end

      failed ? :failed : :passed
    end
  end
end
