# frozen_string_literal: true

require_relative '../../../lib/all'

describe AutoHCK::Github do
  let(:github) { described_class.new('org/repo', Logger.new(File::NULL), nil, 'test', 'commit') }
  let(:stats) { { 'current' => nil, 'inqueue' => 0, 'passed' => 1, 'failed' => 1 } }

  before { allow(github).to receive(:create_status) }

  it 'includes errata-covered outcomes with the original FuncTest progress key' do
    github.update(stats.merge('passed_with_known_issue' => 1))

    expect(github).to have_received(:create_status).with('failure', /1 tests failed out\s+of 3 tests/, nil)
  end

  it 'counts the errata bucket once when both keys are supplied' do
    github.update(stats.merge('passed_with_errata' => 1, 'passed_with_known_issue' => 2))

    expect(github).to have_received(:create_status).with('failure', /1 tests failed out\s+of 3 tests/, nil)
  end
end
