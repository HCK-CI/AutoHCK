# frozen_string_literal: true

require_relative '../../../lib/all'
require_relative '../../../lib/engines/functest/test_loader'
require 'tmpdir'

describe AutoHCK::Functest::TestLoader do
  let(:logger) { MonoLogger.new(File::NULL) }
  let(:project) { instance_double(AutoHCK::Project, logger: logger) }

  def write_case(dir, name, json_body, ruby_body: nil)
    cases_dir = File.join(dir, 'cases', File.dirname(name))
    FileUtils.mkdir_p(cases_dir)
    base = File.join(dir, 'cases', name)
    File.write("#{base}.json", json_body)
    File.write("#{base}.rb", ruby_body) if ruby_body
  end

  def factory_ruby(marker)
    <<~RUBY
      module AutoHCK
        module Functest
          module DynamicTests
            klass = Class.new(AutoHCK::Functest::DynamicTest) do
              define_singleton_method(:factory_marker) { #{marker.inspect} }
            end
            DynamicTests.register(__FILE__, klass)
          end
        end
      end
    RUBY
  end

  describe '#load_test with dynamic cases' do
    it 'attaches dynamic_path when dynamic is true and the sibling .rb exists' do
      Dir.mktmpdir('functest_dynamic') do |dir|
        write_case(
          dir,
          'qmp/sample_dynamic',
          <<~JSON,
            {
              "name": "sample_dynamic",
              "dynamic": true
            }
          JSON
          ruby_body: factory_ruby('sample_dynamic')
        )

        loader = described_class.new(project, dir)
        test = loader.load_test('qmp/sample_dynamic')

        expect(test.dynamic).to be(true)
        expect(test.dynamic_path).to eq(File.expand_path('cases/qmp/sample_dynamic.rb', dir))
        expect(test.test_steps).to eq([])
      end
    end

    it 'raises when dynamic is true but the sibling .rb is missing' do
      Dir.mktmpdir('functest_dynamic') do |dir|
        write_case(
          dir,
          'missing_rb',
          <<~JSON
            {
              "name": "missing_rb",
              "dynamic": true
            }
          JSON
        )

        loader = described_class.new(project, dir)
        expect { loader.load_test('missing_rb') }.to raise_error(
          AutoHCK::InvalidConfigFile, /requires .*missing_rb\.rb/
        )
      end
    end

    it 'allows omitting test_steps when dynamic is true' do
      Dir.mktmpdir('functest_dynamic') do |dir|
        write_case(
          dir,
          'dyn_no_steps',
          <<~JSON,
            { "name": "dyn_no_steps", "dynamic": true }
          JSON
          ruby_body: factory_ruby('dyn_no_steps')
        )

        loader = described_class.new(project, dir)
        test = loader.load_test('dyn_no_steps')
        expect(test.test_steps).to eq([])
      end
    end

    it 'rejects omitted test_steps when dynamic is false' do
      Dir.mktmpdir('functest_dynamic') do |dir|
        write_case(
          dir,
          'plain_missing_steps',
          <<~JSON
            { "name": "plain_missing_steps" }
          JSON
        )

        loader = described_class.new(project, dir)
        expect { loader.load_test('plain_missing_steps') }.to raise_error(
          AutoHCK::InvalidConfigFile, /must include test_steps/
        )
      end
    end

    it 'leaves dynamic false for ordinary JSON cases' do
      Dir.mktmpdir('functest_dynamic') do |dir|
        write_case(
          dir,
          'plain',
          <<~JSON
            {
              "name": "plain",
              "test_steps": [
                { "desc": "noop", "host_run": "true" }
              ]
            }
          JSON
        )

        loader = described_class.new(project, dir)
        test = loader.load_test('plain')

        expect(test.dynamic).to be(false)
        expect(test.dynamic_path).to be_nil
      end
    end
  end

  describe '.load_dynamic_test_class' do
    it 'returns the DynamicTest subclass registered for the path' do
      Dir.mktmpdir('functest_dynamic') do |dir|
        write_case(
          dir,
          'factory_ok',
          <<~JSON,
            { "name": "factory_ok", "dynamic": true }
          JSON
          ruby_body: factory_ruby('factory_ok')
        )

        loader = described_class.new(project, dir)
        test = loader.load_test('factory_ok')
        klass = described_class.load_dynamic_test_class(test)

        expect(klass).to be < AutoHCK::Functest::DynamicTest
        expect(klass.factory_marker).to eq('factory_ok')
      end
    end

    it 'keeps distinct factories for the same basename under different paths' do
      Dir.mktmpdir('functest_dynamic') do |dir|
        write_case(dir, 'a/probe', '{ "name": "a_probe", "dynamic": true }',
                   ruby_body: factory_ruby('a'))
        write_case(dir, 'b/probe', '{ "name": "b_probe", "dynamic": true }',
                   ruby_body: factory_ruby('b'))

        loader = described_class.new(project, dir)
        test_a = loader.load_test('a/probe')
        test_b = loader.load_test('b/probe')

        klass_a = described_class.load_dynamic_test_class(test_a)
        klass_b = described_class.load_dynamic_test_class(test_b)
        klass_a_again = described_class.load_dynamic_test_class(test_a)

        expect(klass_a.factory_marker).to eq('a')
        expect(klass_b.factory_marker).to eq('b')
        expect(klass_a_again).to be(klass_a)
        expect(klass_a).not_to be(klass_b)
      end
    end

    it 'raises when the factory is missing' do
      Dir.mktmpdir('functest_dynamic') do |dir|
        write_case(
          dir,
          'no_factory',
          <<~JSON,
            { "name": "no_factory", "dynamic": true }
          JSON
          ruby_body: "# no DynamicTests.register call\n"
        )

        loader = described_class.new(project, dir)
        test = loader.load_test('no_factory')
        expect { described_class.load_dynamic_test_class(test) }.to raise_error(
          AutoHCK::InvalidConfigFile, /No DynamicTests factory registered/
        )
      end
    end

    it 'raises when a registered factory is not a DynamicTest subclass' do
      path = File.expand_path('not_a_dynamic_test.rb')
      begin
        AutoHCK::Functest::DynamicTests.instance_variable_get(:@factories)[path] = String
        expect { AutoHCK::Functest::DynamicTests.lookup(path) }.to raise_error(
          AutoHCK::InvalidConfigFile, /must be a DynamicTest subclass/
        )
      ensure
        AutoHCK::Functest::DynamicTests.instance_variable_get(:@factories).delete(path)
      end
    end
  end
end
