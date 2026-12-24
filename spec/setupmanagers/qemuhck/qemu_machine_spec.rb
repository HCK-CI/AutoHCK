# frozen_string_literal: true

require_relative '../../../lib/all'

describe AutoHCK::QemuMachine do
  it 'honors the per-VM share opt-out when the host has a default share' do
    machine = described_class.allocate
    machine.instance_variable_set(:@config, { 'share_on_host_path' => '/host/share' })
    machine.instance_variable_set(:@options, { 'share_on_host_path' => false })
    expect(machine).not_to receive(:read_device)
    machine.process_optional_hck_network
  end

  describe '#validate_run_opts' do
    let(:machine) { described_class.allocate }

    it 'returns default run options merged with an empty hash' do
      expect(machine.send(:validate_run_opts, {})).to eq(described_class::DEFAULT_RUN_OPTIONS)
    end

    it 'merges given options over defaults' do
      merged = machine.send(:validate_run_opts, { keep_alive: true, dump_only: true })

      expect(merged[:keep_alive]).to be(true)
      expect(merged[:dump_only]).to be(true)
      expect(merged[:create_snapshot]).to be(true)
    end

    it 'raises MachineRunError when an unknown option key is present' do
      expect { machine.send(:validate_run_opts, { unknown_key: true }) }
        .to raise_error(AutoHCK::MachineRunError, /unknown_key/)
    end

    it 'lists every unknown key in the error message' do
      expect { machine.send(:validate_run_opts, { bad_one: 1, bad_two: 2 }) }
        .to raise_error(AutoHCK::MachineRunError) do |err|
          expect(err.message).to include('bad_one')
          expect(err.message).to include('bad_two')
        end
    end
  end

  describe '#device_options_replacement_map' do
    let(:machine) { described_class.allocate }

    before do
      machine.instance_variable_set(:@options, {
                                      'device_options' => {
                                        'virtio-net-pci' => 'disable-legacy=on,disable-modern=off',
                                        'virtio-blk-pci' => ',discard_granularity=4096'
                                      }
                                    })
    end

    it 'prepends a comma when options are present' do
      expect(machine.send(:device_options_replacement_map, 'virtio-net-pci'))
        .to eq('@device_options@' => ',disable-legacy=on,disable-modern=off')
    end

    it 'does not double the leading comma' do
      expect(machine.send(:device_options_replacement_map, 'virtio-blk-pci'))
        .to eq('@device_options@' => ',discard_granularity=4096')
    end

    it 'returns an empty string when the device has no options' do
      expect(machine.send(:device_options_replacement_map, 'e1000e'))
        .to eq('@device_options@' => '')
    end
  end

  describe 'cpu maxcpus resolution' do
    def build_machine(options)
      machine = described_class.allocate
      machine.instance_variable_set(:@config, {
                                      'platforms_defaults' => {
                                        'cpu_count' => 2,
                                        'memory_gb' => 4,
                                        'numa_state' => false
                                      }
                                    })
      machine.instance_variable_set(:@options, options)
      machine.send(:resolve_cpu_maxcpus)
      machine.send(:validate_cpu_maxcpus)
      machine
    end

    def smp_cmd(machine, cpu_count)
      machine.send(:smp_option)
             .gsub('@cpu_count@', cpu_count.to_s)
             .gsub('@cpu_maxcpus@', machine.send(:effective_cpu_maxcpus).to_s)
    end

    {
      2 => '-smp 2,maxcpus=4,sockets=4,cores=1,threads=1',
      4 => '-smp 4,maxcpus=6,sockets=6,cores=1,threads=1',
      8 => '-smp 8,maxcpus=10,sockets=10,cores=1,threads=1'
    }.each do |cpu_count, expected|
      it "adds the headroom to a platform with #{cpu_count} cpus" do
        machine = build_machine('cpu_count' => cpu_count, 'extend_max_cpu' => 2)

        expect(machine.send(:effective_cpu_maxcpus)).to eq(cpu_count + 2)
        expect(smp_cmd(machine, cpu_count)).to eq(expected)
      end
    end

    it 'falls back to the platform cpu_count when the option is absent' do
      machine = build_machine('cpu_count' => 4)

      expect(machine.send(:effective_cpu_maxcpus)).to be_nil
      expect(smp_cmd(machine, 4)).to eq('-smp 4,cores=4')
    end

    it 'treats --extend-max-cpu=0 as a no-op' do
      machine = build_machine('cpu_count' => 4, 'extend_max_cpu' => 0)

      expect(machine.send(:effective_cpu_maxcpus)).to eq(4)
      expect(smp_cmd(machine, 4)).to eq('-smp 4,cores=4')
    end

    it 'keeps supporting the absolute --cpu-maxcpus value' do
      machine = build_machine('cpu_count' => 4, 'cpu_maxcpus' => 6)

      expect(machine.send(:effective_cpu_maxcpus)).to eq(6)
      expect(smp_cmd(machine, 4)).to eq('-smp 4,maxcpus=6,sockets=6,cores=1,threads=1')
    end

    it 'uses the platform default cpu_count when the option is not set per client' do
      machine = build_machine('extend_max_cpu' => 3)

      expect(machine.send(:effective_cpu_maxcpus)).to eq(5)
    end

    it 'rejects combining both options' do
      expect { build_machine('cpu_count' => 4, 'cpu_maxcpus' => 6, 'extend_max_cpu' => 2) }
        .to raise_error(AutoHCK::QemuHCKError, /--extend-max-cpu cannot be combined with --cpu-maxcpus/)
    end

    it 'rejects a negative headroom' do
      expect { build_machine('cpu_count' => 4, 'extend_max_cpu' => -1) }
        .to raise_error(AutoHCK::QemuHCKError, /--extend-max-cpu must be a non-negative integer/)
    end

    it 'rejects an absolute maxcpus below the platform cpu_count' do
      expect { build_machine('cpu_count' => 8, 'cpu_maxcpus' => 6) }
        .to raise_error(AutoHCK::QemuHCKError, /maxcpus \(6\) must be >= cpu_count \(8\)/)
    end

    it 'validates cleanly for every platform cpu_count' do
      [2, 4, 8].each do |cpu_count|
        expect { build_machine('cpu_count' => cpu_count, 'extend_max_cpu' => 2) }.not_to raise_error
      end
    end

    describe 'numa_replacement_map' do
      def numa_machine(options)
        build_machine({ 'numa_state' => true, 'memory_gb' => 4 }.merge(options))
      end

      it 'spreads boot and hotplug slots across both nodes' do
        map = numa_machine('cpu_count' => 4, 'extend_max_cpu' => 2).send(:numa_replacement_map)

        expect(map).to include(
          '@numa_node0_max_cpu@' => '2',
          '@numa_node1_min_cpu@' => '3',
          '@numa_node1_max_cpu@' => '5'
        )
      end

      it 'covers all slots for a platform with 8 cpus' do
        map = numa_machine('cpu_count' => 8, 'extend_max_cpu' => 2).send(:numa_replacement_map)

        expect(map).to include(
          '@numa_node0_max_cpu@' => '4',
          '@numa_node1_min_cpu@' => '5',
          '@numa_node1_max_cpu@' => '9'
        )
      end

      it 'uses only the boot cpus when no headroom is requested' do
        map = numa_machine('cpu_count' => 4).send(:numa_replacement_map)

        expect(map).to include(
          '@numa_node0_max_cpu@' => '1',
          '@numa_node1_min_cpu@' => '2',
          '@numa_node1_max_cpu@' => '3'
        )
      end
    end
  end
end
