# frozen_string_literal: true

require_relative '../../../lib/all'
require_relative '../../../lib/engines/functest/test_case'
require_relative '../../../lib/engines/functest/test_context'
require_relative '../../../lib/engines/functest/step_handler'
require_relative '../../../lib/engines/functest/parallel_branch_runner'
require_relative '../../../lib/engines/functest/test_executor'
require_relative '../../../lib/resultuploaders/s3/s3'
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
    let(:collector) { instance_double(AutoHCK::MemoryDumpCollector, collect: dump_path) }

    before do
      allow(AutoHCK::MemoryDumpCollector).to receive(:new).and_return(collector)
    end

    it 'uploads only the result JSON when no dump was collected' do
      executor.execute_test(test)

      expect(result_uploader).to have_received(:upload_file).with(result_path, result_name)
      expect(result_uploader).to have_received(:upload_file).once
    end

    context 'when a dump was collected' do
      let(:dump_path) { File.join(workspace_path, 'memory_dump_NMI_BSOD.zip') }

      it 'uploads the memory dump ZIP alongside the result JSON' do
        executor.execute_test(test)

        expect(result_uploader).to have_received(:upload_file).with(result_path, result_name).ordered
        expect(result_uploader).to have_received(:upload_file).with(dump_path, 'MemoryDump_NMI_BSOD.zip').ordered
        expect(JSON.parse(File.read(result_path))).to include('dump_path' => dump_path)
        expect(File.read(File.join(workspace_path, 'logs.txt'))).to include(' (with Memory Dump)')
      end

      it 'finishes reporting and runs the next test after an S3 multipart upload failure' do
        object = instance_double(Aws::S3::Object, upload_file: true, put: nil)
        dump_object = instance_double(Aws::S3::Object)
        allow(dump_object).to receive(:upload_file).and_raise(Aws::S3::MultipartUploadError, 'multipart upload failed')
        bucket = instance_double(Aws::S3::Bucket, object: object)
        allow(bucket).to receive(:object).with('results/MemoryDump_NMI_BSOD.zip').and_return(dump_object)

        s3 = AutoHCK::S3.allocate
        s3.instance_variable_set(:@bucket, bucket)
        s3.instance_variable_set(:@path, 'results')
        s3.instance_variable_set(:@logger, logger)
        s3.instance_variable_set(:@filenames, [])
        allow(s3).to receive(:generate_index)

        uploader = AutoHCK::ResultUploader.allocate
        uploader.instance_variable_set(:@connected_uploaders, { 's3' => s3 })
        allow(project).to receive(:result_uploader).and_return(uploader)
        allow(logger).to receive(:warn).and_call_original
        allow(collector).to receive(:collect).with('follow_up').and_return(nil)
        next_test = AutoHCK::Functest::TestCase.new(name: 'follow_up')

        expect(executor.execute_tests([test, next_test])).to include(passed: 2, failed: 0)
        expect(logger).to have_received(:warn).with(/S3 upload_file error: .*multipart upload failed/)
        expect(File.read(File.join(workspace_path, 'logs.txt'))).to include('Passed: NMI BSOD', 'Passed: follow_up')
        expect(project).to have_received(:generate_junit).twice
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
