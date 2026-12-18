require 'test_helper'
require 'json'
require 'tmpdir'
require 'tftp/tftp_plugin'
require 'tftp/tftp_api'

ENV['RACK_ENV'] = 'test'

class TftpApiTest < Test::Unit::TestCase
  include Rack::Test::Methods

  def app
    Proxy::TFTP::Api.new
  end

  def setup
    @tftp_root = Dir.mktmpdir('tftp-api-test-')
    Proxy::TFTP::Plugin.load_test_settings(:tftproot => @tftp_root)
    @args = {
      :pxeconfig => "foo",
      :menu => "bar",
    }
  end

  def teardown
    FileUtils.rm_rf(@tftp_root) if @tftp_root
  end

  def test_instantiate_syslinux
    obj = app.helpers.instantiate "syslinux", "AA:BB:CC:DD:EE:FF"
    assert_equal "Proxy::TFTP::Syslinux", obj.class.name
  end

  def test_instantiate_pxelinux
    obj = app.helpers.instantiate "pxelinux", "AA:BB:CC:DD:EE:FF"
    assert_equal "Proxy::TFTP::Pxelinux", obj.class.name
  end

  def test_instantiate_pxegrub2
    obj = app.helpers.instantiate "pxegrub2", "AA:BB:CC:DD:EE:FF"
    assert_equal "Proxy::TFTP::Pxegrub2", obj.class.name
  end

  def test_instantiate_ztp
    obj = app.helpers.instantiate "ztp", "AA:BB:CC:DD:EE:FF"
    assert_equal "Proxy::TFTP::Ztp", obj.class.name
  end

  def test_instantiate_poap
    obj = app.helpers.instantiate "poap", "AA:BB:CC:DD:EE:FF"
    assert_equal "Proxy::TFTP::Poap", obj.class.name
  end

  def test_instantiate_ipxe
    obj = app.helpers.instantiate "ipxe", "AA:BB:CC:DD:EE:FF"
    assert_equal "Proxy::TFTP::Ipxe", obj.class.name
  end

  def test_instantiate_nonexisting
    subject = app
    subject.helpers.expects(:log_halt).with(403, "Unrecognized pxeboot config type: Server").at_least(1)
    subject.helpers.instantiate "Server", "AA:BB:CC:DD:EE:FF"
  end

  def test_api_can_create_config
    mac = "aa:bb:cc:dd:ee:ff"
    Proxy::TFTP::Syslinux.any_instance.expects(:set).with(mac, @args[:pxeconfig]).returns(true)
    result = post "/#{mac}", @args
    assert last_response.ok?
    assert_equal '', result.body
  end

  def test_api_rejects_a_host_config_when_universe_files_are_not_ready
    mac = 'aa:bb:cc:dd:ee:ff'
    Proxy::TFTP::Pxegrub2.any_instance.expects(:set).never
    Proxy::TFTP.expects(:bootloader_universe_directories).returns([File.join(@tftp_root, 'universe')])
    Proxy::TFTP.expects(:validate_universe_boot_files!).raises('missing universe files')

    post "/PXEGrub2/#{mac}", @args.merge(
      targetos: 'debian', release: '12', arch: 'x86_64',
      universe_archive: 'bootloader-universe/pxegrub2/debian/12/x86_64/netboot.tar.gz',
      universe_kernel: 'bootloader-universe/pxegrub2/debian/12/x86_64/linux',
      universe_initrd: 'bootloader-universe/pxegrub2/debian/12/x86_64/initrd.gz',
      universe_source_digest: 'a' * 64
    )

    assert_equal 409, last_response.status
  end

  def test_api_accepts_a_host_config_when_universe_files_match
    mac = 'aa:bb:cc:dd:ee:ff'
    archive = 'bootloader-universe/pxegrub2/debian/12/x86_64/netboot.tar.gz'
    kernel = 'bootloader-universe/pxegrub2/debian/12/x86_64/linux'
    initrd = 'bootloader-universe/pxegrub2/debian/12/x86_64/initrd.gz'
    digest = 'a' * 64
    Proxy::TFTP.expects(:bootloader_universe_directories).returns([File.join(@tftp_root, 'universe')])
    Proxy::TFTP.expects(:validate_universe_boot_files!).with(
      os: 'debian', release: '12', arch: 'x86_64', kernel: kernel, initrd: initrd
    ).returns(true)
    Proxy::TFTP::Pxegrub2.any_instance.expects(:setup_bootloader).with(
      mac: mac, os: 'debian', release: '12', arch: 'x86_64', bootfile_suffix: nil, use_universe: true
    ).returns(true)
    Proxy::TFTP::Pxegrub2.any_instance.expects(:set).with(mac, 'foo').returns(true)

    post "/PXEGrub2/#{mac}", @args.merge(
      targetos: 'debian', release: '12', arch: 'x86_64',
      universe_archive: archive, universe_kernel: kernel,
      universe_initrd: initrd, universe_source_digest: digest
    )

    assert last_response.ok?
  end

  def test_api_accepts_manually_provided_universe_files_without_an_archive
    mac = 'aa:bb:cc:dd:ee:ff'
    directory = 'bootloader-universe/pxegrub2/centos_stream/10/x86_64'
    absolute_directory = File.join(@tftp_root, directory)
    FileUtils.mkdir_p(absolute_directory)
    %w[vmlinuz initrd.img grubx64.efi shimx64.efi].each do |name|
      File.write(File.join(absolute_directory, name), 'manual boot file')
    end
    File.symlink('grubx64.efi', File.join(absolute_directory, 'boot.efi'))
    File.symlink('shimx64.efi', File.join(absolute_directory, 'boot-sb.efi'))

    post "/PXEGrub2/#{mac}", @args.merge(
      targetos: 'centos_stream', release: '10', arch: 'x86_64',
      universe_archive: "#{directory}/boot.iso",
      universe_kernel: "#{directory}/vmlinuz", universe_initrd: "#{directory}/initrd.img"
    )

    assert last_response.ok?, last_response.body
    assert File.symlink?(File.join(@tftp_root, 'host-config/aa-bb-cc-dd-ee-ff/grub2/boot.efi'))
  end

  def test_api_reports_universe_file_readiness
    directory = 'bootloader-universe/pxegrub2/centos_stream/10/x86_64'
    absolute_directory = File.join(@tftp_root, directory)
    query = {
      targetos: 'centos_stream', release: '10', arch: 'x86_64',
      universe_kernel: "#{directory}/vmlinuz", universe_initrd: "#{directory}/initrd.img"
    }

    get '/universe_boot_files', query
    assert_equal false, JSON.parse(last_response.body)['ready']

    FileUtils.mkdir_p(absolute_directory)
    %w[vmlinuz initrd.img grubx64.efi shimx64.efi].each do |name|
      File.write(File.join(absolute_directory, name), 'manual boot file')
    end
    File.symlink('grubx64.efi', File.join(absolute_directory, 'boot.efi'))
    File.symlink('shimx64.efi', File.join(absolute_directory, 'boot-sb.efi'))

    get '/universe_boot_files', query
    assert_equal true, JSON.parse(last_response.body)['ready']

    Proxy::TFTP::DIR_LOCK.with_write([absolute_directory]) do
      get '/universe_boot_files', query
      assert_equal false, JSON.parse(last_response.body)['ready']
    end
  end

  def test_api_accepts_aarch64_universe_files
    mac = 'aa:bb:cc:dd:ee:ff'
    directory = 'bootloader-universe/pxegrub2/centos_stream/10/aarch64'
    absolute_directory = File.join(@tftp_root, directory)
    FileUtils.mkdir_p(absolute_directory)
    %w[vmlinuz initrd.img grubaa64.efi shimaa64.efi].each do |name|
      File.write(File.join(absolute_directory, name), 'boot file')
    end
    File.symlink('grubaa64.efi', File.join(absolute_directory, 'boot.efi'))
    File.symlink('shimaa64.efi', File.join(absolute_directory, 'boot-sb.efi'))
    params = {
      targetos: 'centos_stream', release: '10', arch: 'aarch64',
      universe_archive: "#{directory}/boot.iso",
      universe_kernel: "#{directory}/vmlinuz", universe_initrd: "#{directory}/initrd.img"
    }

    get '/universe_boot_files', params
    assert_equal true, JSON.parse(last_response.body)['ready']

    post "/PXEGrub2/#{mac}", @args.merge(params, bootfile_suffix: 'aa64')
    assert last_response.ok?, last_response.body
    assert_equal File.join(absolute_directory, 'grubaa64.efi'),
                 File.realpath(File.join(@tftp_root, 'host-config/aa-bb-cc-dd-ee-ff/grub2/grubaa64.efi'))
  end

  def test_api_reports_universe_files_unready_without_creating_the_tftp_root
    root = File.join(@tftp_root, 'absent')
    Proxy::TFTP::Plugin.settings.stubs(:tftproot).returns(root)
    directory = 'bootloader-universe/pxegrub2/centos_stream/10/x86_64'

    query = {
      targetos: 'centos_stream', release: '10', arch: 'x86_64',
      universe_kernel: "#{directory}/vmlinuz", universe_initrd: "#{directory}/initrd.img"
    }
    get '/universe_boot_files', query

    assert_equal false, JSON.parse(last_response.body)['ready']
    assert !File.exist?(root)
  end

  def test_api_deletes_only_recorded_universe_files_for_both_architectures
    %w[x86_64 aarch64].each do |arch|
      directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12', arch)
      FileUtils.mkdir_p(directory)
      grub = (arch == 'aarch64') ? 'grubaa64.efi' : 'grubx64.efi'
      shim = (arch == 'aarch64') ? 'shimaa64.efi' : 'shimx64.efi'
      files = [grub, shim, 'linux', 'initrd.gz'].map do |name|
        path = File.join(directory, name)
        File.write(path, 'managed boot file')
        Pathname.new(path)
      end
      symlinks = {
        Pathname.new(File.join(directory, 'boot.efi')) => Pathname.new(File.join(directory, grub)),
        Pathname.new(File.join(directory, 'boot-sb.efi')) => Pathname.new(File.join(directory, shim)),
      }
      symlinks.each { |link, target| File.symlink(target.basename.to_s, link) }
      archive = File.join(directory, 'netboot.tar.gz')
      File.write(archive, 'downloaded archive')
      source_marker = "#{archive}.source"
      File.write(source_marker, 'source digest')
      files.concat([Pathname.new(archive), Pathname.new(source_marker)])
      marker = File.join(directory, 'netboot.tar.gz.meta.json')
      Proxy::TFTP.write_universe_manifest(
        universe: {
          targetos: 'debian', release: '12', arch: arch, foreman_id: 17,
          directory: Pathname.new(directory), directories_to_create: []
        },
        files: files.to_h { |path| [path.basename.to_s, path] }, symlinks: symlinks,
        managed_marker: Pathname.new(marker)
      )
      metadata = JSON.parse(File.read(marker))
      assert_equal %w[mtime path size], metadata['files'].first.keys.sort
      assert !metadata.key?('directory')
    end
    directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12/x86_64')
    File.write(File.join(directory, 'linux'), 'administrator replacement')

    response = delete '/universe_boot_files', targetos: 'debian', release: '12', foreman_id: 17

    assert_equal 202, response.status
    assert_equal '', response.body
    wait_for_cleanup(directory)
    assert_equal 'administrator replacement', File.read(File.join(directory, 'linux'))
    assert !File.exist?(File.join(directory, 'netboot.tar.gz'))
    assert !File.exist?(File.join(directory, 'netboot.tar.gz.source'))
    arm_directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12/aarch64')
    assert !File.exist?(File.join(arm_directory, 'netboot.tar.gz'))
    assert !File.exist?(File.join(arm_directory, 'netboot.tar.gz.source'))
    %w[grubx64.efi shimx64.efi initrd.gz boot.efi boot-sb.efi].each do |name|
      assert !File.exist?(File.join(directory, name)), "#{name} should be deleted"
    end
    %w[grubaa64.efi shimaa64.efi linux initrd.gz boot.efi boot-sb.efi].each do |name|
      assert !File.exist?(File.join(arm_directory, name)), "#{name} should be deleted"
    end
  end

  def test_universe_metadata_requires_an_integer_foreman_id
    directory = Pathname.new(Proxy::TFTP.bootloader_universe_directory(os: 'debian', release: '12', arch: 'x86_64'))
    error = assert_raise(RuntimeError) do
      Proxy::TFTP.prepare_universe_metadata(
        { targetos: 'debian', release: '12', arch: 'x86_64', foreman_id: 'invalid' },
        { archive: directory.join('netboot.tar.gz'), files: {}, symlinks: {} }
      )
    end

    assert_equal('invalid Foreman OS ID', error.message)
  end

  def test_api_logs_invalid_universe_manifest_at_debug_level
    directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12/x86_64')
    FileUtils.mkdir_p(directory)
    manifest = File.join(directory, 'boot.iso.meta.json')
    File.write(manifest, '{')
    logger = mock('proxy logger')
    Proxy::TFTP.stubs(:logger).returns(logger)
    logger.expects(:debug).with do |message, error|
      message.include?(manifest) && error.is_a?(JSON::ParserError)
    end

    result = Proxy::TFTP.delete_managed_universe_files(manifest, directory, 'debian', '12', 'x86_64', 17)

    assert_equal({ removed: 0, preserved: 0, created_directories: [] }, result)
    assert File.exist?(manifest)
  end

  def test_api_does_not_silence_invalid_universe_manifest_structure
    directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12/x86_64')
    FileUtils.mkdir_p(directory)
    manifest = File.join(directory, 'boot.iso.meta.json')
    File.write(manifest, JSON.generate(version: 1))

    error = assert_raises(KeyError) do
      Proxy::TFTP.delete_managed_universe_files(manifest, directory, 'debian', '12', 'x86_64', 17)
    end

    assert_equal 'universe', error.key
  end

  def test_api_deletes_recorded_files_after_the_tftp_tree_is_restored
    directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12/x86_64')
    FileUtils.mkdir_p(directory)
    file = Pathname.new(File.join(directory, 'linux'))
    File.write(file, 'managed boot file')
    marker = Pathname.new(File.join(directory, 'netboot.tar.gz.meta.json'))
    Proxy::TFTP.write_universe_manifest(
      universe: {
        targetos: 'debian', release: '12', arch: 'x86_64', foreman_id: 17,
        directory: Pathname.new(directory), directories_to_create: []
      },
      files: { 'linux' => file }, symlinks: {}, managed_marker: marker
    )

    restored_root = Dir.mktmpdir('restored-tftp-test-')
    FileUtils.cp_r(File.join(@tftp_root, 'bootloader-universe'), restored_root, preserve: true)
    restored_directory = File.join(restored_root, 'bootloader-universe/pxegrub2/debian/12/x86_64')
    restored_file = File.join(restored_directory, 'linux')
    assert_not_equal File.stat(directory).ino, File.stat(restored_directory).ino
    assert_not_equal File.stat(file).ino, File.stat(restored_file).ino
    assert_equal File.size(file), File.size(restored_file)
    assert_equal File.mtime(file).to_i, File.mtime(restored_file).to_i
    Proxy::TFTP::Plugin.load_test_settings(tftproot: restored_root)

    response = delete '/universe_boot_files', targetos: 'debian', release: '12', foreman_id: 17

    assert_equal 202, response.status
    wait_for_cleanup(restored_directory)
    assert !File.exist?(restored_file)
    assert !File.exist?(File.join(restored_directory, 'netboot.tar.gz.meta.json'))
  ensure
    FileUtils.rm_rf(restored_root) if restored_root
  end

  def test_api_does_not_delete_files_for_a_different_operating_system_owner
    directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12/x86_64')
    FileUtils.mkdir_p(directory)
    file = Pathname.new(File.join(directory, 'linux'))
    File.write(file, 'managed boot file')
    Proxy::TFTP.write_universe_manifest(
      universe: {
        targetos: 'debian', release: '12', arch: 'x86_64', foreman_id: 17,
        directory: Pathname.new(directory), directories_to_create: []
      },
      files: { 'linux' => file }, symlinks: {},
      managed_marker: Pathname.new(File.join(directory, 'netboot.tar.gz.meta.json'))
    )

    response = delete '/universe_boot_files', targetos: 'debian', release: '12', foreman_id: 18

    assert_equal 202, response.status
    assert_equal '', response.body
    wait_for_cleanup(File.dirname(directory))
    assert_equal 'managed boot file', File.read(file)
  end

  def test_api_accepts_a_cleanup_while_the_release_directory_is_busy
    release_directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12')
    FileUtils.mkdir_p(release_directory)

    Proxy::TFTP::DIR_LOCK.with_write([release_directory]) do
      response = delete '/universe_boot_files', targetos: 'debian', release: '12', foreman_id: 18

      assert_equal 202, response.status
      assert_equal '', response.body
    end
  end

  def test_api_logs_background_cleanup_errors_to_the_proxy_log
    release_directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/debian/12')
    FileUtils.mkdir_p(release_directory)
    logger = mock('proxy logger')
    Proxy::TFTP.stubs(:logger).returns(logger)
    Proxy::TFTP.expects(:perform_delete_universe_boot_files).
      with('debian', '12', 18, release_directory).
      raises(RuntimeError, 'cleanup failure')
    logger.expects(:error).with do |message, error|
      message.include?('Failed to remove bootloader universe files') && error.is_a?(RuntimeError)
    end

    response = delete '/universe_boot_files', targetos: 'debian', release: '12', foreman_id: 18

    assert_equal 202, response.status
    assert_equal '', response.body
    wait_for_cleanup(release_directory)
  end

  def test_legacy_pxegrub2_config_does_not_reserve_universe_files
    mac = 'aa:bb:cc:dd:ee:ff'
    directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/centos_stream/10/x86_64')
    Proxy::TFTP::Pxegrub2.any_instance.expects(:setup_bootloader).with(
      mac: mac, os: 'centos_stream', release: '10', arch: 'x86_64', bootfile_suffix: nil, use_universe: false
    ).returns(true)
    Proxy::TFTP::Pxegrub2.any_instance.expects(:set).with(mac, 'foo').returns(true)

    Proxy::TFTP::DIR_LOCK.with_write([directory]) do
      post "/PXEGrub2/#{mac}", @args.merge(targetos: 'centos_stream', release: '10', arch: 'x86_64')
      assert last_response.ok?, last_response.body
    end
  end

  def test_legacy_pxegrub2_config_uses_existing_universe_files
    mac = 'aa:bb:cc:dd:ee:ff'
    directory = File.join(@tftp_root, 'bootloader-universe/pxegrub2/centos_stream/10/x86_64')
    FileUtils.mkdir_p(directory)
    %w[grubx64.efi shimx64.efi vmlinuz initrd.img].each do |name|
      File.write(File.join(directory, name), name)
    end
    FileUtils.ln_s('grubx64.efi', File.join(directory, 'boot.efi'))
    FileUtils.ln_s('shimx64.efi', File.join(directory, 'boot-sb.efi'))

    post "/PXEGrub2/#{mac}", @args.merge(targetos: 'centos_stream', release: '10', arch: 'x86_64')

    assert last_response.ok?, last_response.body
    host_directory = File.join(@tftp_root, 'host-config/aa-bb-cc-dd-ee-ff/grub2')
    %w[grubx64.efi vmlinuz initrd.img].each do |name|
      assert_equal File.join(directory, name), File.realpath(File.join(host_directory, name))
    end
  end

  def test_api_can_create_config_64bit
    mac = "aa:bb:cc:dd:ee:ff:00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd"
    Proxy::TFTP::Syslinux.any_instance.expects(:set).with(mac, "foo").returns(true)
    result = post "/#{mac}", @args
    assert last_response.ok?
    assert_equal '', result.body
  end

  def test_api_returns_error_when_invalid_mac
    post "/aa:bb:cc:00:11:zz", @args
    assert !last_response.ok?
    assert_equal "Invalid MAC address: aa:bb:cc:00:11:zz", last_response.body
  end

  def test_api_can_read_config
    mac = "aa:bb:cc:dd:ee:ff"
    Proxy::TFTP::Syslinux.any_instance.expects(:get).with(mac).returns('foo')
    result = get "/syslinux/#{mac}"
    assert last_response.ok?
    assert_equal 'foo', result.body
  end

  def test_api_can_remove_config
    mac = "aa:bb:cc:dd:ee:ff"
    Proxy::TFTP::Syslinux.any_instance.expects(:del).with(mac).returns(true)
    result = delete "/#{mac}"
    assert last_response.ok?
    assert_equal '', result.body
  end

  def test_api_can_create_defatult
    Proxy::TFTP::Syslinux.any_instance.expects(:create_default).with(@args[:menu]).returns(true)
    post "/create_default", @args
    assert last_response.ok?
  end

  def test_api_can_fetch_boot_file
    boot_directory = File.join(@tftp_root, 'boot')
    Proxy::TFTP.expects(:choose_protocol_and_fetch).with(
      'http://localhost/file', Pathname.new(File.join(boot_directory, 'file')), conditional: true
    ).returns(true)
    post "/fetch_boot_file", :prefix => "#{boot_directory}/", :path => 'http://localhost/file'
    assert last_response.ok?
  end

  def test_api_can_fetch_and_process_a_file_to_an_exact_destination
    Proxy::TFTP.expects(:fetch_boot_file).with(
      'bootloader-universe/pxegrub2/ubuntu/26.04/amd64/boot.iso',
      'https://example.test/ubuntu.iso',
      nil,
      exact_destination: true,
      foreman_id: 123
    ).returns(true)
    post "/fetch_and_process", JSON.generate(
      destination: 'bootloader-universe/pxegrub2/ubuntu/26.04/amd64/boot.iso',
      source: 'https://example.test/ubuntu.iso',
      foreman_id: 123
    ), 'CONTENT_TYPE' => 'application/json'
    assert last_response.ok?
  end

  def test_api_records_a_managed_direct_download_with_the_foreman_id
    directory = 'bootloader-universe/pxegrub2/ubuntu/26.04/x86_64'
    destination = "#{directory}/boot.iso"
    absolute_destination = File.join(@tftp_root, destination)
    FileUtils.mkdir_p(File.dirname(absolute_destination))
    File.write(absolute_destination, 'ISO payload')
    Proxy::TFTP.expects(:choose_protocol_and_fetch).with(
      'https://example.test/ubuntu.iso', Pathname.new(absolute_destination), conditional: false
    ).returns(true)

    post '/fetch_and_process', JSON.generate(
      destination: destination, source: 'https://example.test/ubuntu.iso', foreman_id: 123
    ), 'CONTENT_TYPE' => 'application/json'

    assert last_response.ok?, last_response.body
    metadata = JSON.parse(File.read("#{absolute_destination}.meta.json"))
    assert_equal(
      { 'targetos' => 'ubuntu', 'release' => '26.04', 'arch' => 'x86_64', 'foreman_id' => 123 },
      metadata.fetch('universe')
    )
    file_paths = metadata.fetch('files').map { |file| file.fetch('path') }
    assert_equal ['boot.iso'], file_paths
  end

  def test_api_explains_when_a_tftp_destination_is_busy
    Proxy::TFTP.expects(:fetch_boot_file).raises(
      Proxy::TFTP::BootFilesInProgress,
      'TFTP path is already being updated by another request: /tftp/boot/file. Wait for the active download or extraction to finish and retry.'
    )

    post "/fetch_and_process", JSON.generate(
      destination: 'boot/file',
      source: 'https://example.test/file'
    ), 'CONTENT_TYPE' => 'application/json'

    assert_equal 409, last_response.status
    assert_match(/already being updated by another request/, last_response.body)
    assert_match(/Wait for the active download or extraction to finish and retry/, last_response.body)
  end

  def test_api_can_queue_json_extraction_request
    extract = {
      :source => 'https://localhost/netboot.tar.gz',
      :destination => 'bootloader-universe/debian/netboot.tar.gz',
      :type => 'tgz',
      :files => { 'bootloader-universe/debian/grubx64.efi' => 'debian-installer/amd64/grubx64.efi' },
      :symlinks => { 'bootloader-universe/debian/boot.efi' => 'bootloader-universe/debian/grubx64.efi' },
    }
    Proxy::TFTP.expects(:fetch_boot_file).with(nil, nil, JSON.parse(JSON.generate(extract))).returns(true)
    post "/fetch_and_process", JSON.generate(:extract => extract), 'CONTENT_TYPE' => 'application/json'
    assert last_response.ok?
  end

  def test_api_can_get_servername
    Proxy::TFTP::Plugin.settings.stubs(:tftp_servername).returns("servername")
    result = get "/serverName"
    assert_match /servername/, result.body
    assert last_response.ok?
  end

  private

  def wait_for_cleanup(directory)
    Timeout.timeout(5) do
      Thread.pass while Proxy::TFTP::DIR_LOCK.active?(directory)
    end
  end
end
