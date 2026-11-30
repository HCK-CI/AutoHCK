# frozen_string_literal: true

require_relative '../../lib/all'

describe AutoHCK::HCKClient do
  let(:tools) { double('tools', delete_machine: true) }
  let(:studio) do
    double('studio', tools:, list_pools: [{ 'name' => 'Default Pool', 'machines' => [] },
                                          { 'name' => 'project', 'machines' => [{ 'name' => 'CL1' }] }])
  end

  def client_named(name)
    client = described_class.allocate
    { logger: Logger.new(File::NULL), studio:, name: }.each do |var, value|
      client.instance_variable_set(:"@#{var}", value)
    end
    client
  end

  describe '#remove_from_studio' do
    it 'deletes the machine from the pool it is in' do
      client_named('CL1').remove_from_studio

      expect(tools).to have_received(:delete_machine).with('CL1', 'project')
    end

    it 'does nothing for a machine that no pool lists' do
      client_named('CL2').remove_from_studio

      expect(tools).not_to have_received(:delete_machine)
    end
  end
end
