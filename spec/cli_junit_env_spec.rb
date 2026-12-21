# frozen_string_literal: true

require_relative '../lib/all'
require_relative '../lib/cli'
require_relative '../lib/junit'

describe AutoHCK::CliTestOptions do
  subject(:options) { described_class.new }

  describe '#apply_junit_env' do
    it 'starts from the historical invocation property names' do
      expect(options.junit_env).to eq(
        'fmf_node' => 'TMT_TEST_NAME',
        'tmt_job_id' => 'TMT_JOB_ID',
        'testing_farm_request_id' => 'TESTING_FARM_REQUEST_ID'
      )
    end

    it 'records an environment variable under its own name' do
      options.apply_junit_env('BUILD_URL')

      expect(options.junit_env['build_url']).to eq('BUILD_URL')
    end

    it 'records an environment variable under a chosen property name' do
      options.apply_junit_env('request=TESTING_FARM_REQUEST_ID')

      expect(options.junit_env['request']).to eq('TESTING_FARM_REQUEST_ID')
    end

    it 'raises on an empty name' do
      expect { options.apply_junit_env('=TESTING_FARM_REQUEST_ID') }
        .to raise_error(AutoHCK::AutoHCKError, /Invalid --junit-env/)
      expect { options.apply_junit_env('request=') }
        .to raise_error(AutoHCK::AutoHCKError, /Invalid --junit-env/)
    end
  end
end

describe AutoHCK::CLI do
  it 'accepts repeated --junit-env options' do
    cli = described_class.new
    cli.parse(['functest', '--junit-env', 'BUILD_URL', '--junit-env', 'request=CI_REQUEST'])

    expect(cli.test.junit_env).to include(
      'build_url' => 'BUILD_URL',
      'request' => 'CI_REQUEST',
      'fmf_node' => 'TMT_TEST_NAME'
    )
  end

  it 'captures the full command line at parse time' do
    cli = described_class.new
    argv = ['functest', '-p', 'Win2025x64', '--category', 'dummy']
    cli.parse(argv)

    expect(cli.command_line).to eq(Shellwords.join([$PROGRAM_NAME, *argv]))
  end
end

describe AutoHCK::JUnit do
  subject(:junit) { described_class.allocate }

  let(:test_options) { AutoHCK::CliTestOptions.new }
  let(:cli) { instance_double(AutoHCK::CLI, test: test_options, command_line: nil) }
  let(:project) { instance_double(AutoHCK::Project, options: cli) }

  before { junit.instance_variable_set(:@project, project) }

  around do |example|
    keys = %w[TMT_TEST_NAME TMT_JOB_ID TESTING_FARM_REQUEST_ID BUILD_URL]
    saved = keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    keys.each { |key| ENV.delete(key) }
    example.run
  ensure
    saved.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  it 'keeps the current default properties and omits unset variables' do
    ENV['TMT_TEST_NAME'] = '/plan/test'
    ENV['TESTING_FARM_REQUEST_ID'] = 'req-1'

    expect(junit.invocation_properties).to eq(
      'fmf_node' => '/plan/test',
      'testing_farm_request_id' => 'req-1'
    )
  end

  it 'includes extra environment variables selected on the CLI' do
    test_options.apply_junit_env('BUILD_URL')
    ENV['BUILD_URL'] = 'https://ci.example/build/1'

    expect(junit.invocation_properties['build_url']).to eq('https://ci.example/build/1')
  end

  it 'includes the full CLI command line when captured' do
    allow(cli).to receive(:command_line).and_return("#{$PROGRAM_NAME} functest -p Win2025x64")

    expect(junit.invocation_properties['cli']).to eq("#{$PROGRAM_NAME} functest -p Win2025x64")
  end
end
