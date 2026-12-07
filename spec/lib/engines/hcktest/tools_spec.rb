# frozen_string_literal: true

require_relative '../../../../lib/all'

# rubocop:disable Metrics/BlockLength
describe AutoHCK::Tools do
  # The HLK controller as RToolsHCK sees it. Like HLK's MoveMachineTo, a move
  # commits the new pool first and can fail afterwards, when it sets the
  # machine's crash dump property.
  let(:controller_class) do
    Class.new do
      attr_reader :pools, :moves

      def initialize(property_failures)
        @pools = { 'CL1' => 'Default Pool' }
        @property_failures = property_failures
        @moves = []
      end

      def move_machine(machine, from, to)
        @moves << [from, to]
        return failure("Provided machine's name is not valid, aborting...") unless @pools[machine] == from

        @pools[machine] = to
        return { 'result' => 'Success' } unless @property_failures.positive?

        @property_failures -= 1
        failure("Could not set this property on machine (#{machine}).")
      end

      def list_pools
        content = @pools.group_by { |_, pool| pool }.map do |pool, entries|
          { 'name' => pool, 'machines' => entries.map { |machine, _| { 'name' => machine } } }
        end
        { 'result' => 'Success', 'content' => content }
      end

      private

      def failure(message)
        { 'result' => 'Failure', 'message' => message }
      end
    end
  end

  def tools_for(controller)
    tools = described_class.allocate
    tools.instance_variable_set(:@logger, Logger.new(File::NULL))
    tools.instance_variable_set(:@tools, AutoHCK::Tools::ThreadSafe.new(controller, Mutex.new))
    allow(tools).to receive(:sleep)
    tools
  end

  describe '#move_machine' do
    it 'moves the machine' do
      controller = controller_class.new(0)
      tools_for(controller).move_machine('CL1', 'Default Pool', 'project')

      expect(controller.pools['CL1']).to eq('project')
      expect(controller.moves).to eq([['Default Pool', 'project']])
    end

    it 'counts the move as done when the property write failed after the pool change' do
      controller = controller_class.new(1)
      tools_for(controller).move_machine('CL1', 'Default Pool', 'project')

      expect(controller.pools['CL1']).to eq('project')
      expect(controller.moves).to eq([['Default Pool', 'project']])
    end

    it 'does not move a machine that is in the destination pool already' do
      controller = controller_class.new(0)
      controller.pools['CL1'] = 'project'
      tools_for(controller).move_machine('CL1', 'Default Pool', 'project')

      expect(controller.moves).to be_empty
    end

    it 'gives up after the retries' do
      controller = controller_class.new(0)
      controller.pools['CL1'] = 'other'

      expect { tools_for(controller).move_machine('CL1', 'Default Pool', 'project') }
        .to raise_error(AutoHCK::Tools::ToolsHCKError, /machine's name is not valid/)
      expect(controller.moves.size).to eq(described_class::ACTION_RETRIES)
    end
  end
end
# rubocop:enable Metrics/BlockLength

describe AutoHCK::Tools, '.client_endpoints' do
  it 'uses machine-qualified WinRM credentials only when local accounts are requested' do
    clients = { 'c1' => double(name: 'CL1', winrm_addr: '192.168.100.2', winrm_port: 5985) }
    default = described_class.client_endpoints(clients).fetch('CL1')
    local = described_class.client_endpoints(clients, local_user: '.\\Administrator').fetch('CL1')

    expect(default).to eq(addr: '192.168.100.2', port: 5985)
    expect(local).to eq(default.merge(user: 'CL1\\Administrator',
                                      winrm_options: { transport: :negotiate, basic_auth_only: false }))
  end
end
