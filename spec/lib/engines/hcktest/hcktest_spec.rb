# frozen_string_literal: true

require_relative '../../../../lib/all'

# rubocop:disable Metrics/BlockLength
describe AutoHCK::HCKTest do
  let(:client) { double('client', remove_from_studio: nil) }
  let(:scope) do
    double('scope').tap do |scope|
      allow(scope).to receive(:transaction) { |&block| block.call(double('tmp_scope')) }
    end
  end

  # An engine whose first setup attempt fails after the clients started.
  def engine_with(studio_tools:)
    engine = described_class.allocate
    engine.instance_variable_set(:@project, double('project', logger: Logger.new(File::NULL)))
    allow(engine).to receive(:domain_mode?).and_return(false)
    engine.instance_variable_set(:@studio, double('studio', tools: studio_tools))
    clients = { c1: client }
    allow(engine).to receive(:run_clients) { engine.instance_variable_set(:@clients, clients) }
    attempts = 0
    allow(engine).to receive(:configure_setup_and_synchronize) do
      raise AutoHCK::ClientRunError, 'setup failed' if (attempts += 1) == 1
    end
    engine
  end

  describe '#run_clients_and_configure_setup' do
    it 'deletes the client machines before retrying a setup of fresh images' do
      engine_with(studio_tools: double('tools')).run_clients_and_configure_setup(scope)

      expect(client).to have_received(:remove_from_studio).once
    end

    it 'keeps the machines of clients booted from the snapshot' do
      engine_with(studio_tools: double('tools')).run_clients_and_configure_setup(scope, boot_from_snapshot: true)

      expect(client).not_to have_received(:remove_from_studio)
    end

    it 'deletes nothing before the studio is configured' do
      engine_with(studio_tools: nil).run_clients_and_configure_setup(scope)

      expect(client).not_to have_received(:remove_from_studio)
    end
  end
end
# rubocop:enable Metrics/BlockLength
