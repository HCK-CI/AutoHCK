# frozen_string_literal: true

module AutoHCK
  module Functest
    module DynamicTests
      # Ruby rewrite of the QMP stop/cont pattern used by JSON cases such as
      # pvpanic/pvpanic_with_stop_continue, plus query-status checks that are
      # awkward to express as plain JSON expected-output rules.
      class VmPauseResume < DynamicTest
        def execute_test_steps(_test, result)
          assert_status!(result, 'running', 'before pause')

          run_step(qmp_command('stop', desc: 'QMP: stop (pause) the VM'), result)
          assert_status!(result, 'paused', 'while paused')

          run_step(qmp_command('cont', desc: 'QMP: cont (resume) the VM'), result)
          assert_status!(result, 'running', 'after resume')

          run_step(
            guest_run(
              "Write-Output 'PASS: guest alive after pause/resume'",
              desc: 'Verify guest is responsive after pause/resume',
              expected_output_contains: 'PASS:',
              timeout: 60
            ),
            result
          )
        end

        def run_cleanup(_test)
          return unless query_status_value == 'paused'

          @logger.warn('VM still paused after test; issuing QMP cont during cleanup')
          @step_handler.execute_step(qmp_command('cont', desc: 'QMP cleanup: resume VM'))
        rescue StandardError => e
          @logger.warn("vm_pause_resume cleanup could not resume VM: #{e.message}")
        end

        private

        def assert_status!(result, expected, label)
          step = qmp_command('query-status', desc: "QMP: query-status #{label}")
          status = status_from(run_step(step, result).qmp)
          return if status == expected

          raise EngineError, "Expected VM status '#{expected}' #{label}, got '#{status.inspect}'"
        end

        def query_status_value
          status_from(@step_handler.execute_step(qmp_command('query-status')).qmp)
        end

        def status_from(response)
          response.is_a?(Hash) ? response['status'] : response
        end
      end

      DynamicTests.register(__FILE__, VmPauseResume)
    end
  end
end
