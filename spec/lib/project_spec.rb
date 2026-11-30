# frozen_string_literal: true

require 'tmpdir'
require_relative '../../lib/all'
require_relative '../../lib/cli'

# rubocop:disable Metrics/BlockLength
describe AutoHCK::Project do
  describe '#cleanup_workspace' do
    let(:project) { described_class.allocate }
    let(:logger) { instance_double(Logger, info: nil, warn: nil) }
    let(:workspace_root) { Dir.mktmpdir }
    let(:run_dir) { File.join(workspace_root, 'functest', 'suite-Win2022x64', '2026_11_30_12_00_00') }

    before do
      FileUtils.mkdir_p(run_dir)
      FileUtils.touch(File.join(run_dir, 'Memory.dmp'))
      project.instance_variable_set(:@logger, logger)
      project.instance_variable_set(:@workspace_path, run_dir)
      project.instance_variable_set(:@config, { 'workspace_path' => workspace_root })
    end

    after do
      FileUtils.remove_entry(workspace_root, true)
    end

    it 'removes the run directory' do
      project.send(:cleanup_workspace)

      expect(File.exist?(run_dir)).to be(false)
    end

    it 'drops the latest symlink when it dangles afterwards' do
      File.symlink(run_dir, File.join(workspace_root, 'latest'))

      project.send(:cleanup_workspace)

      expect(File.symlink?(File.join(workspace_root, 'latest'))).to be(false)
    end

    it 'keeps the latest symlink when it points at another run' do
      other = Dir.mktmpdir
      begin
        File.symlink(other, File.join(workspace_root, 'latest'))

        project.send(:cleanup_workspace)

        expect(File.symlink?(File.join(workspace_root, 'latest'))).to be(true)
      ensure
        FileUtils.remove_entry(other, true)
      end
    end

    it 'is a quiet no-op when the directory is already gone' do
      FileUtils.remove_entry(run_dir)

      expect { project.send(:cleanup_workspace) }.not_to raise_error
    end
  end

  describe '#close' do
    let(:project) { described_class.allocate }
    let(:logger) { instance_double(Logger, debug: nil, warn: nil) }
    let(:uploader) { instance_double(AutoHCK::ResultUploader, upload_file: true) }
    let(:common_options) { AutoHCK::CliCommonOptions.new(cleanup_workspace: true) }
    let(:options) { Struct.new(:common).new(common_options) }

    before do
      allow(project).to receive(:query_mode?).and_return(false)
      allow(project).to receive(:generate_result_report).and_return(true)
      allow(project).to receive(:generate_junit).and_return(true)
      allow(project).to receive(:cleanup_workspace)
      project.instance_variable_set(:@logger, logger)
      project.instance_variable_set(:@options, options)
      project.instance_variable_set(:@result_uploader, uploader)
      project.instance_variable_set(:@status, :passed)
      project.instance_variable_set(:@logfile_path, '/fake/AutoHCK.log')
    end

    it 'cleans up the workspace when every upload succeeds' do
      project.close

      expect(project).to have_received(:cleanup_workspace)
    end

    it 'keeps the workspace and warns when a report upload failed' do
      allow(project).to receive(:generate_result_report).and_return(false)

      project.close

      expect(project).not_to have_received(:cleanup_workspace)
      expect(logger).to have_received(:warn).with(/Keeping workspace/)
    end

    it 'keeps the workspace and warns when the junit upload failed' do
      allow(project).to receive(:generate_junit).and_return(false)

      project.close

      expect(project).not_to have_received(:cleanup_workspace)
      expect(logger).to have_received(:warn).with(/Keeping workspace/)
    end

    it 'keeps the workspace and warns when the log upload failed' do
      allow(uploader).to receive(:upload_file).and_return(false)

      project.close

      expect(project).not_to have_received(:cleanup_workspace)
      expect(logger).to have_received(:warn).with(/Keeping workspace/)
    end
  end
end
# rubocop:enable Metrics/BlockLength
