# frozen_string_literal: true

require_relative '../../../../lib/all'

describe AutoHCK::HCKTest::DomainPreparation do
  let(:dc) do
    AutoHCK::Models::DomainController.new(name: 'SVVP-DC', domain: 'svvp.test')
  end
  let(:client) { double('client', name: 'CL1', winrm_addr: '192.168.100.2', winrm_port: 5985) }
  let(:platform) do
    double('platform', domain_controller: dc, clients: { 'c1' => client },
                       clients_options: AutoHCK::Models::HLKPlatformClientsOptions.new,
                       disable_credential_guard_for_domain_clients: true)
  end
  let(:config) do
    { 'domain_password' => 'domain-secret',
      'windows_username' => 'Administrator', 'windows_password' => 'local-secret' }
  end
  let(:logger) { double('logger', info: nil, debug: nil) }
  let(:test_options) { double('test options', enable_vbs: false) }
  let(:project) do
    double('project', engine_platform: platform, config: config, logger: logger,
                      options: double(test: test_options), restored?: false,
                      setup_manager: double(domain_controller_ip: '192.168.100.5'))
  end
  let(:runner) { double('DC runner', alive?: true) }
  let(:tools) { instance_double(AutoHCK::Tools, close: nil) }
  let(:preparation) { described_class.new(project, ['CL1'], runner, described_class.validate_configuration!(project)) }
  let(:events) { [] }

  before do
    allow(AutoHCK::Tools).to receive(:new).and_return(tools)
  end

  def stub_domain_scripts(preparation, events, member: false, lsa_cfg: nil, policy_cfg: nil, running: [0])
    state = { member: member, lsa_cfg: lsa_cfg, policy_cfg: policy_cfg, running: running }
    allow(preparation).to receive(:run_script) do |_machine, script, **_kwargs|
      events << script
      case script
      when 'dc_ready' then { 'ready' => true }
      when 'client_state'
        { 'name' => 'CL1', 'member' => state[:member], 'domain' => state[:member] ? 'svvp.test' : 'WORKGROUP' }
      when 'credential_guard_state'
        { 'name' => 'CL1', 'member' => state[:member], 'lsa_cfg' => state[:lsa_cfg],
          'policy_cfg' => state[:policy_cfg], 'services_configured' => state[:running],
          'services_running' => state[:running] }
      when 'disable_credential_guard'
        state[:lsa_cfg] = 0
        state[:policy_cfg] = 0
        { 'configured' => true }
      when 'join'
        state[:member] = true
        { 'joined' => true }
      when 'client_verify' then { 'verified' => state[:member] }
      else {}
      end
    end
    state
  end

  it 'disables Credential Guard and reboots before changing DNS or joining the domain' do
    stub_domain_scripts(preparation, events)
    allow(preparation).to receive(:restart_machine_and_wait) { events << :reboot }

    preparation.prepare!(allow_join: !project.restored?)

    expect(events.index('disable_credential_guard')).to be < events.index(:reboot)
    expect(events.index(:reboot)).to be < events.index('client_dns')
    expect(events.index('client_dns')).to be < events.index('join')
    expect(events.count(:reboot)).to eq(2)
    expect(events.count('credential_guard_state')).to eq(3)
  end

  it 'checks DNS through the verification probe on resume without changing DNS or rejoining' do
    allow(project).to receive(:restored?).and_return(true)
    stub_domain_scripts(preparation, events, member: true, lsa_cfg: 0, policy_cfg: 0)
    expect(preparation).not_to receive(:restart_machine_and_wait)

    preparation.prepare!(allow_join: !project.restored?)

    expect(events).to include('client_verify')
    expect(events.count('credential_guard_state')).to eq(1)
    expect(events & %w[disable_credential_guard client_dns join]).to be_empty
  end

  it 'rejects an existing Credential Guard policy before changing any client settings' do
    stub_domain_scripts(preparation, events, policy_cfg: 2, running: [1])

    expect { preparation.prepare!(allow_join: !project.restored?) }.to raise_error(described_class::PreparationError, /CL1: Credential Guard/)
    expect(events & %w[disable_credential_guard client_dns join]).to be_empty
  end

  it 'rejects a restored member whose opt-out was removed' do
    allow(project).to receive(:restored?).and_return(true)
    stub_domain_scripts(preparation, events, member: true)

    expect { preparation.prepare!(allow_join: !project.restored?) }.to raise_error(described_class::PreparationError, /CL1: Credential Guard disable setting was lost/)
    expect(events & %w[disable_credential_guard client_dns join]).to be_empty
  end

  it 'identifies the client when the pre-join reboot fails' do
    stub_domain_scripts(preparation, events)
    allow(preparation).to receive(:sleep)
    expect(tools).to receive(:run_on_machine).with('CL1', 'read boot timestamp', anything, retry_on_failure: false)
      .exactly(described_class::PROBE_AUTH_ATTEMPTS).times.and_raise(WinRM::WinRMAuthorizationError, 'unauthorized')

    expect { preparation.prepare!(allow_join: true) }.to raise_error(described_class::PreparationError,
                                                                     /CL1: Credential Guard preparation reboot failed: .*unauthorized/)
    expect(events & %w[client_dns join]).to be_empty
  end

  it 'fails immediately on the first client authentication rejection' do
    expect(tools).to receive(:run_on_machine).with('SVVP-DC', anything, anything, retry_on_failure: false)
      .and_return('{"ready":true}')
    expect(tools).to receive(:run_on_machine).with('CL1', 'domain client_state', anything, retry_on_failure: false)
      .once.and_raise(WinRM::WinRMAuthorizationError)

    expect { preparation.prepare!(allow_join: true) }.to raise_error(described_class::PreparationError, /authentication failed.*CL1/)
  end

  it 'retries malformed probe output and accepts JSON after a startup banner' do
    allow(preparation).to receive(:sleep)
    expect(tools).to receive(:run_on_machine).twice.and_return("starting\n", "banner\n{\"ready\":true}\n \n")

    result = preparation.send(:wait_for, 'DC') { preparation.send(:run_script, dc.name, 'dc_ready', credentials: true) }

    expect(result).to eq('ready' => true)
  end

  it 'bounds a blocking readiness probe' do
    stub_const("#{described_class}::READINESS_TIMEOUT", 0.05)

    expect { preparation.send(:wait_for, 'DC') { sleep 1 } }
      .to raise_error(described_class::PreparationError, /Timed out waiting for DC/)
  end

  it 'aborts a malformed join response without reissuing the mutating command' do
    expect(tools).to receive(:run_on_machine).with('CL1', 'domain join', anything, retry_on_failure: false)
      .once.and_return('invalid JSON')

    expect { preparation.send(:run_script, client.name, 'join', credentials: true) }
      .to raise_error(described_class::PreparationError, /CL1: domain join did not return a valid JSON object/)
  end

  it 'surfaces the join diagnostic without retrying the mutation' do
    expect(tools).to receive(:run_on_machine).with('CL1', 'domain join', anything, retry_on_failure: false)
      .once.and_return('{"error":"The specified domain could not be contacted"}')
    expect { preparation.send(:run_script, 'CL1', 'join', credentials: true) }
      .to raise_error(described_class::PreparationError, /CL1: domain join: The specified domain could not be contacted/)
  end

  it 'refuses to join a workgroup client in a later VM configuration' do
    stub_domain_scripts(preparation, events)
    studio = double('studio')
    expect { preparation.configure(studio, allow_join: false) { raise 'unexpected HLK setup' } }
      .to raise_error(described_class::PreparationError, /unexpected domain membership/)
    expect(events).to eq(%w[dc_ready client_state])
    expect(tools).to have_received(:close)
  end

  it 'joins and verifies the client before manual setup skips the project pool wait' do
    stub_domain_scripts(preparation, events)
    allow(preparation).to receive(:restart_machine_and_wait)
    studio = double('studio')
    expect(studio).not_to receive(:list_pools)

    preparation.configure(studio, allow_join: true, wait_for_pool: false) { events << :hlk_setup }

    expect(events.index('join')).to be < events.index('client_verify')
    expect(events.last).to eq(:hlk_setup)
    expect(tools).to have_received(:close)
  end

  it 'stops waiting for the HLK pool if the session DC exits after domain preparation' do
    stub_domain_scripts(preparation, events, member: true, lsa_cfg: 0, policy_cfg: 0)
    studio = double('studio')
    expect(studio).not_to receive(:list_pools)

    expect do
      preparation.configure(studio, allow_join: false) do
        allow(runner).to receive(:alive?).and_return(false)
      end
    end.to raise_error(described_class::PreparationError, /session DC stopped/)
    expect(tools).to have_received(:close)
  end

  it 'rejects a conflicting VBS request before starting VMs' do
    allow(test_options).to receive(:enable_vbs).and_return(true)

    expect { described_class.validate_configuration!(project) }
      .to raise_error(AutoHCK::InvalidConfigFile, /--enable-vbs/)
  end

  it 'rejects VBS enabled by the shared SVVP client options' do
    platform.clients_options.merge!(AutoHCK::Models::HLKPlatformClientsOptions.new(vbs_state: true))

    expect { described_class.validate_configuration!(project) }
      .to raise_error(AutoHCK::InvalidConfigFile, /client VBS/)
  end

  describe '#restart_machine_and_wait' do
    before { allow(preparation).to receive(:sleep) }

    it 'waits for a changed boot ID through connection loss and consecutive 401s, scheduling just one reboot' do
      reads = [Timeout::Error, AutoHCK::Tools::RunOnMachineError, '100', '100', WinRM::WinRMAuthorizationError,
               WinRM::WinRMAuthorizationError, AutoHCK::Tools::RunOnMachineError,
               WinRM::WinRMAuthorizationError, WinRM::WinRMAuthorizationError, '200']
      expect(tools).to receive(:run_on_machine)
        .with('CL1', 'read boot timestamp', anything, retry_on_failure: false).exactly(reads.length).times do
          response = reads.shift
          raise response if response.is_a?(Class)

          response
        end
      expect(tools).to receive(:run_on_machine)
        .with('CL1', 'schedule reboot', anything, retry_on_failure: false).once

      preparation.send(:restart_machine_and_wait, 'CL1')
    end

    it 'surfaces an ambiguous shutdown failure without issuing a second shutdown' do
      allow(tools).to receive(:run_on_machine)
        .with('CL1', 'read boot timestamp', anything, retry_on_failure: false).and_return('100')
      expect(tools).to receive(:run_on_machine).with('CL1', 'schedule reboot', anything, retry_on_failure: false)
        .once.and_raise(AutoHCK::Tools::RunOnMachineError, 'connection reset')

      expect { preparation.send(:restart_machine_and_wait, 'CL1') }
        .to raise_error(AutoHCK::Tools::RestartMachineError, /CL1.*connection reset/)
    end

    it 'preserves unexpected programming errors' do
      allow(tools).to receive(:run_on_machine).and_raise(NoMethodError, 'unexpected method')

      expect { preparation.send(:restart_machine_and_wait, 'CL1') }.to raise_error(NoMethodError, /unexpected method/)
    end

    it 'bounds a blocking reboot command' do
      stub_const("#{described_class}::READINESS_TIMEOUT", 0.05)
      allow(tools).to receive(:run_on_machine)
        .with('CL1', 'read boot timestamp', anything, retry_on_failure: false).and_return('100')
      expect(tools).to receive(:run_on_machine)
        .with('CL1', 'schedule reboot', anything, retry_on_failure: false).once { sleep 1 }

      expect { preparation.send(:restart_machine_and_wait, 'CL1') }
        .to raise_error(AutoHCK::Tools::RestartMachineError, /CL1 did not complete its reboot/)
    end
  end
end
