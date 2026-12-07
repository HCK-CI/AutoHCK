# typed: true
# frozen_string_literal: true

module AutoHCK
  class HCKTest
    # Host credentials for AD operations during setup.
    class DomainAccount
      ADMINISTRATOR = 'Administrator'

      attr_reader :domain, :username, :password

      def self.resolve_parameter(value, account)
        resolved = case value
                   when '@domain_name@' then account&.domain
                   when '@domain_admin@' then account && ADMINISTRATOR
                   when '@domain_password@' then account&.password
                   else return value
                   end
        resolved || raise(InvalidConfigFile, "Test parameter #{value} requires an active domain session")
      end

      def initialize(project)
        controller = project.engine_platform.domain_controller
        @domain = controller.domain
        @username = "#{controller.netbios_name}\\#{ADMINISTRATOR}"
        @password = project.config['domain_password']
        return if @password.is_a?(String) && !@password.strip.empty?

        raise InvalidConfigFile, 'Domain support requires domain_password in config.json (or its host override)'
      end
    end
  end
end
