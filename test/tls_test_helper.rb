require 'openssl'
require 'tmpdir'

# Generates real certificates using the OpenSSL library loaded by the tests.
module TLSCertificateFixtures
  def teardown
    super
  ensure
    FileUtils.remove_entry(@tls_directory) if @tls_directory
  end

  private

  def create_tls_certificates(algorithm)
    # Only key generation is a capability check. Certificate and TLS failures
    # after this point must fail the test, rather than turn into omissions.
    ca = generate_tls_certificate('Test CA', algorithm: algorithm, certificate_authority: true)
    server = generate_tls_certificate('localhost', algorithm: algorithm, issuer: ca, purpose: 'serverAuth', subject_alt_name: 'DNS:localhost,IP:127.0.0.1')
    client = generate_tls_certificate('client.example.com', algorithm: algorithm, issuer: ca, purpose: 'clientAuth')
    untrusted_ca = generate_tls_certificate('Untrusted CA', algorithm: algorithm, certificate_authority: true)
    untrusted_client = generate_tls_certificate('untrusted.example.com', algorithm: algorithm, issuer: untrusted_ca, purpose: 'clientAuth')

    materials = {
      ca_certificate: ca[0],
      server_certificate: server[0],
      server_key: server[1],
      client_certificate: client[0],
      client_key: client[1],
      untrusted_ca_certificate: untrusted_ca[0],
      untrusted_client_certificate: untrusted_client[0],
      untrusted_client_key: untrusted_client[1],
    }
    @tls_directory = Dir.mktmpdir('proxy-tls-')
    @tls_files = materials.each_with_object({}) do |(name, material), files|
      path = File.join(@tls_directory, "#{name}.pem")
      pem = material.respond_to?(:private_to_pem) ? material.private_to_pem : material.to_pem
      File.write(path, pem, perm: 0o600)
      files[name] = path
    end
  end

  def generate_tls_key(algorithm)
    return OpenSSL::PKey::RSA.new(2048) if algorithm == 'RSA'

    # Older openssl gems do not expose the generic key-generation API.
    unless OpenSSL::PKey.respond_to?(:generate_key)
      raise OpenSSL::PKey::PKeyError, 'OpenSSL::PKey.generate_key is unavailable'
    end

    OpenSSL::PKey.generate_key(algorithm)
  rescue OpenSSL::PKey::PKeyError => e
    raise unless algorithm == 'ML-DSA-87'

    message = "ML-DSA-87 is unavailable in this Ruby/OpenSSL build: #{e.message}"
    flunk(message) if ENV['SMART_PROXY_REQUIRE_ML_DSA'] == '1'
    omit(message)
  end

  # Return [certificate, private_key], also accepted as the issuer of another
  # certificate so tests can construct roots, intermediates and leaf chains.
  def generate_tls_certificate(name, algorithm: 'RSA', certificate_authority: false, issuer: nil, serial: OpenSSL::BN.rand(128).to_i, purpose: nil, subject_alt_name: nil)
    key = generate_tls_key(algorithm)
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = serial
    certificate.subject = OpenSSL::X509::Name.parse("/CN=#{name}")
    certificate.issuer = issuer ? issuer[0].subject : certificate.subject
    certificate.public_key = key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600

    factory = OpenSSL::X509::ExtensionFactory.new
    factory.subject_certificate = certificate
    factory.issuer_certificate = issuer ? issuer[0] : certificate
    certificate.add_extension(factory.create_extension('basicConstraints', certificate_authority ? 'CA:TRUE' : 'CA:FALSE', true))
    usage = if certificate_authority
              'keyCertSign,cRLSign'
            elsif algorithm == 'RSA'
              'digitalSignature,keyEncipherment'
            else
              'digitalSignature'
            end
    certificate.add_extension(factory.create_extension('keyUsage', usage, true))
    certificate.add_extension(factory.create_extension('subjectKeyIdentifier', 'hash'))
    certificate.add_extension(factory.create_extension('extendedKeyUsage', purpose)) if purpose
    certificate.add_extension(factory.create_extension('subjectAltName', subject_alt_name)) if subject_alt_name
    # ML-DSA specifies its own digest; RSA needs an explicit one.
    digest = (algorithm == 'RSA') ? OpenSSL::Digest.new('SHA256') : nil
    certificate.sign(issuer ? issuer[1] : key, digest)
    [certificate, key]
  end

  def tls_certificate(name)
    OpenSSL::X509::Certificate.new(File.read(@tls_files.fetch(name)))
  end

  def tls_key(name)
    OpenSSL::PKey.read(File.read(@tls_files.fetch(name)))
  end
end
