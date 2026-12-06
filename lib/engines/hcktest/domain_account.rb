# typed: true
# frozen_string_literal: true

module AutoHCK
  class HCKTest
    # Host credentials for AD operations during setup.
    class DomainAccount
      ADMINISTRATOR = 'Administrator'

      attr_reader :username, :password

      def initialize(project)
        controller = project.engine_platform.domain_controller
        @username = "#{controller.netbios_name}\\#{ADMINISTRATOR}"
        @password = project.config['domain_password']
        return if @password.is_a?(String) && !@password.strip.empty?

        raise InvalidConfigFile, 'Domain support requires domain_password in config.json (or its host override)'
      end
    end
  end
end
