# frozen_string_literal: true

require_relative '../../../../lib/all'

describe AutoHCK::HCKTest::DomainAccount do
  let(:controller) { AutoHCK::Models::DomainController.new(name: 'SVVP-DC', domain: 'svvp.test') }
  let(:platform) { double('platform', domain_controller: controller) }
  let(:config) { { 'domain_password' => 'example-secret' } }
  let(:project) { double('project', engine_platform: platform, config: config) }

  it 'uses the domain-qualified username and password for domain setup' do
    account = described_class.new(project)

    expect(account.username).to eq('SVVP\\Administrator')
    expect(account.password).to eq('example-secret')
  end

  it 'rejects a missing host password' do
    config.delete('domain_password')

    expect { described_class.new(project) }.to raise_error(AutoHCK::InvalidConfigFile, /domain_password/)
  end
end
