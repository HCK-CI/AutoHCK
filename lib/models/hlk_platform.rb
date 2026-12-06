# typed: strict
# frozen_string_literal: true

module AutoHCK
  module Models
    class HLKPlatformClientsOptions < T::Struct
      extend T::Sig
      extend JsonHelper

      prop :viommu_state, T.nilable(T::Boolean)
      prop :enlightenments_state, T.nilable(T::Boolean)
      prop :vbs_state, T.nilable(T::Boolean)
      prop :vsm_state, T.nilable(T::Boolean)
      prop :secure_boot, T.nilable(T::Boolean)
      prop :ctrl_net_device, T.nilable(String)
      prop :fw_type, T.nilable(String)
      prop :attach_debug_net, T.nilable(T::Boolean)
      prop :attach_devices_by_role, T.nilable(T::Hash[String, T::Array[String]])

      # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      # There is no way to reduce the ABC size of this method
      sig { params(other: HLKPlatformClientsOptions).void }
      def merge!(other)
        self.viommu_state = other.viommu_state unless other.viommu_state.nil?
        self.enlightenments_state = other.enlightenments_state unless other.enlightenments_state.nil?
        self.vbs_state = other.vbs_state unless other.vbs_state.nil?
        self.vsm_state = other.vsm_state unless other.vsm_state.nil?
        self.secure_boot = other.secure_boot unless other.secure_boot.nil?
        self.ctrl_net_device = other.ctrl_net_device unless other.ctrl_net_device.nil?
        self.fw_type = other.fw_type unless other.fw_type.nil?
        self.attach_debug_net = other.attach_debug_net unless other.attach_debug_net.nil?
        self.attach_devices_by_role = other.attach_devices_by_role unless other.attach_devices_by_role.nil?
      end
      # rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
    end

    class HLKClient < T::Struct
      extend T::Sig
      extend JsonHelper

      const :name, String
      const :role, T.nilable(String)
      const :cpus, T.nilable(Integer)
      const :memory_gb, T.nilable(Integer)
      const :winrm_addr, T.nilable(String)
      const :winrm_port, T.nilable(Integer)
      const :image, T.nilable(String)
      const :client_iso, T.nilable(String)
      const :arch, T.nilable(String)
    end

    class HLKPlatform < T::Struct
      extend T::Sig
      extend JsonHelper

      prop :short, T.nilable(String)

      const :name, String
      const :client_iso, T.nilable(String)
      const :kit, String
      const :setupmanager, String
      const :fw_type, String, default: 'uefi'
      const :tpm_state, T::Boolean, default: false
      const :enlightenments_state, T.nilable(T::Boolean)
      const :cpu, T.nilable(String)
      const :clients_options, HLKPlatformClientsOptions, factory: -> { HLKPlatformClientsOptions.new }
      const :st_image, T.nilable(String)
      const :domain_controller, T.nilable(DomainController)
      const :disable_credential_guard_for_domain_clients, T::Boolean, default: false
      const :client_arch, T.nilable(String)
      const :clients, T::Hash[String, HLKClient]
      const :extra_software, T::Array[String], default: []
      const :attach_devices, T::Array[String], default: []

      # client_id is the client's 1-based position in the clients map.
      sig { params(client_id: Integer).returns(T.nilable(HLKClient)) }
      def client_for_id(client_id)
        role_id = clients.keys[client_id - 1]
        role_id && clients[role_id]
      end

      sig { params(hash: T::Hash[String, T.untyped], strict: T::Boolean).void }
      # This is Sorbet function, so we can't change the signature
      # rubocop:disable Style/OptionalBooleanParameter
      def deserialize(hash, strict = false)
        super

        validate_domain_options
        validate_qemuhck if setupmanager == 'qemuhck'
      end
      # rubocop:enable Style/OptionalBooleanParameter

      private

      sig { void }
      def validate_domain_options
        if domain_controller && setupmanager != 'qemuhck'
          raise InvalidConfigFile, 'Domain controller support requires the qemuhck setup manager'
        end
        if disable_credential_guard_for_domain_clients && !domain_controller
          raise InvalidConfigFile, 'Disabling Credential Guard for domain clients requires a domain controller'
        end

        domain_controller&.validate!
      end

      sig { void }
      def validate_qemuhck
        raise(InvalidConfigFile, 'HLKPlatform: st_image is required for qemuhck') if st_image.nil?

        if clients.values.any? { |client| client.client_iso.nil? } && client_iso.nil?
          raise(InvalidConfigFile, 'HLKPlatform: client_iso is required for all clients or for the platform')
        end

        clients.each_value { |client| validate_qemuhck_client(client) }
      end

      sig { params(client: HLKClient).void }
      def validate_qemuhck_client(client)
        raise(InvalidConfigFile, 'HLKPlatform: client.role is required for qemuhck') if client.role.nil?
        raise(InvalidConfigFile, 'HLKPlatform: client.cpus is required for qemuhck') if client.cpus.nil?
        raise(InvalidConfigFile, 'HLKPlatform: client.memory_gb is required for qemuhck') if client.memory_gb.nil?
        raise(InvalidConfigFile, 'HLKPlatform: client.winrm_addr is required for qemuhck') if client.winrm_addr.nil?
        raise(InvalidConfigFile, 'HLKPlatform: client.image is required for qemuhck') if client.image.nil?
      end
    end
  end
end
