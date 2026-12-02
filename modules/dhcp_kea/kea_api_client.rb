require 'net/http'
require 'uri'
require 'json'

module Proxy::DHCP::Kea
  class KeaApiClient
    include Proxy::Log

    RESULT_SUCCESS = 0
    RESULT_ERROR = 1
    RESULT_UNSUPPORTED = 2
    RESULT_EMPTY = 3

    PAGE_SIZE = 1000

    RETRYABLE_READ_COMMANDS = %w[
      reservation-get
      reservation-get-page
      lease4-get
      lease4-get-all
    ].freeze

    DB_CONNECTION_ERROR = 'fatal database error or connectivity lost'.freeze
    MAX_DB_RETRIES = 2
    DB_RETRY_DELAY = 1

    attr_reader :api_url, :username, :password, :verify_ssl, :timeout, :ca_file

    def initialize(api_url, username = nil, password = nil, verify_ssl: true, timeout: 5, ca_file: nil)
      @api_url = URI.parse(api_url)
      @username = username
      @password = password
      @verify_ssl = verify_ssl
      @timeout = timeout
      @ca_file = ca_file
    end

    def send_command(command, arguments = nil)
      payload = {'command' => command, 'service' => ['dhcp4']}
      payload['arguments'] = arguments if arguments

      retries = 0

      loop do
        logger.debug "Sending Kea command '#{command}' with arguments #{arguments.inspect}"

        response = http_post(payload)
        result = response.first if response.is_a?(Array)

        unless result.is_a?(Hash) && result.key?('result')
          raise Proxy::DHCP::Error, "Unexpected Kea API response for '#{command}'"
        end

        case result['result']
        when RESULT_SUCCESS
          return result['arguments'] || {}
        when RESULT_EMPTY
          return nil
        when RESULT_UNSUPPORTED
          raise Proxy::DHCP::Error,
                "Kea command '#{command}' is not supported, is the required hook library loaded? #{result['text']}"
        else
          if result['result'] == RESULT_ERROR &&
             RETRYABLE_READ_COMMANDS.include?(command) &&
             result['text'].to_s.include?(DB_CONNECTION_ERROR) &&
             retries < MAX_DB_RETRIES
            retries += 1
            logger.warn "Kea command '#{command}' failed due to database connectivity, retrying (#{retries}/#{MAX_DB_RETRIES})"
            sleep DB_RETRY_DELAY
            next
          end

          raise Proxy::DHCP::Error, "Kea command '#{command}' failed: #{result['text']}"
        end
      end
    end

    def subnets
      config = send_command('config-get')['Dhcp4'] || {}
      shared = (config['shared-networks'] || []).flat_map { |network| network['subnet4'] || [] }
      (config['subnet4'] || []) + shared
    end

    def reservations(subnet_id)
      hosts = []
      arguments = {'subnet-id' => subnet_id, 'limit' => PAGE_SIZE}
      loop do
        page = send_command('reservation-get-page', arguments)
        break if page.nil? || page['count'].to_i.zero?
        hosts.concat(page['hosts'])
        arguments = arguments.merge(page['next'])
      end
      hosts
    end

    def reservation_by_ip(subnet_id, ip_address)
      send_command('reservation-get', 'subnet-id' => subnet_id, 'ip-address' => ip_address)
    end

    def reservation_by_mac(subnet_id, mac_address)
      send_command('reservation-get', 'subnet-id' => subnet_id, 'identifier-type' => 'hw-address', 'identifier' => mac_address)
    end

    def add_reservation(reservation)
      send_command('reservation-add', 'reservation' => reservation)
    end

    def delete_reservation(subnet_id, mac_address)
      result = send_command('reservation-del', 'subnet-id' => subnet_id, 'identifier-type' => 'hw-address', 'identifier' => mac_address)

      logger.warn "Kea did not delete reservation for MAC #{mac_address} in subnet #{subnet_id}" if result.nil?
      result
    end

    def leases(subnet_id)
      result = send_command('lease4-get-all', 'subnets' => [subnet_id])
      result ? result['leases'] : []
    end

    def lease_by_ip(ip_address)
      send_command('lease4-get', 'ip-address' => ip_address)
    end

    def lease_by_mac(subnet_id, mac_address)
      send_command('lease4-get', 'subnet-id' => subnet_id, 'identifier-type' => 'hw-address', 'identifier' => mac_address)
    end

    def delete_lease(ip_address)
      result = send_command('lease4-del', 'ip-address' => ip_address)

      logger.warn "Kea did not delete lease for IP #{ip_address}" if result.nil?
      result
    end

    private

    def http_post(payload)
      http = Net::HTTP.new(api_url.host, api_url.port)
      http.use_ssl = (api_url.scheme == 'https')
      http.verify_mode = verify_ssl ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE
      http.ca_file = ca_file if verify_ssl && ca_file
      http.open_timeout = timeout
      http.read_timeout = timeout

      request = Net::HTTP::Post.new(api_url.request_uri, 'Content-Type' => 'application/json')
      request.basic_auth(username, password) if username && password
      request.body = payload.to_json

      response = http.request(request)
      raise Proxy::DHCP::Error, "Kea API request failed: #{response.code} #{response.message}" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    rescue JSON::ParserError => e
      raise Proxy::DHCP::Error, "Failed to parse Kea API response: #{e.message}"
    rescue SystemCallError, Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError => e
      raise Proxy::DHCP::Error, "Unable to connect to Kea API at #{api_url}: #{e.message}"
    end
  end
end
