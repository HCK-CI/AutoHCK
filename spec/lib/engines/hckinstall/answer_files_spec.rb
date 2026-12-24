# frozen_string_literal: true

require_relative '../../../../lib/all'
require 'rexml/document'

describe AutoHCK::HCKInstall, 'Studio and client answer files' do
  let(:installer) { described_class.allocate }
  let(:config) { { 'windows_password' => %q{Win<&\&@PROCESSOR_ARCHITECTURE@!}, 'domain_password' => 'DC-only' } }
  let(:manager) { instance_double(AutoHCK::QemuHCK) }

  around do |example|
    Dir.mktmpdir do |dir|
      @output = Pathname.new(dir).join('hck-setup-scripts')
      @output.mkdir
      example.run
    end
  end

  before do
    platform = double(clients: { 'c1' => double(name: 'CL1', arch: 'x86') })
    project = double(config: config, setup_manager: manager, workspace_path: @output.dirname, engine_platform: platform)
    installer.instance_variable_set(:@project, project)
    installer.instance_variable_set(:@logger, Logger.new(File::NULL))
    installer.init_config
    installer.instance_variable_set(:@studio_iso_info, { 'studio' => { 'windows_image_names' => 'Studio WIM' } })
    installer.instance_variable_set(:@client_iso_infos, { 'CL1' => { 'client' => { 'windows_image_names' => 'Client WIM' } } })
    allow(manager).to receive(:studio_option_config).with('fw_type').and_return('uefi')
    allow(manager).to receive(:client_option_config).with('CL1', 'fw_type').and_return('bios')
  end

  { 'studio' => ['Studio WIM', '3', 'amd64'], 'client' => ['Client WIM', '2', 'x86'] }.each do |role, (wim, partition, arch)|
    it "renders the #{role} edition, disk layout, script and local Administrator password" do
      role == 'studio' ? installer.create_studio_answer_files : installer.create_client_answer_files_for_client('CL1')
      pe = REXML::Document.new(@output.join('autounattend.xml').read)
      expect(pe.elements['//MetaData/Value'].text).to eq(wim)
      expect(pe.elements['//InstallTo/PartitionID'].text).to eq(partition)
      answer = REXML::Document.new(@output.join('unattend.xml').read)
      expect(answer.elements['//component'].attributes['processorArchitecture']).to eq(arch)
      expect(answer.elements['//CommandLine'].text).to include("#{role}.ps1")
      expect(answer.elements['//AdministratorPassword/Value'].text).to eq(config.fetch('windows_password'))
    end
  end

  it 'rejects a missing Windows password before writing either answer file' do
    config.delete('windows_password')
    expect { installer.create_studio_answer_files }.to raise_error(AutoHCK::InvalidConfigFile, /windows_password/)
    expect { installer.create_client_answer_files_for_client('CL1') }.to raise_error(AutoHCK::InvalidConfigFile, /windows_password/)
    expect(@output.children).to be_empty
  end
end
