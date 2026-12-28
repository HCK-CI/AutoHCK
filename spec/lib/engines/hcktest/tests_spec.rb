# frozen_string_literal: true

require 'tmpdir'
require_relative '../../../../lib/all'

describe AutoHCK::HCKTest::Tests do
  let(:hlk) { AutoHCK::Models::HLK }
  let(:workspace_path) { Dir.mktmpdir('hcktest_ws') }
  let(:client) { instance_double(AutoHCK::HCKClient, name: 'client', kit: 'HLK2025') }
  let(:tools) { instance_double(AutoHCK::Tools, zip_test_result_logs: nil, exists_on_machine?: false) }
  let(:uploader) do
    instance_double(AutoHCK::ResultUploader, upload_file: true, delete_file: true, update_file_content: true)
  end
  let(:project) do
    instance_double(
      AutoHCK::Project,
      logger: Logger.new(File::NULL),
      engine: instance_double(AutoHCK::HCKTest, command_execution_manager: nil),
      engine_tag: 'test-run',
      project_replacement_map: AutoHCK::ReplacementMap.new,
      workspace_path: workspace_path,
      result_uploader: uploader,
      update_test_stats: nil,
      generate_result_report: nil,
      generate_junit: nil
    )
  end
  let(:runner) { described_class.new(client, project, { 'key' => 'target' }, tools) }
  let(:rejected) { hlk_test('rejected', 'NotRun', is_skipped: true) }

  before do
    allow(AutoHCK::Playlist).to receive(:new).and_return(instance_double(AutoHCK::Playlist, rejected_test: [rejected]))
  end

  after do
    FileUtils.remove_entry(workspace_path) if Dir.exist?(workspace_path)
  end

  def hlk_test(name, status, executionstate: 'NotRunning', **attributes)
    hlk::Test.new(
      name: name, id: name, testtype: hlk::TestType::Automated,
      estimatedruntime: '00:00:05', requiresspecialconfiguration: '', requiressupplementalcontent: '',
      scheduleoptions: [], status: hlk::TestResultStatus.deserialize(status),
      executionstate: hlk::ExecutionState.deserialize(executionstate), **attributes
    )
  end

  it 'counts skipped and queued tests together while tracking progress over selected tests' do
    selected = [
      hlk_test('passed', 'Passed'),
      hlk_test('queued', 'NotRun'),
      hlk_test('selected skipped', 'NotRun', is_skipped: true)
    ]
    runner.merge_tests_update(selected)

    expect(runner.tests_stats).to include(
      'passed' => 1, 'inqueue' => 1, 'skipped' => 2, 'currentcount' => 3, 'total' => 3
    )
  end

  it 'publishes the completed result once with errata and counts progress over selected tests' do
    covered = hlk_test('covered', 'Failed', ex_status: 'Hangs on at running state?')
    retrying = hlk_test('retrying', 'Failed', executionstate: 'Running', errata: 'Previous known issue',
                                          ex_status: 'Hangs on at running state?')
    runner.merge_tests_update([covered, retrying, hlk_test('uncovered', 'Failed')])
    allow(runner).to receive(:test_errata).with(covered.name).and_return('Known issue')
    raw_result = { 'name' => covered.name, 'status' => 'Failed', 'error' => 'Test assertion failed', 'instanceid' => '1' }

    runner.handle_finished_test_results([raw_result])

    expect(project).to have_received(:update_test_stats).with(
      'current' => retrying, 'passed' => 0, 'failed' => 1, 'passed_with_errata' => 1,
      'inqueue' => 1, 'skipped' => 1, 'currentcount' => 3, 'total' => 3
    ).once
    expect(uploader).to have_received(:update_file_content).with(anything, 'logs.txt').once
    log = File.read(File.join(workspace_path, 'logs.txt'))
    expect(log).to include('Passed (with errata): covered', 'Hangs on at running state?: retrying', 'Skipped: rejected')
    expect(covered).to be_failed
    expect(covered.last_result).to eq(raw_result)
    expect(JSON.parse(File.read(File.join(workspace_path, 'Result_1_covered.json')))).to eq(raw_result)
  end

  it 'uploads the summary for a completed result before a later result raises' do
    test = hlk_test('covered', 'Failed')
    runner.merge_tests_update([test])
    allow(runner).to receive(:test_errata).with(test.name).and_return('Known issue')
    raw_result = { 'name' => test.name, 'status' => 'Failed', 'instanceid' => '1' }
    missing_result = { 'name' => 'missing', 'status' => 'Passed', 'instanceid' => '2' }

    expect { runner.handle_finished_test_results([raw_result, missing_result]) }
      .to raise_error(RuntimeError, "Test not found for result: #{missing_result}")
    expect(uploader).to have_received(:update_file_content)
      .with(a_string_including('Passed (with errata): covered'), 'logs.txt').once
  end

  it 'clears the previous errata after a retry passes and counts the test as an ordinary pass' do
    test = hlk_test('retry', 'Failed', errata: 'Previous known issue')
    runner.merge_tests_update([test])
    runner.merge_tests_update([hlk_test('retry', 'Passed')])
    raw_result = { 'name' => test.name, 'status' => 'Passed', 'instanceid' => '2' }

    runner.handle_finished_test_results([raw_result])

    expect(test.errata).to be_nil
    expect(test.last_result).to eq(raw_result)
    expect(project).to have_received(:update_test_stats).with(
      'current' => nil, 'passed' => 1, 'passed_with_errata' => 0, 'failed' => 0,
      'inqueue' => 0, 'skipped' => 1, 'currentcount' => 2, 'total' => 1
    ).once
    expect(File.read(File.join(workspace_path, 'logs.txt'))).to include('Passed: retry')
  end

  it 'applies errata when the completed attempt fails and the aggregate status is Passed' do
    test = hlk_test('repeat', 'Passed')
    runner.merge_tests_update([test])
    allow(runner).to receive(:test_errata).with(test.name).and_return('Known issue')
    raw_result = { 'name' => test.name, 'status' => 'Failed', 'instanceid' => '2' }

    runner.handle_finished_test_results([raw_result])

    expect(test.errata).to eq('Known issue')
    expect(test).to be_passed
  end

  it 'clears errata when a retry passes and the aggregate status is Failed' do
    test = hlk_test('retry', 'Failed', errata: 'Previous known issue')
    runner.merge_tests_update([test])
    allow(runner).to receive(:test_errata).with(test.name).and_return('Previous known issue')
    raw_result = { 'name' => test.name, 'status' => 'Passed', 'instanceid' => '2' }

    runner.handle_finished_test_results([raw_result])

    expect(test.errata).to be_nil
    expect(test).to be_failed
  end
end
