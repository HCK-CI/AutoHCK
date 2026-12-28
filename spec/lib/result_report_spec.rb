# frozen_string_literal: true

require 'tmpdir'
require_relative '../../lib/all'

describe AutoHCK::ResultReport do
  let(:models) { AutoHCK::Models }
  let(:known_issue) { 'Known issue on this platform' }
  let(:engine) { double('engine', test_steps: test_steps, clients_system_info: {}) }
  let(:options) { double('options', test: double('test options', reject_report_sections: [])) }
  let(:project) do
    double('project', engine: engine, logger: Logger.new(File::NULL), engine_tag: 'test-run', status: :passed,
                      whiteboard: nil, options: options, setup_manager: nil, result_uploader: double('uploader', url: nil))
  end

  def generate_report
    Dir.mktmpdir do |dir|
      html_path = File.join(dir, 'results.html')
      yaml_path = File.join(dir, 'results.yaml')
      described_class.new(project).generate(html_path, yaml_path)
      [File.read(html_path), YAML.unsafe_load_file(yaml_path)]
    end
  end

  def chart_counts(html)
    html[/datasets: \[\{\s*data: \[([^\]]+)\]/, 1].scan(/-?\d+/).map(&:to_i)
  end

  def table_row(html, name)
    html.scan(/<tr class="[^"]+">.*?<\/tr>/m).find { |row| row.include?(%[title="#{name}"]) }
  end

  shared_examples 'a report with an errata-covered failure' do
    it 'puts the failure in the errata bucket and preserves its raw details' do
      html, yaml = generate_report

      expect(table_row(html, 'known failure')).to include('table-info', '<td>Passed (with errata)</td>')
      expect(chart_counts(html)).to eq([0, 0, 0, 1, 0]) # Skipped, Failed, Passed, Passed (with errata), NotRun
      expect(yaml.fetch('test_stats')).to eq(
        'passed' => 0, 'passed_with_errata' => 1, 'failed' => 0, 'inqueue' => 0, 'skipped' => 0
      )
      result = yaml.fetch('test_steps').first
      expect(result.status.to_s).to eq('Failed')
      expect(result.last_result).to eq(raw_result)
      expect(result.errata).to eq(known_issue)
    end
  end

  context 'with a FuncTest result' do
    let(:raw_result) do
      { name: 'known failure', status: 'failed', duration: 5, error: 'Timed out', known_issue: known_issue }
    end
    let(:test_steps) { [models::TestResult.from_functest(raw_result)] }

    include_examples 'a report with an errata-covered failure'
  end

  context 'with HCKTest results' do
    let(:raw_result) { { 'name' => 'known failure', 'status' => 'Failed', 'error' => 'Test assertion failed' } }
    let(:test_steps) { [hlk_result('known failure', 'Failed', last_result: raw_result, errata: known_issue)] }

    def hlk_result(name, status, executionstate: 'NotRunning', **attributes)
      test = models::HLK::Test.new(
        name: name, id: name, testtype: models::HLK::TestType::Automated,
        estimatedruntime: '00:00:05', requiresspecialconfiguration: '', requiressupplementalcontent: '',
        scheduleoptions: [], status: models::HLK::TestResultStatus.deserialize(status),
        executionstate: models::HLK::ExecutionState.deserialize(executionstate), **attributes
      )
      models::TestResult.from_hlk_test(test)
    end

    include_examples 'a report with an errata-covered failure'

    it 'reports the current state when HLK still carries data from the previous attempt' do
      test_steps.push(
        hlk_result('queued retry', 'Failed', executionstate: 'InQueue', errata: known_issue),
        hlk_result('running retry', 'Failed', executionstate: 'Running', errata: known_issue),
        hlk_result('passed retry', 'Passed', errata: known_issue),
        hlk_result('rejected test', 'Failed', is_skipped: true, errata: known_issue),
        hlk_result('unexpected failure', 'Failed')
      )

      html, yaml = generate_report

      expect(table_row(html, 'queued retry')).to include('table-secondary', '<td>InQueue</td>')
      expect(table_row(html, 'running retry')).to include('table-secondary', '<td>Running</td>')
      expect(table_row(html, 'passed retry')).to include('table-success', '<td>Passed</td>')
      expect(table_row(html, 'rejected test')).to include('table-warning', '<td>Skipped</td>')
      expect(table_row(html, 'unexpected failure')).to include('table-danger', '<td>Failed</td>')
      expect(chart_counts(html)).to eq([1, 1, 1, 1, 2])
      expect(yaml.fetch('test_stats')).to eq(
        'passed' => 1, 'passed_with_errata' => 1, 'failed' => 1, 'inqueue' => 2, 'skipped' => 1
      )
    end
  end
end
