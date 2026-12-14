require 'test_helper'
require 'registration/registration_api'

class RegistrationHttpConfigTest < Test::Unit::TestCase
  include Rack::Test::Methods

  def app
    # Mirrors modules/registration/http_config.ru so both mount paths are covered.
    Rack::Builder.new do
      map '/register' do
        run Proxy::Registration::Api
      end

      map '/api/register' do
        run Proxy::Registration::Api
      end
    end
  end

  def setup
    @foreman_url = 'http://foreman.example.com'
    Proxy::SETTINGS.stubs(:foreman_url).returns(@foreman_url)
    Proxy::Registration::Api.registration_script_cache.clear
    Proxy::Registration::Api::KEY_MUTEXES.clear
    require 'registration/registration_plugin'
    Proxy::Registration::Plugin.load_test_settings
  end

  def test_register_passes_through_to_foreman_register
    stub_request(:get, "#{@foreman_url}/register").to_return(body: 'template')

    get '/register'
    assert last_response.ok?
    assert_match('template', last_response.body)
  end

  def test_api_register_passes_through_to_foreman_api_register
    stub_request(:get, "#{@foreman_url}/api/register").to_return(body: 'template')

    get '/api/register'
    assert last_response.ok?
    assert_match('template', last_response.body)
  end
end
