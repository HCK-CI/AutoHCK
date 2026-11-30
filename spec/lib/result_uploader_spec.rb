# frozen_string_literal: true

require_relative '../../lib/all'

# rubocop:disable Metrics/BlockLength
describe AutoHCK::ResultUploader do
  describe '#upload_file' do
    subject(:upload_file) { uploader.upload_file('/local/results.yaml', 'results.yaml') }

    let(:uploader) { described_class.allocate }

    context 'with no connected uploaders' do
      before do
        uploader.instance_variable_set(:@connected_uploaders, {})
      end

      it 'reports failure so callers keep the local files' do
        expect(upload_file).to be(false)
      end
    end

    context 'with every connected uploader succeeding' do
      before do
        ok = double('uploader', upload_file: true)
        uploader.instance_variable_set(:@connected_uploaders, { fs_copy: ok })
      end

      it 'reports success' do
        expect(upload_file).to be(true)
      end
    end

    context 'with one connected uploader failing' do
      before do
        ok = double('uploader', upload_file: true)
        failing = double('uploader', upload_file: false)
        uploader.instance_variable_set(:@connected_uploaders, { fs_copy: ok, other: failing })
      end

      it 'reports failure' do
        expect(upload_file).to be(false)
      end
    end
  end
end
# rubocop:enable Metrics/BlockLength
