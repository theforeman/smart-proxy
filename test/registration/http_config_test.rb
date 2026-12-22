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
        run Proxy::Registration::VersionedApi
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

  def assert_forwarded_callback_url(foreman_path, request_uri, expected_url)
    stub_request(:get, /#{@foreman_url}#{foreman_path}/).to_return(body: 'template')

    get foreman_path, {}, { 'REQUEST_URI' => request_uri }

    assert_requested(:get, /#{@foreman_url}#{foreman_path}/) do |request|
      query = Rack::Utils.parse_query(URI(request.uri).query)
      query['url'] == expected_url
    end
  end

  def test_register_get_forwards_to_foreman_register
    stub_request(:get, "#{@foreman_url}/register").to_return(body: 'template')

    get '/register'
    assert last_response.ok?
    assert_match('template', last_response.body)
  end

  def test_register_post_forwards_to_foreman_register
    stub_request(:post, "#{@foreman_url}/register").to_return(body: 'template')

    post '/register'
    assert last_response.ok?
    assert_match('template', last_response.body)
  end

  def test_api_register_get_forwards_to_foreman_api_register
    stub_request(:get, "#{@foreman_url}/api/register").to_return(body: 'template')

    get '/api/register'
    assert last_response.ok?
    assert_match('template', last_response.body)
  end

  def test_api_register_post_forwards_to_foreman_api_register
    stub_request(:post, "#{@foreman_url}/api/register").to_return(body: 'template')

    post '/api/register'
    assert last_response.ok?
    assert_match('template', last_response.body)
  end

  def test_register_callback_url_keeps_proxy_base
    assert_forwarded_callback_url(
      '/register',
      'https://proxy.example.com:8443/register',
      'https://proxy.example.com:8443'
    )
  end

  def test_register_callback_url_with_trailing_slash
    assert_forwarded_callback_url(
      '/register',
      'https://proxy.example.com:8443/register/',
      'https://proxy.example.com:8443'
    )
  end

  def test_register_callback_url_with_query_string
    assert_forwarded_callback_url(
      '/register',
      'https://proxy.example.com:8443/register?organization_id=1',
      'https://proxy.example.com:8443'
    )
  end

  def test_api_register_callback_url_omits_api_prefix
    assert_forwarded_callback_url(
      '/api/register',
      'https://proxy.example.com:8443/api/register',
      'https://proxy.example.com:8443'
    )
  end

  def test_api_register_callback_url_with_trailing_slash
    assert_forwarded_callback_url(
      '/api/register',
      'https://proxy.example.com:8443/api/register/',
      'https://proxy.example.com:8443'
    )
  end

  def test_api_register_callback_url_with_query_string
    assert_forwarded_callback_url(
      '/api/register',
      'https://proxy.example.com:8443/api/register?organization_id=1',
      'https://proxy.example.com:8443'
    )
  end
end
