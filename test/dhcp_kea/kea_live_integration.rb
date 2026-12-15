require 'test_helper'
require 'ipaddr'
require 'securerandom'
require 'socket'
require 'dhcp/dhcp'
require 'dhcp_common/dhcp_common'
require 'dhcp_common/free_ips'
require 'dhcp_kea/kea_api_client'
require 'dhcp_kea/dhcp_kea_main'

class DhcpKeaLiveIntegrationTest < Test::Unit::TestCase
  SUBNET = '192.168.122.0'.freeze

  def self.kea_client(timeout: 5)
    url = ENV.fetch('KEA_CONTROL_AGENT_URL') do
      "http://127.0.0.1:#{ENV.fetch('KEA_TEST_PORT', '18123')}/"
    end
    username = ENV.fetch('KEA_CONTROL_AGENT_USERNAME', 'kea')
    password = ENV.fetch('KEA_CONTROL_AGENT_PASSWORD', 'kea')

    Proxy::DHCP::Kea::KeaApiClient.new(url, username, password, timeout: timeout)
  end

  def self.startup
    WebMock.allow_net_connect!
    client = kea_client(timeout: 2)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30

    begin
      client.subnets
    rescue Proxy::DHCP::Error => e
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        abort "Kea API at #{client.api_url} did not become ready. #{e.message}"
      end

      sleep 1
      retry
    end
  ensure
    WebMock.disable_net_connect!
  end

  def setup
    WebMock.allow_net_connect!

    @client = self.class.kea_client
    @url = @client.api_url.to_s
    @provider = Proxy::DHCP::Kea::Provider.new(@client, nil, Proxy::DHCP::FreeIps.new)

    @subnet_config = @client.subnets.find do |subnet|
      subnet.fetch('subnet').split('/').first == SUBNET
    end
    raise "Kea test subnet #{SUBNET} not found" unless @subnet_config

    @subnet_id = @subnet_config.fetch('id')
    @mac = random_mac
    @created_reservations = []
    @created_leases = []
  end

  def teardown
    @created_leases&.reverse_each { |ip| @client.delete_lease(ip) }
  ensure
    begin
      @created_reservations&.reverse_each do |mac|
        @client.delete_reservation(@subnet_id, mac)
      end
    ensure
      WebMock.disable_net_connect!
    end
  end

  def test_discovers_subnet_and_pool
    subnet = @provider.find_subnet(SUBNET)

    assert_not_nil subnet
    assert_equal '255.255.255.0', subnet.netmask
    assert_equal pool_bounds.map { |address| ipv4(address) },
                 subnet.options[:range]
    assert_include @provider.subnets.map(&:network), SUBNET
  end

  def test_reservation_create_lookup_and_delete
    ip = available_ips(1).first
    hostname = "kea-test-#{SecureRandom.hex(4)}.example.test"

    record = @provider.add_record(
      'hostname' => hostname,
      'ip' => ip,
      'mac' => @mac,
      'network' => SUBNET
    )
    @created_reservations << @mac

    assert_equal ip, record.ip

    reservation = @client.reservation_by_ip(@subnet_id, ip)
    assert_not_nil reservation
    assert_equal ip, reservation['ip-address']
    assert_equal @mac, reservation['hw-address']
    assert_equal hostname, reservation['hostname']

    found = @provider.find_record_by_mac(SUBNET, @mac)
    assert_not_nil found
    assert_equal ip, found.ip

    @provider.del_record(found)
    assert_nil @client.reservation_by_ip(@subnet_id, ip)
    @created_reservations.delete(@mac)
  end

  def test_unused_ip_skips_reserved_address
    reserved_ip, free_ip = available_ips(2)

    Proxy::DhcpPlugin.settings.stubs(:ping_free_ip).returns(false)

    @provider.add_record(
      'hostname' => "reserved-#{SecureRandom.hex(4)}.example.test",
      'ip' => reserved_ip,
      'mac' => @mac,
      'network' => SUBNET
    )
    @created_reservations << @mac

    reservation = @client.reservation_by_ip(@subnet_id, reserved_ip)
    assert_not_nil reservation
    assert_equal reserved_ip, reservation['ip-address']

    assert_nil @provider.unused_ip(SUBNET, nil, reserved_ip, reserved_ip)
    assert_equal free_ip, @provider.unused_ip(SUBNET, nil, free_ip, free_ip)
  end

  def test_lease_lookup_and_delete
    ip = available_ips(1).first

    Proxy::DhcpPlugin.settings.stubs(:ping_free_ip).returns(false)

    @client.send_command(
      'lease4-add',
      'ip-address' => ip,
      'hw-address' => @mac,
      'subnet-id' => @subnet_id,
      'valid-lft' => 3600
    )
    @created_leases << ip

    lease = @client.lease_by_ip(ip)
    assert_not_nil lease
    assert_equal @mac, lease['hw-address']

    record = @provider.find_records_by_ip(SUBNET, ip).first
    assert_kind_of Proxy::DHCP::Lease, record
    assert_equal ip, record.ip

    assert_nil @provider.unused_ip(SUBNET, nil, ip, ip)

    @provider.del_record(record)
    assert_nil @client.lease_by_ip(ip)
    @created_leases.delete(ip)
  end

  def test_rejects_invalid_credentials
    client = Proxy::DHCP::Kea::KeaApiClient.new(
      @url,
      ENV.fetch('KEA_CONTROL_AGENT_USERNAME', 'kea'),
      "invalid-#{SecureRandom.hex(8)}"
    )

    error = assert_raises(Proxy::DHCP::Error) { client.subnets }
    assert_match(/401/, error.message)
  end

  def test_handles_unavailable_kea
    socket = TCPServer.new('127.0.0.1', 0)
    port = socket.addr[1]
    socket.close

    client = Proxy::DHCP::Kea::KeaApiClient.new(
      "http://127.0.0.1:#{port}/",
      'kea',
      'kea',
      timeout: 1
    )

    error = assert_raises(Proxy::DHCP::Error) { client.subnets }
    assert_match(/Unable to connect to Kea API/, error.message)
  end

  private

  def random_mac
    ([0x02] + SecureRandom.random_bytes(5).bytes)
      .map { |byte| format('%02x', byte) }.join(':')
  end

  def pool_bounds
    pool = @subnet_config.fetch('pools').first.fetch('pool')

    if pool.include?('-')
      pool.split('-', 2).map { |ip| IPAddr.new(ip.strip).to_i }
    else
      range = IPAddr.new(pool).to_range
      [range.first.to_i, range.last.to_i]
    end
  end

  def ipv4(address)
    IPAddr.new(address, Socket::AF_INET).to_s
  end

  def available_ips(count)
    first, last = pool_bounds
    available = []

    (first..last).to_a.shuffle.each do |address|
      ip = ipv4(address)

      next if @client.reservation_by_ip(@subnet_id, ip) ||
              @client.lease_by_ip(ip)

      available << ip
      break if available.size == count
    end

    unless available.size == count
      raise "Unable to find #{count} free test addresses in Kea pool"
    end

    available
  end
end
