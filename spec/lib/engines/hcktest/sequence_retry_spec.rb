# frozen_string_literal: true

require_relative '../../../../lib/all'

describe AutoHCK::Playlist, '#reorder_sequence_tests' do
  let(:svvp) { AutoHCK::Models::SVVPConfig.from_json_file(AutoHCK::HCKTest::SVVP_JSON) }
  let(:first) { 'LoadGen Server Stress - Run First - Set Machine Policies' }
  let(:start) { 'LoadGen Server Stress - Start Test for Server' }
  let(:last) { 'LoadGen Server Stress - Run Last - Reset Machine Policies' }
  let(:playlist) { described_class.allocate }
  let(:engine) { double(target: { 'sequence_test_names' => svvp.sequence_test_names }) }

  def build_tests(names)
    names.map do |name|
      AutoHCK::Models::HLK::Test.from_hash('name' => name, 'id' => name, 'testtype' => 'Automated',
        'estimatedruntime' => '00:01:00', 'requiresspecialconfiguration' => 'False',
        'requiressupplementalcontent' => 'False', 'scheduleoptions' => [], 'status' => 'NotRun',
        'executionstate' => 'NotRunning')
    end
  end

  before do
    playlist.instance_variable_set(:@project, double(engine: engine))
  end

  it 'moves the LoadGen jobs to the end in the configured order' do
    playlist.instance_variable_set(:@tests, build_tests([last, 'ordinary', start, first]))

    expect(svvp.sequence_test_names).to eq([first, start, last])
    expect(playlist.reorder_sequence_tests.map(&:name)).to eq(['ordinary', first, start, last])
  end

  it 'skips automatic retries for each configured LoadGen job' do
    tests = AutoHCK::HCKTest::Tests.allocate
    tests.instance_variable_set(:@client, double(kit: 'HLK2025'))
    allow(tests).to receive(:all_tests_configs).and_return(svvp.tests_config)

    [first, start, last].each { |name| expect(tests.test_skip_retry?(name)).to be(true) }
  end

  it 'enables the sequence only on SVVP platforms with a DC' do
    hcktest = AutoHCK::HCKTest.allocate
    platform = double(domain_controller: nil)
    project = double(engine_platform: platform, options: double(test: double(svvp: true)))
    hcktest.instance_variable_set(:@project, project)
    hcktest.instance_variable_set(:@svvp_info, svvp)
    hcktest.instance_variable_set(:@platform_clients, double(primary_entry: { 'name' => 'CL1' }))

    expect(hcktest.target['reject_test_names']).to include(first, start, last)
    expect(hcktest.target['sequence_test_names'] & [first, start, last]).to be_empty
    allow(platform).to receive(:domain_controller).and_return(double)
    expect(hcktest.target['reject_test_names'] & [first, start, last]).to be_empty
    expect(hcktest.target['reject_test_names']).to include('Profile Interrupt Test')
    expect(hcktest.target['sequence_test_names']).to eq([first, start, last])
  end

  describe 'queue parameters' do
    let(:tests) { AutoHCK::HCKTest::Tests.allocate }
    let(:hcktest) { AutoHCK::HCKTest.allocate }

    before do
      tests.instance_variable_set(:@project, double(engine: hcktest))
      tests.instance_variable_set(:@client, double(kit: 'HLK2025'))
      allow(tests).to receive(:all_tests_configs).and_return(svvp.tests_config)
    end

    it 'resolves the configured LLU placeholders only for Set Machine Policies' do
      controller = AutoHCK::Models::DomainController.new(name: 'SVVP-DC', domain: 'svvp.test')
      password = "test'OBrien@domain_name@"
      project = double(engine_platform: double(domain_controller: controller), config: { 'domain_password' => password })
      hcktest.instance_variable_set(:@domain_account, AutoHCK::HCKTest::DomainAccount.new(project))

      expect(tests.test_parameters(first)).to eq(
        'DomainName_LLU' => 'svvp.test', 'UserName_LLU' => 'Administrator', 'Password_LLU' => password
      )
      expect(tests.test_parameters(start)).to be_empty
      expect(tests.test_parameters(last)).to be_empty
    end

    it 'passes literal Debug Capability parameters without a domain session' do
      expect(tests.test_parameters('Debug Capability Test (Logo)')).to eq(
        'NetHostIP' => '192.168.102.3', 'BusParams' => '2.0.0'
      )
    end

    it 'reports a configuration error when a domain value cannot be resolved' do
      expect { tests.test_parameters(first) }.to raise_error(AutoHCK::InvalidConfigFile, /requires an active domain session/)
    end
  end
end
