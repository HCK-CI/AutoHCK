# typed: strict
# frozen_string_literal: true

module AutoHCK
  module Models
    class DomainController < T::Struct
      extend T::Sig

      const :name, String
      const :domain, String

      # Windows computer and NetBIOS names have a 15-character limit.
      NETBIOS_NAME = /\A(?!\d+\z)[a-z0-9](?:[a-z0-9-]{0,13}[a-z0-9])?\z/i
      DNS_LABEL = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/i

      sig { void }
      def validate!
        raise InvalidConfigFile, 'Invalid DC computer name' unless NETBIOS_NAME.match?(name)

        labels = domain.split('.', -1)
        return if domain.size <= 253 && labels.size >= 2 && labels.all?(DNS_LABEL) && NETBIOS_NAME.match?(netbios_name)

        raise InvalidConfigFile, 'Invalid DC DNS or NetBIOS domain name'
      end

      sig { returns(String) }
      def netbios_name
        domain.partition('.').first.upcase
      end
    end
  end
end
