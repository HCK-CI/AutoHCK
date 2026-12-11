# frozen_string_literal: true

module AutoHCK
  module Functest
    # Raised by DynamicTest#skip! so TestExecutor can mark the case skipped,
    # run cleanup, and continue the suite without counting a failure.
    class TestSkipped < EngineError; end

    # Path-bound registry of DynamicTest subclasses. Each dynamic case .rb
    # calls DynamicTests.register(__FILE__, SomeClass) so identically named
    # files under different directories cannot overwrite each other.
    module DynamicTests
      @factories = {}

      def self.register(path, klass)
        unless klass.is_a?(Class) && klass < DynamicTest
          raise InvalidConfigFile, "DynamicTests.register(#{path}) must receive a DynamicTest subclass"
        end

        @factories[File.expand_path(path)] = klass
      end

      def self.lookup(path)
        key = File.expand_path(path)
        klass = @factories[key]
        raise InvalidConfigFile, "No DynamicTests factory registered for #{path}" if klass.nil?

        unless klass.is_a?(Class) && klass < DynamicTest
          raise InvalidConfigFile, "DynamicTests factory for #{path} must be a DynamicTest subclass"
        end

        klass
      end
    end

    # Base class for Ruby-driven functest cases. JSON still supplies metadata
    # (name, clients, snapshots, timeout, …); when `"dynamic": true`, AutoHCK
    # loads the sibling .rb and delegates pre/steps/cleanup here.
    #
    # Subclasses receive the same runtime handles TestExecutor uses:
    # @project, @clients, @tools, @context, @command_execution_manager,
    # @step_handler, and @logger.
    class DynamicTest
      def initialize(executor)
        @project = executor.project
        @clients = executor.clients
        @tools = executor.tools
        @context = executor.context
        @command_execution_manager = executor.command_execution_manager
        @step_handler = executor.step_handler
        @logger = @project.logger
        @executor = executor
      end

      def run_pre_test_commands(_test); end

      def execute_test_steps(_test, _result)
        # EngineError (not Ruby's NotImplementedError) so run_test_steps'
        # StandardError handler can fail this case and continue the suite.
        raise EngineError, "#{self.class} must implement #execute_test_steps"
      end

      def run_cleanup(_test); end

      # Marks the current test skipped with +reason+, runs cleanup via the
      # executor, and continues the suite. Does not count as a failure.
      def skip!(reason)
        raise TestSkipped, reason
      end

      protected

      # Single execution path for dynamic cases: records the step first, then
      # runs through StepHandler (timeout, expected_output_*, ignore_errors,
      # capture_output). Returns a StepExecution with CEM outputs.
      def run_step(step, result)
        index = result[:steps].length
        @executor.execute_test_step(step, index, result[:steps])
      end

      def qmp_command(execute, arguments: nil, desc: nil, timeout: 30)
        Models::CommandInfo.new(
          desc: desc || "QMP: #{execute}",
          qmp_command: Models::QmpCommandConfig.new(execute: execute, arguments: arguments),
          timeout: timeout
        )
      end

      def guest_run(command, desc:, expected_output_contains: nil, timeout: 60)
        Models::CommandInfo.new(
          desc: desc,
          guest_run: command,
          expected_output_contains: expected_output_contains,
          timeout: timeout
        )
      end

      def primary_qmp_result(execution_or_outputs, step = nil)
        return execution_or_outputs.qmp if execution_or_outputs.respond_to?(:qmp)

        machine = @command_execution_manager.primary_machine(step)
        execution_or_outputs.fetch(:qmp_result).fetch(machine)
      end
    end
  end
end
