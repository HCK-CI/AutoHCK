# frozen_string_literal: true

module AutoHCK
  module Functest
    extend AutoloadExtension

    autoload_relative :DynamicTest, 'dynamic_test'
    autoload_relative :DynamicTests, 'dynamic_test'
    # Needed so rescue TestSkipped in TestExecutor does not raise NameError
    # on ordinary failures when no dynamic test has been loaded yet.
    autoload_relative :TestSkipped, 'dynamic_test'
    autoload_relative :KnownIssue, 'known_issue'
    autoload_relative :StepExecution, 'step_handler'
    autoload_relative :StepHandler, 'step_handler'
    autoload_relative :Suite, 'suite'
    autoload_relative :TestCase, 'test_case'
  end
end
