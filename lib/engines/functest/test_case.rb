# typed: strict
# frozen_string_literal: true

module AutoHCK
  module Functest
    # A single test case loaded from a JSON file
    class TestCase < T::Struct
      extend T::Sig
      extend Models::JsonHelper

      const :name, String
      const :display_name, T.nilable(String)
      const :description, T.nilable(String)
      const :test_system_ref, T.nilable(String)
      const :timeout, T.nilable(Integer)
      const :extra_software, T::Array[String], default: []
      const :attach_devices, T::Array[String], default: []
      const :pre_test_commands, T::Array[Models::CommandInfo], default: []
      const :cycles, Integer, default: 1
      # Empty for dynamic tests; JSON-driven cases still supply steps.
      prop :test_steps, T::Array[Models::CommandInfo], default: []
      const :cleanup, T::Array[Models::CommandInfo], default: []

      # Client ids (e.g. 1, 2) this test case needs booted, by position in
      # the platform JSON's clients map.
      const :clients, T::Array[Integer], default: [1]

      # Which VM state to start this test from. Leave both unset to keep
      # using whatever VM is already running. Can't set both at once.
      const :clean_boot, T::Boolean, default: false
      const :boot_from_snapshot_tag, T.nilable(String)

      # After the test passes, save the VM's disk as a snapshot that other
      # tests can start from via boot_from_snapshot_tag.
      const :save_snapshot_as, T.nilable(String)

      # When true, AutoHCK loads the sibling .rb (see dynamic_path) and
      # delegates pre/steps/cleanup to a DynamicTest subclass. Snapshots,
      # client scoping, and ordering stay under TestExecutor control.
      const :dynamic, T::Boolean, default: false
      # Absolute path to the Ruby implementation; set by TestLoader, not JSON.
      const :dynamic_path, T.nilable(String)

      sig { returns(String) }
      def safe_name
        name.gsub(/[^\w\-.]/, '_').gsub(/(^_|_$)/, '')
      end

      sig { returns(TestCase) }
      def deep_dup
        TestCase.from_hash(serialize)
      end

      sig { void }
      def add_auto_index
        pre_test_commands.each_with_index do |step, index|
          step.desc = "[Pre-test step #{index + 1}] #{step.desc}"
        end

        test_steps.each_with_index do |step, index|
          step.desc = "[Step #{index + 1}] #{step.desc}"
          parallel = step.parallel
          label_branch_steps(parallel, "Step #{index + 1}") if parallel
        end
      end

      sig { void }
      def apply_cycles_to_steps
        return if cycles <= 1

        new_test_steps = []
        cycles.times do |cycle|
          test_steps.each do |step|
            new_step = step.deep_dup
            new_step.desc = "[Cycle #{cycle + 1}] #{step.desc}"
            parallel = new_step.parallel
            prefix_branch_steps(parallel, "Cycle #{cycle + 1}") if parallel
            new_test_steps << new_step
          end
        end

        self.test_steps = new_test_steps
      end

      private

      # Labels parallel sub-steps with the step's own label plus branch name
      # and position, e.g. "[Step 4][guest_client #1] ...".
      sig { params(parallel: Models::ParallelBlock, step_label: String).void }
      def label_branch_steps(parallel, step_label)
        parallel.branches.each do |branch_name, branch_steps|
          branch_steps.each_with_index do |sub_step, sub_index|
            sub_step.desc = "[#{step_label}][#{branch_name} ##{sub_index + 1}] #{sub_step.desc}"
          end
        end
      end

      # Prepends the cycle label to already-labeled parallel sub-steps.
      sig { params(parallel: Models::ParallelBlock, label: String).void }
      def prefix_branch_steps(parallel, label)
        parallel.branches.each_value do |branch_steps|
          branch_steps.each { |sub_step| sub_step.desc = "[#{label}] #{sub_step.desc}" }
        end
      end
    end
  end
end
