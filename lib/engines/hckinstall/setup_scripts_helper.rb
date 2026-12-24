# typed: true
# frozen_string_literal: true

# AutoHCK module
module AutoHCK
  # Helper module
  module Helper
    extend T::Sig

    SUPPORTED_CONFIG = {
      kit_type: '',
      hlk_kit_ver: '',
      skip_hlk_install: '',
      remove_gui: '',
      debug: '',
      no_reboot_after_bugcheck: '',
      dc_name: '',
      dc_domain: '',
      dc_ip: '',
      vmnames: []
    }.freeze

    sig { params(workspace_hlk_setup_scripts_path: Pathname, hck_setup_scripts_template_path: Pathname).void }
    def copy_setup_scripts_template(workspace_hlk_setup_scripts_path, hck_setup_scripts_template_path)
      FileUtils.copy_entry(hck_setup_scripts_template_path, workspace_hlk_setup_scripts_path)
    end

    sig { params(config: T::Hash[Symbol, T.untyped]).void }
    def validate_setup_scripts_config(config)
      extra_keys = (config.keys - SUPPORTED_CONFIG.keys)
      return if extra_keys.empty?

      Kernel.raise(AutoHCKError, "Undefined HLK setup scripts configs: #{extra_keys.join(', ')}.")
    end

    sig { params(url: String, kit: String, workspace_hlk_setup_scripts_path: Pathname).returns(String) }
    def download_kit_installer(url, kit, workspace_hlk_setup_scripts_path)
      dw = Downloader.new(@logger)

      FileUtils.mkdir_p(workspace_hlk_setup_scripts_path.join('Kits'))
      kit_setup_path = workspace_hlk_setup_scripts_path.join('Kits', "#{kit}Setup")
      temp_path = "#{kit_setup_path}.tmp"

      dw.download(url, temp_path)

      file_type = File.read(temp_path, 2) == 'MZ' ? 'exe' : 'iso'

      kit_path = "#{kit_setup_path}.#{file_type}"
      FileUtils.mv(temp_path, kit_path)

      kit_path
    end

    sig { params(workspace_hlk_setup_scripts_path: Pathname, extra_software_path: String, sw_names: T::Array[String]).void }
    def copy_extra_software(workspace_hlk_setup_scripts_path, extra_software_path, sw_names)
      workspace_extra_software_path = workspace_hlk_setup_scripts_path.join('extra-software')
      FileUtils.mkdir_p(workspace_extra_software_path)

      sw_names.each do |name|
        FileUtils.cp_r(Pathname.new(extra_software_path).join(name),
                       workspace_extra_software_path.join(name))
      end
    end

    # This method processes config and replaces values with PowerShell variables
    # There is no way to reduce the length of this method
    # without just creating a new method for each value type
    # that makes the code more complex and less readable
    # These are just the value types that are supported
    # and should be kept together for readability
    # rubocop:disable Metrics/AbcSize,Metrics/MethodLength
    sig { params(workspace_hlk_setup_scripts_path: Pathname, config: T::Hash[Symbol, T.untyped]).void }
    def create_setup_scripts_config(workspace_hlk_setup_scripts_path, config)
      validate_setup_scripts_config(config)

      File.open(workspace_hlk_setup_scripts_path.join('args.ps1'), 'w') do |args_file|
        config.each do |k, v|
          key = k.to_s.upcase.gsub(/[^0-9a-z]/i, '')
          case v
          when true, false
            value = "$#{v}"
          when String
            value = "'#{v}'"
          when Integer
            value = v
          when Array
            items = v.map { |item| "'#{item.to_s.gsub("'", "''")}'" }.join(', ')
            value = "@(#{items})"
          else
            @logger.fatal("Unexpected value #{v} for config")
            Kernel.raise(AutoHCKError, "Unexpected value #{v} for config")
          end

          args_file.write("$#{key} = #{value}\n")
        end
      end
    end
    # rubocop:enable Metrics/AbcSize,Metrics/MethodLength
  end
end
