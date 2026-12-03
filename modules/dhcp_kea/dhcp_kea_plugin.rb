module Proxy::DHCP::Kea
  class Plugin < ::Proxy::Provider
    plugin :dhcp_kea, ::Proxy::VERSION

    capability 'dhcp_filename_ipv4'
    capability 'dhcp_filename_hostname'

    default_settings :dhcp_kea_verify_ssl => true,
                     :dhcp_kea_http_timeout => 5,
                     :blacklist_duration_seconds => 30 * 60

    validate :dhcp_kea_url,
             :url => {:missing_message => "Kea API URL is missing. Set 'dhcp_kea_url' in 'config/settings.d/dhcp_kea.yml' (see 'config/settings.d/dhcp_kea.yml.example')."}

    requires :dhcp, ::Proxy::VERSION

    load_classes do
      require 'dhcp_common/dhcp_common'
      require 'dhcp_common/server'
      require 'dhcp_common/free_ips'
      require 'dhcp_kea/kea_api_client'
      require 'dhcp_kea/dhcp_kea_main'
    end

    load_dependency_injection_wirings do |container_instance, settings|
      container_instance.singleton_dependency :kea_api_client, (lambda do
        ::Proxy::DHCP::Kea::KeaApiClient.new(
          settings[:dhcp_kea_url],
          settings[:dhcp_kea_username],
          settings[:dhcp_kea_password],
          verify_ssl: settings[:dhcp_kea_verify_ssl],
          timeout: settings[:dhcp_kea_http_timeout],
          ca_file: settings[:dhcp_kea_ssl_ca_file].to_s.empty? ? nil : settings[:dhcp_kea_ssl_ca_file]
        )
      end)

      container_instance.singleton_dependency :free_ips, -> { ::Proxy::DHCP::FreeIps.new(settings[:blacklist_duration_seconds]) }

      container_instance.dependency :dhcp_provider, (lambda do
        ::Proxy::DHCP::Kea::Provider.new(
          container_instance.get_dependency(:kea_api_client),
          settings[:subnets],
          container_instance.get_dependency(:free_ips)
        )
      end)
    end

    start_services :free_ips
  end
end
