# frozen_string_literal: true

require_relative '../../../../lib/all'

describe AutoHCK::HCKInstall::DCProvisioning do
  let(:platform) do
    AutoHCK::Models::HLKPlatform.from_json_file('lib/engines/hcktest/platforms/Win2025x64_gui_svvp.json')
  end
  let(:dc) { platform.domain_controller }
  let(:manager) { AutoHCK::QemuHCK.allocate }
  let(:install_options) { double(force: false, debug: false) }
  let(:password) { %q{Te&<st'\&@HOST_TYPE@9!} }
  let(:config) { { 'iso_path' => @root.to_s, 'domain_password' => password } }
  let(:project) do
    double(logger: Logger.new(File::NULL), setup_manager: manager, engine_platform: platform,
           workspace_path: @root.to_s, config: config, options: double(install: install_options))
  end
  let(:installer) { AutoHCK::HCKInstall.allocate }
  let(:build) { described_class.new(installer, project, dc) }
  let(:published) { @root.join("#{platform.name}-dc") }
  let(:disk_name) { 'HLK2025-DC-Win2025x64-gui.qcow2' }
  let(:nvram_name) { 'HLK2025-DC-Win2025x64-gui.nvram' }
  let(:machine) { instance_double(AutoHCK::QemuMachine, fw: { 'nvram' => @nvram.to_s }, config: { 'qemu_img_bin' => 'qemu-img' }) }
  let(:runner) { instance_double(AutoHCK::QemuMachine::Runner, alive?: true, wait_for_success: true) }

  around do |example|
    Dir.mktmpdir do |dir|
      @root = Pathname.new(dir)
      @root.join('server.iso').write('server media')
      @nvram = @root.join('workspace.nvram')
      @nvram.write('initial firmware')
      example.run
    end
  end

  before do
    manager.instance_variable_set(:@platform, platform)
    allow(manager).to receive(:images_path).and_return(@root)
    installer.instance_variable_set(:@project, project)
    installer.instance_variable_set(:@logger, project.logger)
    installer.init_config
    allow(installer).to receive(:read_iso).with('Win2025x64-gui').and_return(
      { 'path' => 'server.iso', 'client' => { 'windows_image_names' => 'Server GUI' } }
    )
    allow(machine).to receive(:option_config).with('fw_type').and_return('uefi')
  end

  it 'cold-boots without media, verifies the DC, and publishes the checked disk with its final NVRAM', :integration do
    skip 'requires qemu-img and xorriso' unless %w[qemu-img xorriso].all? { |tool| system(tool, '--version', out: File::NULL, err: File::NULL) }
    allow(build).to receive(:run_cmd).and_call_original
    expect(manager).to receive(:dc_install_machine) do |disk|
      expect(machine).to receive(:create_image) { expect(system('qemu-img', 'create', '-q', '-f', 'qcow2', disk.to_s, '1M')).to be(true) }
      expect(build).to receive(:run_cmd).with('qemu-img', 'check', '-f', 'qcow2', disk.to_s).and_call_original
      machine
    end
    allow(install_options).to receive(:debug).and_return(true)
    expect(machine).to receive(:run).ordered do |_scope, options|
      iso, windows = options.fetch(:attach_iso_list)
      expect(options.fetch(:create_snapshot)).to be(false)
      expect(windows).to eq(@root.join('server.iso'))
      expect(iso.basename.to_s).to eq('setup-dc.iso')
      output = @root.join('extracted')
      expect(system('xorriso', '-osirrox', 'on', '-indev', iso.to_s, '-extract', '/', output.to_s,
                    out: File::NULL, err: File::NULL)).to be(true)
      expect(output.children.map { |f| f.basename.to_s }).to contain_exactly('args.ps1', 'dc.ps1', 'auxiliary.ps1', 'autounattend.xml')
      args = output.join('args.ps1').read
      expect(args.lines.map(&:chomp)).to include("$DCIP = '192.168.100.5'", '$DEBUG = $true')
      expect(args).not_to include(password)
      answer = REXML::Document.new(output.join('autounattend.xml').read)
      expect(answer.get_elements('unattend/settings').map { |s| s.attributes['pass'] }).to contain_exactly('windowsPE', 'specialize', 'oobeSystem')
      expect(answer.elements['//AdministratorPassword/Value'].text).to eq(password)
      expect(answer.elements['//MetaData/Value'].text).to eq('Server GUI')
      expect(answer.elements['//ComputerName'].text).to eq(dc.name)
      expect(answer.elements['//CommandLine'].text).to include('CurrentVersion\\Run"', 'dc.ps1')
      expect(answer.elements['//RequiresUserInput'].text).to eq('false')
      runner
    end
    expect(machine).to receive(:run).with(anything, { create_snapshot: false, secure: true }).ordered do
      @nvram.write('firmware after cold boot')
      runner
    end
    shell = double
    connection = instance_double(WinRM::Connection)
    expect(WinRM::Connection).to receive(:new).with(hash_including(endpoint: 'http://192.168.100.5:5985/wsman',
                                                                  user: 'SVVP\\Administrator', password: password)).and_return(connection)
    allow(connection).to receive(:shell).with(:powershell) { |&operation| operation.call(shell) }
    expect(shell).to receive(:run).with(/'SVVP-DC' 'svvp\.test' '192\.168\.100\.5'/).ordered.and_return(double(exitcode: 0, stdout: "DC verified\n"))
    expect(shell).to receive(:run).with(/shutdown.exe/).ordered.and_return(double(exitcode: 0))
    build.run(60)
    expect(published.join(disk_name)).to be_file
    expect(published.join(nvram_name).read).to eq('firmware after cold boot')
    expect(Dir[@root.join('**/setup-dc.iso')]).to be_empty
    config.delete('domain_password')
    build.run(60)
  end

  it 'keeps the install disk on timeout and logs where to find the guest transcript' do
    allow(manager).to receive(:dc_install_machine) do |path|
      allow(machine).to receive(:create_image) { path.write('incomplete disk') }
      machine
    end
    allow(build).to receive(:build_setup_iso).and_return(@root.join('setup-dc.iso'))
    expect(machine).to receive(:run).once.and_return(runner)
    allow(runner).to receive(:wait_for_success) { sleep 2 }
    expect(project.logger).to receive(:error).with(include('-failed/', disk_name, 'C:\Windows\Temp\AutoHCK-DC-install.log'))
    expect { build.run(0.5) }.to raise_error(AutoHCK::EngineError, /Timed out during DC Windows installation/)
    expect(@root.glob("*-failed/#{disk_name}").map(&:read)).to eq(['incomplete disk'])
    expect(published).not_to exist
  end

  it 'retains the failed disk for diagnosis and keeps the previous pair on a failed rebuild' do
    old = @root.join('old')
    old.mkdir
    [disk_name, nvram_name].each { |name| old.join(name).write('previous') }
    File.symlink(old, published)
    allow(install_options).to receive(:force).and_return(true)
    allow(manager).to receive(:dc_install_machine) do |path|
      allow(machine).to receive(:create_image) { path.write('failed install') }
      machine
    end
    allow(build).to receive(:install_windows)
    allow(machine).to receive(:run).and_return(runner)
    allow(build).to receive(:readiness_error).and_return('Missing DNS locator record')
    stub_const('AutoHCK::HCKInstall::DCProvisioning::READY_TIMEOUT', 0)
    expect { build.run(60) }.to raise_error(AutoHCK::EngineError, /Missing DNS locator record/)
    expect(published.realpath).to eq(old)
    expect(@root.glob('*-verified')).to be_empty
    expect(@root.glob("*-failed/#{disk_name}").map(&:read)).to eq(['failed install'])
  end
end
