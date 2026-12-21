require 'test_helper'
require 'net/http'
require 'tls_test_helper'

class SSLClientVerificationIntegrationTest < Test::Unit::TestCase
  include Proxy::IntegrationTestCase
  include TLSCertificateFixtures

  class TestAPIWithSSLClientAuth < ::Sinatra::Base
    helpers ::Proxy::Helpers
    authorize_with_ssl_client
    get('/') { 'Success' }
  end

  class TestPluginWithSSLClientAuth < ::Proxy::Plugin
    class << self
      def http_rackup
        'run SSLClientVerificationIntegrationTest::TestAPIWithSSLClientAuth'
      end
      alias_method :https_rackup, :http_rackup
    end
  end

  def test_http
    launch protocol: 'http', plugins: [TestPluginWithSSLClientAuth]
    res = Net::HTTP.get_response('localhost', '/', @settings.http_port)
    assert_kind_of Net::HTTPSuccess, res
    assert_equal 'Success', res.body
  end

  data('RSA' => 'RSA', 'ML-DSA-87' => 'ML-DSA-87')
  def test_https_no_client_cert(algorithm)
    launch_https(algorithm)
    res = https_client.get('/')
    assert_kind_of Net::HTTPForbidden, res
  end

  data('RSA' => 'RSA', 'ML-DSA-87' => 'ML-DSA-87')
  def test_https_cert_from_different_authority(algorithm)
    launch_https(algorithm)
    http = https_client
    http.cert = tls_certificate(:untrusted_client_certificate)
    http.key = tls_key(:untrusted_client_key)
    assert_raise OpenSSL::SSL::SSLError do
      http.get('/')
    end
  end

  data('RSA' => 'RSA', 'ML-DSA-87' => 'ML-DSA-87')
  def test_https_cert(algorithm)
    launch_https(algorithm)
    http = https_client
    http.cert = tls_certificate(:client_certificate)
    http.key = tls_key(:client_key)
    res = http.get('/')
    assert_kind_of Net::HTTPSuccess, res
    assert_equal 'Success', res.body
  end

  private

  def launch_https(algorithm)
    create_tls_certificates(algorithm)
    launch protocol: 'https', plugins: [TestPluginWithSSLClientAuth],
           settings: {
             ssl_private_key: @tls_files.fetch(:server_key),
             ssl_certificate: @tls_files.fetch(:server_certificate),
             ssl_ca_file: @tls_files.fetch(:ca_certificate),
           }
  end

  def https_client
    http = Net::HTTP.new('localhost', @settings.https_port)
    http.use_ssl = true
    http.ca_file = @tls_files.fetch(:ca_certificate)
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    http.open_timeout = 5
    http.read_timeout = 5
    http
  end
end
