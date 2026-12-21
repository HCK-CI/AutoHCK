# frozen_string_literal: true

require_relative '../../lib/all'
require 'tmpdir'

describe AutoHCK::Session do
  def write_session(dir, data)
    path = File.join(dir, 'session.json')
    File.write(path, JSON.generate(data))
    dir
  end

  # Minimal CLI payload like an older session.json (no command_line).
  def legacy_session_data
    {
      'mode' => 'test',
      'common' => { 'verbose' => false, 'id' => 2 },
      'test' => { 'platform' => 'Win2025x64' },
      'install' => {}
    }
  end

  it 'keeps a saved command_line when restoring a session' do
    Dir.mktmpdir('session_with_cli') do |dir|
      data = legacy_session_data.merge('command_line' => 'bin/auto_hck test -p Win2025x64')
      session = described_class.load(write_session(dir, data), nil, command_line: 'fresh capture')

      expect(session.cli.command_line).to eq('bin/auto_hck test -p Win2025x64')
    end
  end

  it 'carries a fresh command_line into an older session that lacks one' do
    Dir.mktmpdir('session_without_cli') do |dir|
      fresh = 'bin/auto_hck test --session /tmp/ws -p Win2025x64'
      session = described_class.load(write_session(dir, legacy_session_data), nil, command_line: fresh)

      expect(session.cli.command_line).to eq(fresh)
    end
  end
end
