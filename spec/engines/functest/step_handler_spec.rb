# frozen_string_literal: true

require_relative '../../../lib/all'
require_relative '../../../lib/engines/functest/test_context'
require_relative '../../../lib/engines/functest/step_handler'

describe AutoHCK::Functest::StepHandler do
  let(:logger) { MonoLogger.new(File::NULL) }
  let(:project) { instance_double(AutoHCK::Project, logger: logger) }
  let(:context) { AutoHCK::Functest::TestContext.new(project, {}) }
  let(:command_execution_manager) do
    instance_double(
      AutoHCK::CommandExecutionManager,
      primary_machine: 'client1',
      execute: outputs
    )
  end
  let(:outputs) do
    {
      desc: 'query',
      qmp_result: { 'client1' => { 'status' => 'running' } },
      guest_outputs: { 'client1' => "guest says hi\n" },
      host_output: "host says hi\n"
    }
  end
  let(:handler) do
    described_class.new(project, command_execution_manager, context, default_timeout: 30)
  end

  def qmp_step
    AutoHCK::Models::CommandInfo.new(
      desc: 'QMP: query-status',
      qmp_command: AutoHCK::Models::QmpCommandConfig.new(execute: 'query-status'),
      timeout: 10
    )
  end

  it 'returns a StepExecution carrying CEM outputs' do
    execution = handler.execute_step(qmp_step)

    expect(execution).to be_a(AutoHCK::Functest::StepExecution)
    expect(execution.status).to eq('passed')
    expect(execution.qmp).to eq({ 'status' => 'running' })
    expect(execution.guest_output).to eq("guest says hi\n")
    expect(execution.host_output).to eq("host says hi\n")
    expect(execution.outputs).to eq(outputs)
  end

  it 'still applies expected_output_contains through the normal path' do
    step = AutoHCK::Models::CommandInfo.new(
      desc: 'guest check',
      guest_run: 'Write-Output hi',
      expected_output_contains: 'missing'
    )

    # handle_step_error re-raises the message string (RuntimeError), matching
    # the longstanding StepHandler contract.
    expect { handler.execute_step(step) }.to raise_error(RuntimeError, /expected to contain/)
  end

  it 'does not raise when ignore_errors is set' do
    allow(command_execution_manager).to receive(:execute).and_raise(AutoHCK::EngineError, 'boom')
    step = AutoHCK::Models::CommandInfo.new(
      desc: 'optional',
      host_run: 'false',
      ignore_errors: true
    )

    execution = handler.execute_step(step)
    expect(execution.status).to eq('failed')
    expect(execution.error).to eq('boom')
  end
end
