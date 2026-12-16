require 'test_helper'
require 'json'
require 'socket'
require 'uri'
require 'bmc/bmc_plugin'
require 'bmc/bmc_api'

# Exercises the BMC API against Sushy Tools' stateful Redfish fake driver.
class BmcRedfishLiveIntegrationTest < Test::Unit::TestCase
  include Rack::Test::Methods

  SUSHY_USERNAME = ENV.fetch('REDFISH_SUSHY_TEST_USERNAME', 'redfish').freeze
  SUSHY_PASSWORD = ENV.fetch('REDFISH_SUSHY_TEST_PASSWORD', 'redfish').freeze

  def self.host
    ENV.fetch('REDFISH_SUSHY_TEST_HOST') do
      "127.0.0.1:#{ENV.fetch('REDFISH_SUSHY_TEST_PORT', '18444')}"
    end
  end

  def self.startup
    host = self.host
    uri = URI("https://#{host}/")
    Socket.tcp(uri.host, uri.port, connect_timeout: 2) {}
  rescue Errno::ECONNREFUSED, Errno::EHOSTUNREACH, SocketError => e
    abort "No Sushy Redfish emulator is reachable at #{host}. " \
          'Run bundle exec rake test:redfish_integration to start it. ' \
          "#{e.message}"
  end

  def app
    Rack::Builder.new do
      map '/bmc' do
        run Proxy::BMC::Api
      end
    end
  end

  def setup
    WebMock.allow_net_connect!
  end

  def teardown
    WebMock.disable_net_connect!
  end

  def test_stateful_bmc_and_basic_auth_through_bmc_api
    with_emulator do |host|
      exercise_bmc_api(host, 'off', 'lit')
    end
  end

  def test_rejects_invalid_redfish_credentials
    with_emulator(username: 'wrong-user', password: 'wrong-password') do |host|
      get "/bmc/#{host}/test"

      assert_equal 400, last_response.status, last_response.body
      assert_match(/invalid credentials/i, last_response.body)
    end
  end

  def test_power_reset_uses_computer_system_reset_action
    with_emulator do |host|
      put "/bmc/#{host}/chassis/power/reset"
      assert_equal 200, last_response.status, last_response.body

      # The fake driver records ForceRestart as Off. Restore the system for the next test.
      get "/bmc/#{host}/chassis/power/status"
      assert_response_result('off')

      put "/bmc/#{host}/chassis/power/on"
      assert_equal 200, last_response.status, last_response.body
      assert_power_status(host, 'on')
    end
  end

  def test_power_off_and_on_update_power_status
    with_emulator do |host|
      put "/bmc/#{host}/chassis/power/off"
      assert_equal 200, last_response.status, last_response.body

      assert_power_status(host, 'off')

      put "/bmc/#{host}/chassis/power/on"
      assert_equal 200, last_response.status, last_response.body

      assert_power_status(host, 'on')
    end
  end

  def test_rejects_self_signed_certificate_when_verification_is_enabled
    with_emulator(verify_ssl: true) do |host|
      get "/bmc/#{host}/chassis/power/status"

      assert_equal 400, last_response.status, last_response.body
      assert_match(/certificate|SSL/i, last_response.body)
    end
  end

  private

  def with_emulator(username: SUSHY_USERNAME, password: SUSHY_PASSWORD, verify_ssl: false)
    Proxy::BMC::Plugin.load_test_settings(
      bmc_default_provider: 'redfish',
      redfish_verify_ssl: verify_ssl
    )
    authorize username, password

    yield self.class.host
  end

  def exercise_bmc_api(host, initial_state, active_state)
    get "/bmc/#{host}/test"
    assert_response_result(true)

    get "/bmc/#{host}/chassis/power/status"
    assert_response_result('on')

    put "/bmc/#{host}/chassis/identify/off"
    assert_equal 200, last_response.status, last_response.body

    get "/bmc/#{host}/chassis/identify/status"
    assert_response_result(initial_state)

    put "/bmc/#{host}/chassis/identify/on"
    assert_equal 200, last_response.status, last_response.body

    get "/bmc/#{host}/chassis/identify/status"
    assert_response_result(active_state)

    put "/bmc/#{host}/chassis/identify/off"
    assert_equal 200, last_response.status, last_response.body

    get "/bmc/#{host}/chassis/identify/status"
    assert_response_result('off')
  end

  def assert_response_result(expected)
    assert_equal 200, last_response.status, last_response.body
    assert_equal expected, JSON.parse(last_response.body).fetch('result')
  end

  def assert_power_status(host, expected, timeout: 15)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    actual = nil

    loop do
      get "/bmc/#{host}/chassis/power/status"
      break unless last_response.status == 200

      actual = JSON.parse(last_response.body).fetch('result')
      break if actual == expected
      break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.25
    end

    assert_equal 200, last_response.status, last_response.body
    assert_equal expected, actual
  end
end
