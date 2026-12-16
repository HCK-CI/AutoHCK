# frozen_string_literal: true

module AutoHCK
  module Models
    extend AutoloadExtension

    autoload_relative :CommandInfo, 'models/command_info'
    autoload_relative :FileActionConfig, 'models/command_info'
    autoload_relative :DriverInstallMethods, 'models/driver_install_methods'
    autoload_relative :Driver, 'models/driver'
    autoload_relative :Extension, 'models/extension'
    autoload_relative :Kit, 'models/kit'
    autoload_relative :TestConfig, 'models/test_config'
    autoload_relative :HCKTestConfig, 'models/hcktest_config'
    autoload_relative :JsonHelper, 'models/json_helper'
    autoload_relative :HLKPlatformClientsOptions, 'models/hlk_platform'
    autoload_relative :HLKClient, 'models/hlk_platform'
    autoload_relative :DomainController, 'models/domain_controller'
    autoload_relative :HLKPlatform, 'models/hlk_platform'
    autoload_relative :ClientRole, 'models/client_role'
    autoload_relative :SVVPConfig, 'models/svvp_config'
    autoload_relative :QemuHCKDevice, 'models/qemuhck_device'
    autoload_relative :HLK, 'models/hlk'
    autoload_relative :TestResult, 'models/test_result'
  end
end
