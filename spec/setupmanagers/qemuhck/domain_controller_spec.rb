# frozen_string_literal: true

require_relative '../../../lib/all'

describe AutoHCK::QemuHCK::DomainController do
  let(:platform) do
    AutoHCK::Models::HLKPlatform.from_json_file('lib/engines/hcktest/platforms/Win2025x64_gui_svvp.json')
  end
  let(:project) { double(logger: Logger.new(File::NULL), workspace_path: @workspace.to_s, restored?: false) }
  let(:manager) { AutoHCK::QemuHCK.allocate }
  let(:controller) { described_class.new(manager, platform.domain_controller) }
  let(:stem) { 'HLK2025-DC-Win2025x64-gui' }
  let(:published) { @root.join('Win2025x64_gui_svvp-dc') }
  let(:local_nvram) { @workspace.join("#{stem}.nvram") }
  let(:snapshot) { @workspace.join("#{stem}-snapshot.qcow2") }
  let(:runner) { instance_double(AutoHCK::QemuMachine::Runner, keep_snapshot: nil) }

  around do |example|
    Dir.mktmpdir do |dir|
      @root = Pathname.new(dir)
      @workspace = @root.join('workspace')
      @generation = @root.join('verified')
      [@workspace, @generation].each(&:mkdir)
      @generation.join("#{stem}.qcow2").write('provisioned disk')
      @generation.join("#{stem}.nvram").write('provisioned firmware')
      File.symlink(@generation, published)
      example.run
    end
  end

  before do
    manager.instance_variable_set(:@platform, platform)
    manager.instance_variable_set(:@project, project)
    allow(manager).to receive(:images_path).and_return(@root)
    allow(manager).to receive(:studio_vm_options).and_return(
      'workspace_path' => @workspace.to_s, 'id' => 1, 'client_id' => 0, 'logger' => project.logger, 'fw_type' => 'uefi',
      'share_on_host_path' => '/configured/share', 'attach_debug_net' => true, 'tpm_state' => true
    )
    allow(controller).to receive(:wait_ready)
  end

  def start
    AutoHCK::ResourceScope.open { |scope| controller.start(scope) }
  end

  def expect_boot(disk, restore:)
    expect(AutoHCK::QemuMachine).to receive(:new).with(
      project, manager.domain_controller_vm_options(disk).merge('nvram_path' => local_nvram.to_s)
    ).and_wrap_original do |build, *args|
      machine = build.call(*args)
      expect(machine.snapshot_path).to eq(snapshot.to_s)
      expect(machine.fw.fetch('nvram')).to eq(local_nvram.to_s)
      expect(machine).to receive(:run).with(anything, create_snapshot: !restore, boot_from_snapshot: restore, secure: true)
        .and_return(runner)
      machine
    end
  end

  it 'shares the provisioning VM options and pins a fresh session to the resolved build' do
    disk = @generation.join("#{stem}.qcow2")
    expect(manager.domain_controller_vm_options(disk)).to include(
      'client_id' => 4, 'share_on_host_path' => false, 'attach_debug_net' => false, 'tpm_state' => false
    )
    expect_boot(disk, restore: false)

    expect(start).to be(runner)
    expect(local_nvram.read).to eq('provisioned firmware')
    local_nvram.write('session firmware')
    expect(@generation.join("#{stem}.nvram").read).to eq('provisioned firmware')
  end

  it 'reopens the saved pair without resolving the current publication' do
    allow(project).to receive(:restored?).and_return(true)
    published.unlink
    snapshot.write('joined domain')
    local_nvram.write('saved firmware')
    expect_boot(published.join("#{stem}.qcow2"), restore: true)

    expect(start).to be(runner)
    expect(snapshot.read).to eq('joined domain')
    expect(local_nvram.read).to eq('saved firmware')
  end

  it 'fails before booting if a published pair is incomplete' do
    @generation.join("#{stem}.nvram").unlink

    expect { start }.to raise_error(AutoHCK::InvalidConfigFile, /Missing DC image file.*Run HCKInstall/)
    expect(local_nvram).not_to exist
  end

  it 'refuses to replace missing resume state from the published image' do
    allow(project).to receive(:restored?).and_return(true)
    snapshot.write('joined domain')

    expect { start }.to raise_error(AutoHCK::InvalidConfigFile, /Missing saved DC state.*\.nvram/)
    expect(snapshot.read).to eq('joined domain')
    expect(local_nvram).not_to exist
  end
end
