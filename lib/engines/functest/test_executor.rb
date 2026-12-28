# frozen_string_literal: true

module AutoHCK
  module Functest
    # Drives test execution: runs each test's steps in order, records pass/fail
    # per step and per test, runs cleanup regardless of outcome, and produces
    # a summary hash written to functest_results.json.
    class TestExecutor
      include Helper

      attr_reader :results, :context, :project, :clients, :tools,
                  :command_execution_manager, :step_handler

      def test_results
        @results.map { |r| Models::TestResult.from_functest(r) }
      end

      RunContext = Struct.new(:clients, :tools, :command_execution_manager, keyword_init: true)

      # Parallel-step constraints; see docs/Functest-Engine.md for details.
      # Step types allowed inside a parallel branch.
      PARALLEL_ALLOWED_STEP_TYPES = %i[
        guest_run guest_run_file files_action host_run host_run_file qmp_command qmp_wait_event
      ].freeze

      # Client-facing branch steps are exclusive per interface. Different
      # interfaces can safely target the same client at the same time.
      PARALLEL_CLIENT_INTERFACES = {
        guest_run: :winrm,
        guest_run_file: :winrm,
        files_action: :winrm,
        qmp_command: :qmp,
        qmp_wait_event: :qmp
      }.freeze

      # rubocop:disable Metrics/AbcSize
      def initialize(engine, run_context)
        @project = engine.project
        @extensions = engine.extensions
        @clients = run_context.clients
        @tools = run_context.tools
        @machine_names = run_context.clients.map(&:name)
        @logger = engine.project.logger
        @context = TestContext.new(engine.project, run_context.clients.first.replacement_map)
        @command_execution_manager = run_context.command_execution_manager
        @step_handler = StepHandler.new(@project, @command_execution_manager, @context,
                                        default_timeout: engine.default_timeout)
        @results = []
        @current_test = nil
        @created_tags = Set.new
        @known_issues = engine.suite&.known_issues || []
        @platform_name = engine.project.options.test.platform
      end
      # rubocop:enable Metrics/AbcSize

      def execute_test(test)
        log_section("Starting test: #{test.name}")
        # Start each test from the engine-level variable baseline so earlier
        # tests' captured variables cannot leak into this test's steps.
        @context.reset_test_variables!
        log_test_description(test)

        if @results.none? { |r| r[:name] == test.name }
          @results << empty_test_result(test.name, test.description,
                                        display_name: test.display_name, timeout: test.timeout)
        end
        record_test(test)
      end

      def execute_tests(tests)
        @logger.info("Executing #{tests.length} test(s)")
        # Everything set on the context so far (client maps + setup_test_context
        # + test params) is the baseline every test starts from.
        @context.lock_baseline!
        @results += tests.map do |test|
          empty_test_result(test.name, test.description,
                            display_name: test.display_name, timeout: test.timeout)
        end
        update_summary_results_log
        tests.each { |test| execute_test(test) }
        summary
      end

      def summary
        total = @results.length
        passed, failed, passed_with_known_issue, skipped = result_counts

        @logger.info('')
        log_section('TEST SUMMARY')
        @logger.info("Total:               #{total}")
        @logger.info("Passed:              #{passed}")
        @logger.info("Passed (known issue): #{passed_with_known_issue}") if passed_with_known_issue.positive?
        @logger.info("Skipped:             #{skipped}") if skipped.positive?
        @logger.info("Failed:              #{failed}")
        @logger.info('-' * 80)

        { total: total, passed: passed, failed: failed, skipped: skipped,
          passed_with_known_issue: passed_with_known_issue, results: @results }
      end

      # Appends a step result up front, runs through StepHandler, and returns
      # the StepExecution (with CEM outputs). Recording before execution means
      # failed steps still appear in the result artifact.
      def execute_test_step(step, index, steps)
        desc = @context.substitute_variables(step.desc)
        start_time = Time.now
        step_result = {
          index: index, description: desc, status: 'running',
          start_time: start_time.utc.iso8601
        }
        steps << step_result
        begin
          run_step(step, step_result, desc)
        ensure
          end_time = Time.now
          step_result[:end_time] = end_time.utc.iso8601
          step_result[:duration] = end_time - start_time
        end
      end

      private

      def log_test_description(test)
        @logger.info("Description: #{@context.substitute_variables(test.description)}") if test.description
      end

      def summary_results_entries
        @results.map do |result|
          {
            status: summary_status(result),
            name: result[:name],
            runtime: result[:end_time] ? seconds_to_time(result[:duration].round) : nil,
            estimationtime: result[:timeout] ? seconds_to_time(result[:timeout].to_i) : nil,
            memory_dump: !result[:dump_path].nil?,
            started_at: result[:start_time],
            finished_at: result[:end_time]
          }
        end
      end

      def summary_status(result)
        return 'Passed (known issue)' if result[:known_issue]
        return 'Passed' if result[:status] == 'passed'
        return 'Skipped' if result[:status] == 'skipped'
        return 'Failed' if result[:status] == 'failed'
        return 'Running' if result[:status] == 'running'

        'NotRun'
      end

      def update_summary_results_log
        TestSummaryLog.write(@project, summary_results_entries)
      end

      def empty_test_result(name, description, display_name: nil, timeout: nil)
        { name: name, display_name: display_name, description: description,
          status: 'not_run', duration: 0, dump_path: nil,
          timeout: timeout }
      end

      def tests_stats
        total = @results.length
        passed, failed, passed_with_known_issue, skipped = result_counts
        completed = passed + passed_with_known_issue + failed + skipped

        { 'current' => @current_test, 'passed' => passed,
          'passed_with_known_issue' => passed_with_known_issue,
          'failed' => failed, 'skipped' => skipped,
          'inqueue' => total - completed,
          'currentcount' => completed + 1, 'total' => total }
      end

      # [passed, failed, passed_with_known_issue, skipped] counts. A result
      # counts as passed/failed only when it has no known_issue; known_issue
      # results are reported separately regardless of their underlying
      # pass/fail status. Skipped tests are neither passed nor failed.
      def result_counts
        passed = @results.count { |r| r[:status] == 'passed' && r[:known_issue].nil? }
        failed = @results.count { |r| r[:status] == 'failed' && r[:known_issue].nil? }
        passed_with_known_issue = @results.count { |r| !r[:known_issue].nil? }
        skipped = @results.count { |r| r[:status] == 'skipped' }
        [passed, failed, passed_with_known_issue, skipped]
      end

      def create_local_test_copy(test)
        test.deep_dup.tap do |test_local|
          test_local.add_auto_index
          test_local.apply_cycles_to_steps
        end
      end

      def record_test(test)
        start_time = Time.now
        test_name = test.name
        @current_test = test_name
        result = @results.find { |r| r[:name] == test_name }
        raise EngineError, "Result placeholder not found for #{test_name}" unless result

        result.merge!({ status: 'running', steps: [], start_time: start_time.utc.iso8601 })
        update_summary_results_log
        @project.generate_result_report
        test_local = create_local_test_copy(test)
        run_test_steps(test_local, result)
        result
      ensure
        finalize_result(result, test, start_time)
        @current_test = nil

        @project.update_test_stats(tests_stats)
      end

      # rubocop:disable Metrics/AbcSize
      def finalize_result(result, test, start_time)
        run_cleanup(test)
        begin
          run_extension_post_test_commands(test.name)
        rescue StandardError => e
          @logger.error("Extension post-test command failed: #{e.message}")
          result[:status] = 'failed'
          result[:error] = e.message
        end
        result[:dump_path] = collect_memory_dumps(test.name)
        end_time = Time.now
        result[:end_time] = end_time.utc.iso8601
        result[:duration] = end_time - start_time

        apply_known_issue_if_failed(test.name, result)

        @results.find { |r| r[:name] == test.name }.merge!(result)
        save_result(result, test)
      end
      # rubocop:enable Metrics/AbcSize

      def save_result(result, test)
        safe_name = test.safe_name
        r_name = "Result_#{safe_name}.json"
        File.write("#{@project.workspace_path}/#{r_name}", JSON.pretty_generate(result))
        @project.result_uploader.upload_file("#{@project.workspace_path}/#{r_name}", r_name)

        dump_path = result[:dump_path]
        @project.result_uploader.upload_file(dump_path, "MemoryDump_#{safe_name}.zip") if dump_path

        update_summary_results_log

        @project.generate_result_report
        @project.generate_junit
      end

      def run_test_steps(test, result)
        prepare_test_clients!(test)
        ensure_boot_state!(test)
        run_extension_pre_test_commands(test.name)
        run_pre_test_commands(test)
        execute_test_steps(test, result)
        save_snapshot_if_needed(test)
        result[:status] = 'passed'
        @logger.info("PASSED: #{test.name}")
      rescue TestSkipped => e
        result[:status] = 'skipped'
        result[:skip_reason] = e.message
        @logger.info("SKIPPED: #{test.name} - #{e.message}")
      rescue StandardError => e
        result[:status] = 'failed'
        result[:error] = e.message
        @logger.error("FAILED: #{test.name} - #{e.message}")
      end

      # Sets CommandExecutionManager's default machines to this test's own
      # clients, then fails the test right away if any step (including
      # pre_test_commands, cleanup, and parallel branches) targets an
      # undeclared client or violates a parallel execution constraint.
      # Dynamic tests own their steps in Ruby, so JSON step validation is skipped.
      def prepare_test_clients!(test)
        raise EngineError, "Test '#{test.name}' has an empty clients list" if test.clients.empty?

        @command_execution_manager.scope_to_test(test.clients)
        return if test.dynamic

        validate_step_clients!(test)
        validate_parallel_blocks!(test)
      end

      def all_steps(test)
        test.pre_test_commands + test.test_steps + test.cleanup
      end

      def validate_step_clients!(test)
        all_steps(test).each do |step|
          validate_single_step_clients!(step, test)
          next unless step.parallel

          step.parallel.branches.each_value do |branch_steps|
            branch_steps.each { |sub_step| validate_single_step_clients!(sub_step, test) }
          end
        end
      end

      def validate_single_step_clients!(step, test)
        unknown = step.clients - test.clients
        return if unknown.empty?

        raise EngineError, "Test '#{test.name}' step targets client(s) #{unknown.join(', ')} not declared " \
                           "in this test case's own clients list (#{test.clients.join(', ')})"
      end

      def validate_parallel_blocks!(test)
        all_steps(test).each do |step|
          validate_parallel_block!(step, test) if step.parallel
        end
      end

      def validate_parallel_block!(step, test)
        branches = step.parallel.branches
        raise EngineError, "Test '#{test.name}': parallel step '#{step.desc}' has no branches" if branches.empty?
        if branches.length < 2
          raise EngineError, "Test '#{test.name}': parallel step '#{step.desc}' must have at least two branches"
        end

        validate_no_conflicting_action!(step)
        validate_no_nested_parallel!(step, branches)
        validate_allowed_step_types!(step, branches)
        validate_no_client_interface_overlap!(step, branches, test)
        validate_unique_capture_output!(step, branches)
      end

      def validate_no_conflicting_action!(step)
        fields = CommandExecutionManager::STEP_TYPE_FIELDS - [:parallel]
        active = fields.select { |field| step.step_type_active?(field) }
        return if active.empty?

        raise EngineError, "Step '#{step.desc}': 'parallel' cannot be combined with other step type " \
                           "field(s): #{active.join(', ')}"
      end

      def validate_no_nested_parallel!(step, branches)
        branches.each do |branch_name, branch_steps|
          next unless branch_steps.any?(&:parallel)

          raise EngineError, "Parallel step '#{step.desc}': branch '#{branch_name}' contains a nested " \
                             'parallel block, which is not supported'
        end
      end

      def validate_allowed_step_types!(step, branches)
        branches.each do |branch_name, branch_steps|
          branch_steps.each do |sub_step|
            active = CommandExecutionManager::STEP_TYPE_FIELDS.select { |field| sub_step.step_type_active?(field) }
            unless active.one?
              raise EngineError, "Parallel step '#{step.desc}': branch '#{branch_name}' step must contain " \
                                 "exactly one step type (found: #{active.join(', ')})"
            end

            disallowed = active - PARALLEL_ALLOWED_STEP_TYPES
            next if disallowed.empty?

            raise EngineError, "Parallel step '#{step.desc}': branch '#{branch_name}' contains a forbidden " \
                               "step type (#{disallowed.join(', ')} not allowed inside parallel branches)"
          end
        end
      end

      def validate_no_client_interface_overlap!(step, branches, test)
        owner_by_target = {}
        branches.each do |branch_name, branch_steps|
          targets = branch_steps.flat_map { |sub_step| client_interface_targets(sub_step, test) }.uniq
          raise_client_interface_overlap!(step, branch_name, targets, owner_by_target)
          targets.each { |target| owner_by_target[target] = branch_name }
        end
      end

      def raise_client_interface_overlap!(step, branch_name, targets, owner_by_target)
        overlap = targets.select { |target| owner_by_target.key?(target) }
        return if overlap.empty?

        conflicts = overlap.map do |client_id, interface|
          "#{client_id} via #{interface} (branch '#{owner_by_target[[client_id, interface]]}')"
        end.join(', ')
        raise EngineError, "Parallel step '#{step.desc}': branch '#{branch_name}' targets client interface(s) " \
                           "already targeted by another branch in the same parallel step: #{conflicts}"
      end

      # Host-only steps target no client interface. An empty `clients` list
      # broadcasts to every client declared for the test, same as
      # CommandExecutionManager's own default.
      def client_interface_targets(sub_step, test)
        interface = parallel_client_interface(sub_step)
        return [] unless interface

        client_ids = sub_step.clients.empty? ? test.clients : sub_step.clients
        client_ids.map { |client_id| [client_id, interface] }
      end

      def parallel_client_interface(sub_step)
        PARALLEL_CLIENT_INTERFACES.find do |step_type, _interface|
          sub_step.step_type_active?(step_type)
        end&.last
      end

      # Rejects a capture_output name only when two *different* branches own
      # it; the same branch reusing a name across its own sequential steps
      # (last write wins) is normal and not a race.
      def validate_unique_capture_output!(step, branches)
        duplicates = capture_output_owners(branches).select { |_name, owners| owners.length > 1 }.keys
        return if duplicates.empty?

        raise EngineError, "Parallel step '#{step.desc}': duplicate capture_output variable name(s) " \
                           "across branches: #{duplicates.join(', ')}"
      end

      # Maps each capture_output name to the set of branches that use it.
      def capture_output_owners(branches)
        owners_by_name = Hash.new { |hash, name| hash[name] = Set.new }
        branches.each do |branch_name, branch_steps|
          branch_steps.filter_map(&:capture_output).each { |name| owners_by_name[name] << branch_name }
        end
        owners_by_name
      end

      def execute_test_steps(test, result)
        return dynamic_impl_for(test).execute_test_steps(test, result) if test.dynamic

        test.test_steps.each_with_index { |step, index| execute_test_step(step, index, result[:steps]) }
      end

      # Boots the VM into the state this test needs, if any. With neither
      # field set, nothing happens and the VM stays as-is.
      def ensure_boot_state!(test)
        if test.clean_boot && test.boot_from_snapshot_tag
          raise EngineError, "#{test.name}: clean_boot and boot_from_snapshot_tag are mutually exclusive"
        end

        client = @clients.first
        if test.clean_boot
          client.reboot_clean
        elsif test.boot_from_snapshot_tag
          ensure_tag_known!(test.boot_from_snapshot_tag, test.name)
          client.reboot_from_snapshot(test.boot_from_snapshot_tag)
        end
      end

      # A tag can only be used once the test that saved it (save_snapshot_as) has run.
      def ensure_tag_known!(tag, test_name)
        return if @created_tags.include?(tag)

        raise EngineError, "#{test_name}: boot_from_snapshot_tag references unknown tag '#{tag}' " \
                           '(the test that creates it via save_snapshot_as must run earlier in the suite)'
      end

      def save_snapshot_if_needed(test)
        tag = test.save_snapshot_as
        return unless tag

        if @created_tags.include?(tag)
          raise EngineError, "#{test.name}: snapshot tag '#{tag}' was already created by an earlier test"
        end

        @clients.first.save_snapshot(tag)
        @created_tags << tag
      end

      def run_step(step, step_result, desc)
        execution = @step_handler.execute_step(step)
        step_result[:status] = execution.status
        step_result[:error] = execution.error if execution.error
        if execution.status == 'passed'
          @logger.info("  PASS: #{desc}")
        elsif step.ignore_errors
          @logger.warn("  FAIL (ignored): #{desc} - #{execution.error}")
        else
          @logger.error("  FAIL: #{desc} - #{execution.error}")
        end
        execution
      rescue StandardError => e
        step_result[:status] = 'failed'
        step_result[:error] = e.message
        @logger.error("  FAIL: #{desc} - #{e.message}")
        raise
      ensure
        branch_results = @step_handler.last_branch_results
        step_result[:branches] = branch_results if branch_results
      end

      def log_section(title)
        @logger.info('=' * 80)
        @logger.info(title)
        @logger.info('=' * 80)
      end

      def run_pre_test_commands(test)
        return dynamic_impl_for(test).run_pre_test_commands(test) if test.dynamic
        return if test.pre_test_commands.empty?

        @logger.info('Running pre-test commands...')
        desc = nil
        test.pre_test_commands.each do |step|
          desc = @context.substitute_variables(step.desc)
          @step_handler.execute_step(step)
        rescue StandardError => e
          @logger.error("  FAIL: Pre-test command failed (#{desc}): #{e.message}")
          raise
        end
      end

      def run_cleanup(test)
        return run_dynamic_cleanup(test) if test.dynamic
        return if test.cleanup.empty?

        @logger.info('Running cleanup steps...')
        test.cleanup.each do |step|
          @step_handler.execute_step(step)
        rescue StandardError => e
          @logger.warn("Cleanup step failed (ignoring): #{e.message}")
        end
      end

      def run_dynamic_cleanup(test)
        @logger.info('Running dynamic test cleanup...')
        dynamic_impl_for(test).run_cleanup(test)
      rescue StandardError => e
        @logger.warn("Dynamic cleanup failed (ignoring): #{e.message}")
      end

      def dynamic_impl_for(test)
        @dynamic_impls ||= {}
        @dynamic_impls[test.name] ||= TestLoader.load_dynamic_test_class(test).new(self)
      end

      def collect_memory_dumps(test_name)
        id = test_name.gsub(/\W/, '_')
        MemoryDumpCollector.new(@tools, @machine_names, @project.workspace_path, @logger).collect(id)
      end

      def extension_commands_for(test_name, type)
        @extension_test_regexes ||= {}
        @extensions.flat_map(&:tests_config).select do |config|
          regex = (@extension_test_regexes[config] ||= Regexp.union(config.tests.map { Regexp.new(_1) }))
          regex.match?(test_name)
        end.flat_map(&type)
      end

      # Suite-declared known issues matching this test name and the current
      # platform. An empty `platforms` list on the entry matches every platform.
      def matching_known_issues(test_name)
        @known_issues.select do |known_issue|
          regex = Regexp.union(known_issue.tests.map { Regexp.new(_1) })
          regex.match?(test_name) &&
            (known_issue.platforms.empty? || known_issue.platforms.include?(@platform_name))
        end
      end

      def apply_known_issue_if_failed(test_name, result)
        return unless result[:status] == 'failed'

        known_issue = matching_known_issues(test_name).first
        return unless known_issue

        @logger.info("Test '#{test_name}' failed but has a known issue: #{known_issue.reason}")
        result[:known_issue] = known_issue.reason
      end

      def run_extension_pre_test_commands(test_name)
        cmds = extension_commands_for(test_name, :pre_test_commands)
        return if cmds.empty?

        @logger.info('Running extension pre-test commands...')
        desc = nil
        cmds.each_with_index do |step, index|
          desc = @context.substitute_variables("[Extension pre-test step #{index + 1}] #{step.desc}")
          @step_handler.execute_step(step)
        rescue StandardError => e
          @logger.error("  FAIL: Extension pre-test command failed (#{desc}): #{e.message}")
          raise
        end
      end

      def run_extension_post_test_commands(test_name)
        cmds = extension_commands_for(test_name, :post_test_commands)
        return if cmds.empty?

        @logger.info('Running extension post-test commands...')
        desc = nil
        cmds.each_with_index do |step, index|
          desc = @context.substitute_variables("[Extension post-test step #{index + 1}] #{step.desc}")
          @step_handler.execute_step(step)
        rescue StandardError => e
          @logger.error("  FAIL: Extension post-test command failed (#{desc}): #{e.message}")
          raise
        end
      end
    end
  end
end
