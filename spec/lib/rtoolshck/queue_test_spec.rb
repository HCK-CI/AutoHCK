# frozen_string_literal: true

require_relative '../../../lib/all'

describe AutoHCK::RToolsHCK, '#queue_test' do
  let(:tools) { described_class.allocate }
  let(:ether) { instance_double(AutoHCK::Ether) }
  let(:args) { %w[test target project CL1 pool] }

  before do
    tools.instance_variable_set(:@json, true)
    tools.instance_variable_set(:@toolshck_ether, ether)
    allow(tools).to receive(:log_action_call)
  end

  it 'escapes apostrophes and non-ASCII for the Studio command channel' do
    expected = "-parameters '{\"LLU\":\"O''Brien\\u2019\"}'"
    expect(ether).to receive(:cmd).with(include(expected)).and_return('{"result":"Success"}')

    tools.queue_test(*args, nil, { 'LLU' => "O'Brien’" })
  end

  it 'reports the Studio failure message' do
    expect(ether).to receive(:cmd).with(include('BusParams'))
      .and_return('{"result":"Failure","message":"invalid bus"}')

    expect(tools.queue_test(*args, nil, { 'BusParams' => '2.0.0' }).fetch('message')).to eq('invalid bus')
  end
end
