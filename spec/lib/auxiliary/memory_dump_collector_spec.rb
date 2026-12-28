# frozen_string_literal: true

require_relative '../../../lib/all'

describe AutoHCK::MemoryDumpCollector do
  subject(:collector) { described_class.new(tools, machine_names, workspace, logger) }

  let(:machine_names) { ['CL1'] }
  let(:workspace) { Dir.mktmpdir }
  let(:logger) { Logger.new(File::NULL) }
  let(:project) { instance_double(AutoHCK::Project, logger:, config: {}, workspace_path: workspace) }
  let(:tools) { AutoHCK::Tools.new(project, no_studio: true) }
  let(:transport) { AutoHCK::RToolsHCK.new(no_studio: true, logger:) }
  let(:minidump) { described_class::MINIDUMP_PATH }
  let(:memory_dump) { described_class::MEMORY_DUMP_PATH }
  let(:zip_path) { File.join(workspace, 'memory_dump_test.zip') }

  before do
    allow(transport).to receive(:ssh_file_manager_for).with('192.168.100.2', 'CL1').and_return(ssh_manager)
    allow(AutoHCK::RToolsHCK).to receive(:new).and_return(transport)
    allow(tools).to receive(:sleep)
  end

  after { FileUtils.remove_entry(workspace) }

  def archive_files
    Zip::File.open(zip_path) { |zip| zip.entries.reject(&:directory?).map(&:name) }
  end

  context 'when SFTP is selected' do
    let(:ssh_manager) { AutoHCK::SshFileManager.allocate }

    before do
      allow(ssh_manager).to receive(:exists?).and_return(true)
      allow(ssh_manager).to receive(:delete).and_return(true)
      allow(ssh_manager).to receive(:download).with(minidump, anything) do |_, destination|
        FileUtils.mkdir_p(destination)
        File.write(File.join(destination, 'mini.dmp'), 'small dump')
      end
      allow(ssh_manager).to receive(:download).with(memory_dump, anything) do |_, destination|
        FileUtils.mkdir_p(File.dirname(destination))
        File.write(destination, 'kernel dump')
      end
    end

    it 'archives the minidump and MEMORY.DMP together and removes the guest copies' do
      expect(collector.collect('test')).to eq(zip_path)

      Zip::File.open(zip_path) do |zip|
        entries = zip.entries.reject(&:directory?).to_h { |entry| [File.basename(entry.name), zip.read(entry.name)] }
        expect(entries).to eq('mini.dmp' => 'small dump', 'MEMORY.DMP' => 'kernel dump')
      end
      expect(ssh_manager).to have_received(:delete).with(minidump)
      expect(ssh_manager).to have_received(:delete).with(memory_dump)
    end

    context 'with multiple guests' do
      let(:machine_names) { %w[CL1 CL2] }
      let(:second_manager) { AutoHCK::SshFileManager.allocate }

      it 'archives dumps from earlier and later downloads when a path check fails' do
        allow(ssh_manager).to receive(:exists?).with(memory_dump)
          .and_raise(AutoHCK::RToolsHCKError.new('ssh_fs/exists?'), 'connection lost')
        allow(transport).to receive(:ssh_file_manager_for).with('192.168.100.3', 'CL2').and_return(second_manager)
        allow(second_manager).to receive(:exists?).with(minidump).and_return(false)
        allow(second_manager).to receive(:exists?).with(memory_dump).and_return(true)
        allow(second_manager).to receive(:download).with(memory_dump, anything) do |_, destination|
          File.write(destination, 'second guest dump')
        end
        allow(second_manager).to receive(:delete).and_return(true)

        expect(collector.collect('test')).to eq(zip_path)

        expect(archive_files).to contain_exactly(%r{\ACL1_.*?/mini\.dmp\z}, %r{\ACL2_.*?/MEMORY\.DMP\z})
        expect(ssh_manager).to have_received(:delete).with(minidump).once
        expect(ssh_manager).not_to have_received(:download).with(memory_dump, anything)
        expect(ssh_manager).not_to have_received(:delete).with(memory_dump)
        expect(second_manager).to have_received(:delete).with(memory_dump).once
      end
    end

    it 'archives a minidump and keeps the remote MEMORY.DMP when its transfer fails' do
      allow(ssh_manager).to receive(:download).with(memory_dump, anything) do |_, destination|
        File.write(destination, 'partial dump')
        raise AutoHCK::RToolsHCKError.new('ssh_fs/download'), 'connection lost'
      end

      expect(collector.collect('test')).to eq(zip_path)

      expect(archive_files.map { File.basename(_1) }).to eq(['mini.dmp'])
      expect(ssh_manager).to have_received(:download).with(memory_dump, anything)
        .exactly(AutoHCK::Tools::ACTION_RETRIES).times
      expect(ssh_manager).to have_received(:delete).with(minidump)
      expect(ssh_manager).not_to have_received(:delete).with(memory_dump)
    end

    it 'returns the archive and attempts the remaining cleanup when a deletion fails' do
      allow(ssh_manager).to receive(:delete).with(minidump)
        .and_raise(AutoHCK::RToolsHCKError.new('ssh_fs/delete'), 'access denied')

      expect(collector.collect('test')).to eq(zip_path)

      expect(archive_files.map { File.basename(_1) }).to contain_exactly('mini.dmp', 'MEMORY.DMP')
      expect(ssh_manager).to have_received(:delete).with(minidump).exactly(AutoHCK::Tools::ACTION_RETRIES).times
      expect(ssh_manager).to have_received(:delete).with(memory_dump).once
    end

    it 'keeps all guest dumps when the final rename fails' do
      allow(File).to receive(:rename).and_call_original
      allow(File).to receive(:rename).with(a_string_ending_with('/memory_dump.zip'), zip_path).and_raise(Errno::EIO)

      expect { collector.collect('test') }.to raise_error(Errno::EIO)
      expect(ssh_manager).not_to have_received(:delete)
      expect(File).not_to exist(zip_path)
    end

    it 'returns nil when every download fails' do
      allow(ssh_manager).to receive(:download).and_raise(AutoHCK::RToolsHCKError.new('ssh_fs/download'), 'connection lost')

      expect(collector.collect('test')).to be_nil
      expect(ssh_manager).not_to have_received(:delete)
      expect(File).not_to exist(zip_path)
    end
  end

  context 'when WinRM is selected' do
    let(:ssh_manager) { nil }
    let(:winrm_manager) { instance_double(WinRM::FS::FileManager, delete: true) }

    before do
      allow(WinRM::FS::FileManager).to receive(:new).and_return(winrm_manager)
      allow(winrm_manager).to receive(:exists?).with(memory_dump).and_return(true)
      allow(winrm_manager).to receive(:exists?).with(minidump).and_return(false)
    end

    it 'archives MEMORY.DMP and removes the guest copy' do
      allow(winrm_manager).to receive(:download).with(memory_dump, anything) do |_, destination|
        File.write(destination, 'kernel dump')
      end

      expect(collector.collect('test')).to eq(zip_path)

      expect(archive_files.map { File.basename(_1) }).to eq(['MEMORY.DMP'])
      expect(transport).to have_received(:ssh_file_manager_for).once
      expect(winrm_manager).to have_received(:delete).with(memory_dump)
    end

    it 'replaces an older archive with minidumps collected over WinRM' do
      Zip::File.open(zip_path, create: true) do |zip|
        zip.get_output_stream('old/MEMORY.DMP') { |stream| stream.write('old dump') }
      end
      allow(winrm_manager).to receive(:exists?).with(minidump).and_return(true)
      allow(winrm_manager).to receive(:exists?).with(memory_dump).and_return(false)
      allow(winrm_manager).to receive(:download).with(minidump, anything) do |_, destination|
        FileUtils.mkdir_p(destination)
        File.write(File.join(destination, 'mini.dmp'), 'small dump')
      end

      expect(collector.collect('test')).to eq(zip_path)

      Zip::File.open(zip_path) do |zip|
        expect(zip.entries.reject(&:directory?).map { File.basename(_1.name) }).to eq(['mini.dmp'])
      end
      expect(winrm_manager).to have_received(:download).with(minidump, anything).once
      expect(winrm_manager).not_to have_received(:download).with(memory_dump, anything)
      expect(winrm_manager).to have_received(:delete).with(minidump)
      expect(winrm_manager).not_to have_received(:delete).with(memory_dump)
    end
  end
end
