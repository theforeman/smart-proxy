require 'test_helper'
require 'registration/registration_api'

class RegistrationHttpConfigTest < Test::Unit::TestCase
  include Rack::Test::Methods

  def app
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

  def test_register_forwards_to_foreman_register
    stub_request(:get, "#{@foreman_url}/register").to_return(body: 'template')

    get '/register'
    assert last_response.ok?
    assert_match('template', last_response.body)
  end

  def test_api_register_forwards_to_foreman_api_register
    stub_request(:get, "#{@foreman_url}/api/register").to_return(body: 'template')

    get '/api/register'
    assert last_response.ok?
    assert_match('template', last_response.body)
  end

  def test_register_callback_url_keeps_proxy_base
    stub_request(:get, %r{#{@foreman_url}/register}).to_return(body: 'template')

    get '/register', {}, { 'REQUEST_URI' => 'https://proxy.example.com:8443/register' }

    assert_requested(:get, %r{#{@foreman_url}/register}) do |request|
      query = Rack::Utils.parse_query(URI(request.uri).query)
      query['url'] == 'https://proxy.example.com:8443'
    end
  end

  def test_api_register_callback_url_omits_api_prefix
    stub_request(:get, %r{#{@foreman_url}/api/register}).to_return(body: 'template')

    get '/api/register', {}, { 'REQUEST_URI' => 'https://proxy.example.com:8443/api/register' }

    assert_requested(:get, %r{#{@foreman_url}/api/register}) do |request|
      query = Rack::Utils.parse_query(URI(request.uri).query)
      query['url'] == 'https://proxy.example.com:8443'
    end
  end
end
