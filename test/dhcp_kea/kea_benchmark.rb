# Opt-in scalability benchmark for the Kea DHCP provider.
#
# Run from the repository root:
#   KEA_BENCHMARK=1 KEA_RESERVATIONS=10000 \
#     bundle exec ruby -Ilib -Imodules test/dhcp_kea/kea_benchmark.rb
#
# Measures free IP lookup and reservation listing against
# a 10.0.0.0/8 subnet using a disposable Kea container.
#
# Requires Linux and Podman.
# Memory measurements cover the Ruby process only.

abort 'Set KEA_BENCHMARK=1 to run this benchmark' unless ENV['KEA_BENCHMARK'] == '1'

ENV['RACK_ENV'] = 'test'

require 'benchmark'
require 'fileutils'
require 'json'
require 'socket'
require 'tmpdir'
require 'smart_proxy_for_testing'
require 'dhcp/dhcp'
require 'dhcp_common/dhcp_common'
require 'dhcp_common/free_ips'
require 'dhcp_kea/kea_api_client'
require 'dhcp_kea/dhcp_kea_main'

$stdout.sync = true

Proxy::SETTINGS.log_level = 'WARN'
Proxy::SETTINGS.log_file = 'STDOUT'
Proxy::DhcpPlugin.load_test_settings(ping_free_ip: false)

NETWORK = '10.0.0.0'.freeze
BASE = Proxy::DHCP.ipv4_to_i(NETWORK)
LAST = Proxy::DHCP.ipv4_to_i('10.255.255.254')
COUNT = Integer(ENV.fetch('KEA_RESERVATIONS', '1001'), 10)
SAMPLES = 5

# Leave approximately 10% of the smaller search range available.
BUSY_END = BASE + COUNT + [SAMPLES, (COUNT / 9.0).ceil].max

abort 'Invalid reservation count' unless COUNT.positive? && BUSY_END <= LAST

def isolated(&work)
  pid = Process.fork(&work)
  status = Process.wait2(pid).last

  raise 'Benchmark worker failed' unless status.success?
end

def memory_mib(field)
  value = File.read('/proc/self/status')[/^#{field}:\s+(\d+)/, 1]
  (Integer(value) / 1024.0).round(2)
end

def measure(name, valid)
  isolated do
    GC.start
    baseline = memory_mib('VmRSS')

    times = Array.new(SAMPLES) do |i|
      # FreeIps seeds its random selection using whole seconds.
      sleep 1 if i.positive? && name.start_with?('unused_ip')

      result = nil
      GC.start

      elapsed = Benchmark.realtime do
        result = yield
      end

      raise "Unexpected result for #{name}" unless valid.call(result)

      elapsed * 1000
    end

    peak = memory_mib('VmHWM')
    median = times.sort[SAMPLES / 2]

    puts [
      COUNT,
      name,
      median.round(2),
      times.max.round(2),
      baseline,
      peak,
    ].join(',')
  end
end

def seed_reservations(client)
  isolated do
    1.upto(COUNT) do |i|
      ip = Proxy::DHCP.i_to_ipv4(BASE + i)
      mac = '02:00:00:' + format('%06x', i).scan(/../).join(':')

      client.add_reservation(
        'subnet-id' => 1,
        'ip-address' => ip,
        'hw-address' => mac,
        'hostname' => "bench-#{i}.example.test"
      )

      warn "Created #{i} reservations" if (i % 1000).zero?
    end
  end
end

def run_benchmark(port)
  url = "http://127.0.0.1:#{port}/"

  client = Proxy::DHCP::Kea::KeaApiClient.new(url, 'kea', 'kea')

  provider = Proxy::DHCP::Kea::Provider.new(
    client, nil, Proxy::DHCP::FreeIps.new
  )

  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30

  begin
    subnet = provider.get_subnet(NETWORK)
  rescue Proxy::DHCP::Error
    raise if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

    sleep 1
    retry
  end

  raise 'Expected a /8 subnet' unless subnet.netmask == '255.0.0.0'

  warn "Creating #{COUNT} reservations..."
  seed_reservations(client)

  puts 'reservations,operation,median_ms,max_ms,rss_before_mib,peak_rss_mib'

  {
    'unused_ip_full' => LAST,
    'unused_ip_busy' => BUSY_END,
  }.each do |name, limit|
    last_ip = Proxy::DHCP.i_to_ipv4(limit)

    valid_ip = lambda do |ip|
      ip && Proxy::DHCP.ipv4_to_i(ip).between?(BASE + COUNT + 1, limit)
    end

    measure(name, valid_ip) do
      provider.unused_ip(NETWORK, nil, '10.0.0.1', last_ip)
    end
  end

  valid_hosts = lambda do |hosts|
    next false unless hosts.size == COUNT

    isolated do
      offsets = hosts.map do |host|
        Proxy::DHCP.ipv4_to_i(host.ip) - BASE
      end

      unless offsets.sort == (1..COUNT).to_a
        raise 'Missing, duplicate or unexpected reservation IPs'
      end
    end

    true
  end

  measure('all_hosts', valid_hosts) do
    provider.all_hosts(NETWORK)
  end
end

Dir.mktmpdir('kea-benchmark-') do |tmp|
  fixture = File.expand_path('../integration/kea', __dir__)
  FileUtils.cp_r(fixture, tmp)

  root = File.join(tmp, 'kea')
  scripts = File.directory?("#{root}/scripts") ? "#{root}/scripts" : root
  path = File.join(root, 'config', 'kea-dhcp4.conf')

  config = JSON.parse(File.read(path))
  dhcp = config.fetch('Dhcp4')

  dhcp['subnet4'] = [
    {
      'id' => 1,
      'subnet' => '10.0.0.0/8',
      'pools' => [
        {'pool' => '10.0.0.1 - 10.255.255.254'},
      ],
    },
  ]

  dhcp['loggers'].first['severity'] = 'WARN'

  File.write(path, JSON.pretty_generate(config))

  port = TCPServer.open('127.0.0.1', 0) { |server| server.addr[1] }

  env = {
    'KEA_TEST_CONTAINER' => "smart-proxy-kea-benchmark-#{Process.pid}",
    'KEA_TEST_IMAGE' => 'localhost/smart-proxy-kea-test:benchmark',
    'KEA_TEST_PORT' => port.to_s,
  }

  system(env, 'bash', "#{scripts}/start.sh", exception: true)

  begin
    run_benchmark(port)
  ensure
    system(env, 'bash', "#{scripts}/stop.sh", exception: true)
  end
end
