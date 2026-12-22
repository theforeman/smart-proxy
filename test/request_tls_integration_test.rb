require 'test_helper'
require 'tls_test_helper'
require 'proxy/request'

class RequestTLSIntegrationTest < Test::Unit::TestCase
  include Proxy::IntegrationTestCase
  include TLSCertificateFixtures

  data('RSA' => 'RSA', 'ML-DSA-87' => 'ML-DSA-87')
  def test_authenticates_with_the_configured_client_certificate(algorithm)
    create_tls_certificates(algorithm)
    with_https_server do |port|
      request = foreman_request(port)
      response = send_get(request)
      assert_kind_of Net::HTTPSuccess, response
      assert_equal fingerprint(tls_certificate(:client_certificate)), response.body
    end
  end

  data('RSA' => 'RSA', 'ML-DSA-87' => 'ML-DSA-87')
  def test_rejects_an_untrusted_server(algorithm)
    create_tls_certificates(algorithm)
    with_https_server do |port|
      request = foreman_request(port)
      Proxy::SETTINGS.stubs(:foreman_ssl_ca).returns(@tls_files.fetch(:untrusted_ca_certificate))
      error = assert_raise OpenSSL::SSL::SSLError do
        send_get(request)
      end
      assert_match(/certificate verify failed/, error.message)
    end
  end

  data('RSA' => 'RSA', 'ML-DSA-87' => 'ML-DSA-87')
  def test_server_rejects_a_missing_client_certificate(algorithm)
    create_tls_certificates(algorithm)
    with_https_server do |port|
      request = foreman_request(port)
      Proxy::SETTINGS.stubs(:foreman_ssl_cert).returns(nil)
      Proxy::SETTINGS.stubs(:foreman_ssl_key).returns(nil)
      assert_raise OpenSSL::SSL::SSLError do
        send_get(request)
      end
    end
  end

  data('RSA' => 'RSA', 'ML-DSA-87' => 'ML-DSA-87')
  def test_server_rejects_an_untrusted_client_certificate(algorithm)
    create_tls_certificates(algorithm)
    with_https_server do |port|
      request = foreman_request(port)
      Proxy::SETTINGS.stubs(:foreman_ssl_cert).returns(@tls_files.fetch(:untrusted_client_certificate))
      Proxy::SETTINGS.stubs(:foreman_ssl_key).returns(@tls_files.fetch(:untrusted_client_key))
      assert_raise OpenSSL::SSL::SSLError do
        send_get(request)
      end
    end
  end

  private

  def foreman_request(port)
    Proxy::SETTINGS.stubs(:foreman_url).returns("https://localhost:#{port}")
    Proxy::SETTINGS.stubs(:foreman_ssl_ca).returns(@tls_files.fetch(:ca_certificate))
    Proxy::SETTINGS.stubs(:foreman_ssl_cert).returns(@tls_files.fetch(:client_certificate))
    Proxy::SETTINGS.stubs(:foreman_ssl_key).returns(@tls_files.fetch(:client_key))
    # Prevent fallback credentials from turning the missing-certificate control
    # into an authenticated request.
    Proxy::SETTINGS.stubs(:ssl_certificate).returns(nil)
    Proxy::SETTINGS.stubs(:ssl_private_key).returns(nil)
    Proxy::SETTINGS.stubs(:foreman_request_timeout).returns(5)
    Proxy::HttpRequest::ForemanRequest.new
  end

  def send_get(request)
    request.http.open_timeout = 5
    request.send_request(request.request_factory.create_get('/'))
  end

  def with_https_server
    ready = Queue.new
    server = WEBrick::HTTPServer.new(
      BindAddress: '127.0.0.1', Port: 0,
      SSLEnable: true,
      SSLCertificate: tls_certificate(:server_certificate),
      SSLPrivateKey: tls_key(:server_key),
      SSLCACertificateFile: @tls_files.fetch(:ca_certificate),
      SSLVerifyClient: OpenSSL::SSL::VERIFY_PEER | OpenSSL::SSL::VERIFY_FAIL_IF_NO_PEER_CERT,
      Logger: Logger.new(File::NULL), AccessLog: [],
      StartCallback: -> { ready << true }
    )
    server.mount_proc('/') do |request, response|
      response.body = fingerprint(request.client_cert)
    end
    thread = Thread.new { server.start }
    begin
      Timeout.timeout(5) { ready.pop }
      yield server.listeners.first.addr[1]
    ensure
      server.shutdown
      thread.join(5) || thread.kill.join
    end
  end

  def fingerprint(certificate)
    OpenSSL::Digest::SHA256.hexdigest(certificate.to_der)
  end
end
