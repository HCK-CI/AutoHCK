# frozen_string_literal: true

require_relative '../lib/all'
require_relative '../lib/cli'

describe AutoHCK::CliTestOptions do
  subject(:options) { described_class.new }

  let(:parser) { options.create_parser('test') }

  describe '--extend-max-cpu' do
    it 'parses the --extend-max-cpu=N form' do
      parser.order!(['--extend-max-cpu=2'])

      expect(options.extend_max_cpu).to eq(2)
      expect(options.cpu_maxcpus).to be_nil
    end

    it 'parses the --extend-max-cpu N form' do
      parser.order!(['--extend-max-cpu', '2'])

      expect(options.extend_max_cpu).to eq(2)
    end

    it 'accepts 0 as a no-op' do
      parser.order!(['--extend-max-cpu=0'])

      expect(options.extend_max_cpu).to eq(0)
    end

    it 'rejects negative values' do
      expect { parser.order!(['--extend-max-cpu=-1']) }
        .to raise_error(AutoHCK::AutoHCKError, /--extend-max-cpu must be a non-negative integer/)
    end

    it 'rejects non-integer values' do
      expect { parser.order!(['--extend-max-cpu=two']) }
        .to raise_error(OptionParser::InvalidArgument)
    end
  end

  describe '--cpu-maxcpus' do
    it 'parses an absolute maxcpus value' do
      parser.order!(['--cpu-maxcpus=6'])

      expect(options.cpu_maxcpus).to eq(6)
      expect(options.extend_max_cpu).to be_nil
    end

    it 'rejects non-positive values' do
      expect { parser.order!(['--cpu-maxcpus=0']) }
        .to raise_error(AutoHCK::AutoHCKError, /--cpu-maxcpus must be a positive integer/)
    end
  end

  describe 'mutual exclusion' do
    it 'rejects --extend-max-cpu after --cpu-maxcpus' do
      expect { parser.order!(['--cpu-maxcpus=6', '--extend-max-cpu=2']) }
        .to raise_error(AutoHCK::AutoHCKError, /--extend-max-cpu cannot be combined with --cpu-maxcpus/)
    end

    it 'rejects --cpu-maxcpus after --extend-max-cpu' do
      expect { parser.order!(['--extend-max-cpu=2', '--cpu-maxcpus=6']) }
        .to raise_error(AutoHCK::AutoHCKError, /--cpu-maxcpus cannot be combined with --extend-max-cpu/)
    end
  end
end
