# frozen_string_literal: true

require_relative '../../../../lib/all'

describe AutoHCK::HCKTest, 'session phases' do
  let(:engine) { described_class.allocate }
  let(:tests) { instance_double(AutoHCK::HCKTest::Tests) }
  let(:failure) { AutoHCK::EngineError.new('basic phase failed') }

  before do
    engine.instance_variable_set(:@project, double(logger: double(error: nil)))
    engine.instance_variable_set(:@tests, tests)
  end

  [false, true].each do |domain|
    it "preserves the first failure and attempts export with domain mode #{domain}" do
      allow(engine).to receive(:domain_mode?).and_return(domain)
      expect(engine).to receive(:run_tests_without_config).and_raise(failure)
      if domain
        expect(engine).not_to receive(:run_tests_with_config)
      else
        expect(engine).to receive(:run_tests_with_config)
      end
      expect(tests).to receive(:create_project_package)
      expect(tests).to receive(:update_tests_and_results)

      expect { engine.run_fresh_session }.to raise_error(failure)
    end
  end

  it 'keeps the setup failure when the domain session never reaches the HLK test phase' do
    engine.instance_variable_set(:@tests, nil)
    allow(engine).to receive(:domain_mode?).and_return(true)
    expect(engine).to receive(:run_tests_without_config).and_raise(failure)
    expect(engine).not_to receive(:run_tests_with_config)

    expect { engine.run_fresh_session }.to raise_error(failure)
  end
end

describe AutoHCK::HCKTest, '#run_clients_and_configure_setup' do
  let(:engine) { described_class.allocate }
  let(:test_options) { double(manual: false) }
  let(:project) { double(logger: double(warn: nil, info: nil), options: double(test: test_options)) }
  let(:failure) { AutoHCK::HCKTest::DomainPreparation::PreparationError.new('domain join failed') }

  before { engine.instance_variable_set(:@project, project) }

  it 'keeps domain overlays and closes clients after a single failed setup attempt' do
    studio = double(tools: nil)
    client = double(close: nil)
    preparation = instance_double(AutoHCK::HCKTest::DomainPreparation)
    engine.instance_variable_set(:@studio, studio)
    engine.instance_variable_set(:@clients, { 'CL1' => client })
    allow(engine).to receive(:domain_mode?).and_return(true)
    allow(AutoHCK::HCKTest::DomainPreparation).to receive(:new).and_return(preparation)
    expect(engine).to receive(:run_clients).once { |scope, _options| scope << client }
    expect(studio).to receive(:keep_snapshot).ordered
    expect(client).to receive(:keep_snapshot).ordered
    expect(preparation).to receive(:configure).with(studio, allow_join: true, wait_for_pool: true).ordered.and_raise(failure)

    AutoHCK::ResourceScope.open do |scope|
      expect { engine.run_clients_and_configure_setup(scope) }.to raise_error(failure)
      expect(client).to have_received(:close).once
    end
  end

  it 'uses the existing setup retry limit for a platform without a domain controller' do
    engine.instance_variable_set(:@studio, double(tools: nil))
    allow(engine).to receive(:domain_mode?).and_return(false)
    allow(engine).to receive(:configure_setup_and_synchronize).and_raise(AutoHCK::EngineError, 'setup failed')
    expect(engine).to receive(:run_clients).exactly(described_class::AUTOHCK_RETRIES).times

    AutoHCK::ResourceScope.open do |scope|
      expect { engine.run_clients_and_configure_setup(scope) }.to raise_error(AutoHCK::EngineError, 'setup failed')
    end
  end
end

describe AutoHCK::HCKTest::Tests, '#update_tests_and_results' do
  it 'skips the result refresh for a manual setup with no HLK target' do
    tests = described_class.allocate
    expect(tests).not_to receive(:update_tests)

    tests.update_tests_and_results
  end
end

describe AutoHCK::HCKTest, 'starting a domain session' do
  let(:engine) { described_class.allocate }
  let(:manager) { instance_double(AutoHCK::QemuHCK, check_client_image_exist: true) }
  let(:platform) do
    AutoHCK::Models::HLKPlatform.from_json_file('lib/engines/hcktest/platforms/Win2025x64_gui_svvp.json')
  end
  let(:project) do
    double(engine_platform: platform, setup_manager: manager, restored?: false,
           options: double(test: double(svvp: true, enable_vbs: false)),
           config: { 'windows_username' => 'Administrator', 'windows_password' => 'test-local',
                     'domain_password' => 'test-domain' })
  end

  before { engine.instance_variable_set(:@project, project) }

  it 'starts the DC before Studio and verifies client images for a new SVVP session' do
    expect(manager).to receive(:run_domain_controller).ordered
    expect(engine).to receive(:run_studio).ordered do
      engine.instance_variable_set(:@studio, double(up?: true))
    end
    expect(engine).to receive(:run_fresh_session).ordered

    engine.auto_run
    expect(manager).to have_received(:check_client_image_exist).with('CL3')
  end

  it 'reports a missing CL3 image before starting the DC' do
    allow(manager).to receive(:check_client_image_exist).with('CL3').and_return(false)
    expect(manager).not_to receive(:run_domain_controller)

    expect { engine.auto_run }.to raise_error(AutoHCK::InvalidConfigFile, /CL3.*Run HCKInstall/)
  end
end
