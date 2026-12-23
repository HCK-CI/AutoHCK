# frozen_string_literal: true

require_relative '../../../lib/all'
require_relative '../../../lib/engines/functest/test_case'
require_relative '../../../lib/engines/functest/test_context'
require_relative '../../../lib/engines/functest/step_handler'
require_relative '../../../lib/engines/functest/parallel_branch_runner'
require_relative '../../../lib/engines/functest/test_executor'
require 'tmpdir'

describe AutoHCK::Functest::TestExecutor do
  let(:logger) { MonoLogger.new(File::NULL) }
  let(:test_options) { double('test_options', platform: 'Win2025x64') }
  let(:options) { double('options', test: test_options) }
  let(:workspace_path) { Dir.mktmpdir('functest_ws') }
  let(:result_uploader) { instance_double(AutoHCK::ResultUploader, upload_file: true, update_file_content: true) }
  let(:project) do
    instance_double(
      AutoHCK::Project,
      logger: logger,
      options: options,
      workspace_path: workspace_path,
      result_uploader: result_uploader,
      generate_result_report: nil,
      generate_junit: nil,
      update_test_stats: nil
    )
  end
  let(:client) do
    instance_double(
      AutoHCK::FunctestClient,
      name: 'client1',
      replacement_map: {},
      reboot_clean: nil,
      reboot_from_snapshot: nil,
      save_snapshot: nil
    )
  end
  let(:tools) { instance_double(AutoHCK::FunctestTools) }
  let(:command_execution_manager) do
    instance_double(
      AutoHCK::CommandExecutionManager,
      scope_to_test: nil,
      primary_machine: 'client1'
    )
  end
  let(:engine) do
    instance_double(
      AutoHCK::FunctestEngine,
      project: project,
      extensions: [],
      suite: nil,
      default_timeout: 30
    )
  end
  let(:run_context) do
    described_class::RunContext.new(
      clients: [client],
      tools: tools,
      command_execution_manager: command_execution_manager
    )
  end
  let(:executor) { described_class.new(engine, run_context) }

  after do
    FileUtils.remove_entry(workspace_path) if Dir.exist?(workspace_path)
  end

  describe 'per-test result uploads' do
    let(:test) { AutoHCK::Functest::TestCase.new(name: 'NMI BSOD') }
    let(:result_name) { 'Result_NMI_BSOD.json' }
    let(:result_path) { File.join(workspace_path, result_name) }
    let(:dump_path) { nil }

    before do
      collector = instance_double(AutoHCK::MemoryDumpCollector, collect: dump_path)
      allow(AutoHCK::MemoryDumpCollector).to receive(:new).and_return(collector)
    end

    it 'uploads only the result JSON when no minidump was collected' do
      executor.execute_test(test)

      expect(result_uploader).to have_received(:upload_file).with(result_path, result_name)
      expect(result_uploader).to have_received(:upload_file).once
    end

    context 'when a minidump was collected' do
      let(:dump_path) { File.join(workspace_path, 'memory_dump_NMI_BSOD.zip') }

      it 'uploads the minidump ZIP alongside the result JSON' do
        executor.execute_test(test)

        expect(result_uploader).to have_received(:upload_file).with(result_path, result_name).ordered
        expect(result_uploader).to have_received(:upload_file).with(dump_path, 'Minidump_NMI_BSOD.zip').ordered
        expect(JSON.parse(File.read(result_path))).to include('dump_path' => dump_path)
      end
    end
  end

  it 'records failed steps before re-raising' do
    allow(command_execution_manager).to receive(:execute)
      .and_raise(AutoHCK::EngineError, 'qmp blew up')

    steps = []
    step = AutoHCK::Models::CommandInfo.new(
      desc: 'QMP: query-status',
      qmp_command: AutoHCK::Models::QmpCommandConfig.new(execute: 'query-status')
    )

    expect { executor.execute_test_step(step, 0, steps) }.to raise_error(RuntimeError, /qmp blew up/)
    expect(steps.length).to eq(1)
    expect(steps.first[:index]).to eq(0)
    expect(steps.first[:status]).to eq('failed')
    expect(steps.first[:error]).to match(/qmp blew up/)
    expect(steps.first[:duration]).to be >= 0
  end

  it 'records ignored failures without raising' do
    allow(command_execution_manager).to receive(:execute)
      .and_raise(AutoHCK::EngineError, 'optional failed')

    steps = []
    step = AutoHCK::Models::CommandInfo.new(
      desc: 'optional host check',
      host_run: 'false',
      ignore_errors: true
    )

    execution = executor.execute_test_step(step, 0, steps)
    expect(execution.status).to eq('failed')
    expect(steps.first[:status]).to eq('failed')
    expect(steps.first[:error]).to eq('optional failed')
  end
end
