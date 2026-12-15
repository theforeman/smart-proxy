require 'json'
require 'pathname'
require 'tempfile'

module Proxy::TFTP
  class BootFilesNotReady < RuntimeError; end

  def self.ensure_no_extraction!(directory)
    return unless DIR_LOCK.active?(directory)

    raise BootFilesInProgress, "Bootloader universe files are currently being downloaded or extracted: #{directory}"
  end

  def self.bootloader_universe_directories(os:, release:, arch:)
    [release, 'default'].uniq.map do |version|
      bootloader_universe_directory(os: os, release: version, arch: arch)
    end
  end

  def self.universe_segment(value)
    part = value.to_s
    unless !%w[. ..].include?(part) && /\A[a-z0-9_.-]+\z/i.match?(part)
      raise 'Invalid bootloader universe operating system path'
    end

    part
  end

  def self.bootloader_universe_directory(os:, release:, arch:)
    parts = [os, release, arch].map { |part| universe_segment(part) }
    ensure_tftp_root
    tftp_path(File.join('bootloader-universe', 'pxegrub2', *parts)).to_s
  end

  def self.bootloader_universe_release_directory(os:, release:)
    parts = [os, release].map { |part| universe_segment(part) }
    ensure_tftp_root
    tftp_path(File.join('bootloader-universe', 'pxegrub2', *parts)).to_s
  end

  def self.parse_foreman_id(value)
    Integer(value)
  rescue ArgumentError, TypeError
    raise 'invalid Foreman OS ID'
  end

  def self.delete_universe_boot_files(os:, release:, foreman_id:)
    os = universe_segment(os)
    release = universe_segment(release)
    foreman_id = parse_foreman_id(foreman_id)

    release_directory = tftp_root_for_lock.join('bootloader-universe', 'pxegrub2', os, release).to_s

    DIR_LOCK.with_write([release_directory]) do |release_lock, defer_release|
      worker = Thread.new do
        perform_delete_universe_boot_files(os, release, foreman_id, release_directory) if File.directory?(release_directory)
      rescue StandardError => e
        logger.error "TFTP: Failed to remove bootloader universe files for #{os}/#{release}", e
      ensure
        release_lock.call
      end
      defer_release.call
      worker
    end
  rescue StandardError => e
    logger.error "TFTP: Failed to queue bootloader universe cleanup for #{os}/#{release}", e
    nil
  end

  def self.perform_delete_universe_boot_files(os, release, foreman_id, release_directory)
    removed = 0
    preserved = 0
    created_directories = []
    ensure_tftp_path(release_directory, reject_final_symlink: true)
    Dir.children(release_directory).each do |arch|
      next unless /\A[a-z0-9_.-]+\z/i.match?(arch)

      directory = bootloader_universe_directory(os: os, release: release, arch: arch)
      next unless File.directory?(directory)

      ensure_tftp_path(directory, reject_final_symlink: true)
      Dir.glob(File.join(directory, '*.meta.json')).each do |manifest|
        result = delete_managed_universe_files(manifest, directory, os, release, arch, foreman_id)
        removed += result[:removed]
        preserved += result[:preserved]
        created_directories.concat(result[:created_directories])
      end
    end
    created_directories.uniq.sort_by { |path| -path.count('/') }.each do |relative|
      Dir.rmdir(tftp_path(relative).to_s)
    rescue Errno::ENOENT, Errno::ENOTEMPTY
      next
    end
    { removed: removed, preserved: preserved }
  end

  def self.delete_managed_universe_files(manifest_path, directory, os, release, arch, foreman_id)
    manifest_path = ensure_tftp_path(manifest_path, reject_final_symlink: true)
    data = JSON.parse(File.read(manifest_path))
    return { removed: 0, preserved: 0, created_directories: [] } unless data['version'] == 1

    universe = data.fetch('universe')
    expected = { 'targetos' => os, 'release' => release, 'arch' => arch, 'foreman_id' => foreman_id }
    return { removed: 0, preserved: 0, created_directories: [] } unless expected.all? { |key, value| universe[key] == value }

    return { removed: 0, preserved: 0, created_directories: [] } unless File.directory?(directory)

    created_directories = data.fetch('created_directories')
    os_directory = File.join('bootloader-universe', 'pxegrub2', os)
    valid_directories = [os_directory, File.join(os_directory, release), File.join(os_directory, release, arch)]
    return { removed: 0, preserved: 0, created_directories: [] } unless created_directories.is_a?(Array) &&
                                                                        created_directories.all? { |path| valid_directories.include?(path) }
    return { removed: 0, preserved: 0, created_directories: [] } unless data['files'].is_a?(Array) && data['symlinks'].is_a?(Hash)

    removed = 0
    preserved = 0
    data.fetch('files').each do |file|
      path = universe_child_path(directory, file.fetch('path'))
      begin
        stat = File.lstat(path)
        if stat.file? && stat.size == file['size'] && stat.mtime.to_i == file['mtime']
          File.unlink(path)
          removed += 1
        else
          preserved += 1
        end
      rescue Errno::ENOENT
        # Treat an already-removed file as cleaned and continue with the manifest.
        next
      end
    end
    data.fetch('symlinks').each do |link, target|
      path = universe_child_path(directory, link)
      begin
        if File.symlink?(path) && File.readlink(path) == target
          File.unlink(path)
          removed += 1
        else
          preserved += 1
        end
      rescue Errno::ENOENT
        # Treat an already-removed link as cleaned and continue with the manifest.
        next
      end
    end

    File.unlink(manifest_path)
    { removed: removed, preserved: preserved, created_directories: created_directories }
  rescue JSON::ParserError => e
    logger.debug "TFTP: Failed to process bootloader universe manifest #{manifest_path}", e
    { removed: 0, preserved: 0, created_directories: [] }
  end

  def self.universe_child_path(directory, filename)
    value = filename.to_s
    raise 'Invalid bootloader universe manifest path' unless Pathname.new(value).basename.to_s == value && !%w[. ..].include?(value)

    ensure_tftp_path(File.join(directory, value), reject_final_symlink: false).to_s
  end

  def self.validate_universe_boot_files!(os:, release:, arch:, kernel:, initrd:)
    parts = [os, release, arch].map(&:to_s)
    unless parts.all? { |part| !%w[. ..].include?(part) && /\A[a-z0-9_.-]+\z/i.match?(part) }
      raise 'Invalid bootloader universe operating system path'
    end
    directory = File.join('bootloader-universe', 'pxegrub2', *parts)
    boot_files = { kernel: kernel, initrd: initrd }.transform_values do |path|
      relative = validate_tftp_relative_path(path)
      raise 'Boot files must belong to the selected bootloader universe directory' unless relative.dirname.to_s == directory
      unless Pxegrub2::UNIVERSE_BOOT_FILE_NAMES.include?(relative.basename.to_s)
        raise "Boot files must use supported bootloader filenames: #{Pxegrub2::UNIVERSE_BOOT_FILE_NAMES.join(', ')}"
      end

      tftp_path(relative)
    end

    bootfile_suffix = case arch
                      when /i.86/ then 'ia32'
                      when /x86[_-]64/ then 'x64'
                      when /aarch64|aa64/ then 'aa64'
                      else arch.to_s.downcase
                      end
    grub = tftp_path("#{directory}/grub#{bootfile_suffix}.efi")
    shim = tftp_path("#{directory}/shim#{bootfile_suffix}.efi")
    links = { 'boot.efi' => grub, 'boot-sb.efi' => shim }
    missing_files = (boot_files.values + [grub, shim]).reject { |path| File.file?(path) }
    invalid_links = []
    links.each do |name, target|
      link = tftp_path("#{directory}/#{name}", reject_final_symlink: false)
      if File.symlink?(link)
        invalid_links << "#{link} -> #{target}" unless File.realpath(link) == target.to_s
      elsif File.exist?(link)
        invalid_links << "#{link} -> #{target}"
      else
        missing_files << link
      end
    rescue Errno::ENOENT
      invalid_links << "#{link} -> #{target}"
    end
    errors = []
    unless missing_files.empty?
      missing = if missing_files.one?
                  missing_files.first.to_s
                else
                  "#{grub.dirname}/{#{missing_files.map(&:basename).join(',')}}"
                end
      errors << "Missing files: #{missing}"
    end
    errors << "Invalid symlinks: #{invalid_links.join(', ')}" unless invalid_links.empty?
    unless errors.empty?
      raise BootFilesNotReady, "Bootloader universe boot files are missing or invalid: #{directory}. " \
        "#{errors.join('. ')}. Provide boot files for Operating System '#{os} #{release}'"
    end

    true
  end

  def self.prepare_universe_metadata(metadata, options)
    metadata = symbolize_keys(metadata)
    raise 'Cannot extract boot file, universe metadata must be a map' unless metadata.is_a?(Hash)

    os = universe_segment(required_option(metadata, :targetos))
    release = universe_segment(required_option(metadata, :release))
    arch = universe_segment(required_option(metadata, :arch))
    foreman_id = parse_foreman_id(required_option(metadata, :foreman_id))

    directory = Pathname.new(bootloader_universe_directory(os: os, release: release, arch: arch))
    destinations = [options[:archive], *options[:files].values, *options[:symlinks].keys, *options[:symlinks].values]
    unless destinations.all? { |path| path.dirname == directory }
      raise 'Bootloader universe extraction paths must belong to the selected directory'
    end

    { targetos: os, release: release, arch: arch, foreman_id: foreman_id, directory: directory }
  end

  def self.prepare_universe_download_options(foreman_id, destination)
    directory_parts = destination.dirname.relative_path_from(tftp_root).each_filename.to_a
    unless directory_parts.length == 5 && directory_parts[0, 2] == %w[bootloader-universe pxegrub2]
      raise 'Managed boot file destination must belong to a bootloader universe directory'
    end

    metadata = {
      targetos: directory_parts[2],
      release: directory_parts[3],
      arch: directory_parts[4],
      foreman_id: foreman_id,
    }
    options = { archive: destination, files: {}, symlinks: {} }
    options[:universe] = prepare_universe_metadata(metadata, options)
    options[:files] = { destination.basename.to_s => destination }
    options[:managed_files] = [destination]
    marker = Pathname.new("#{destination}.meta.json")
    marker_relative = marker.relative_path_from(tftp_root).to_s
    options[:managed_marker] = tftp_path(marker_relative)
    options
  end

  def self.universe_directories_to_create(options)
    directory = options[:universe][:directory].to_s
    boundary = tftp_path(File.join('bootloader-universe', 'pxegrub2')).to_s
    candidates = []
    current = directory
    while current.start_with?("#{boundary}/")
      candidates << current unless File.exist?(current)
      current = File.dirname(current)
    end
    raise 'Invalid bootloader universe operating system path' unless current == boundary

    candidates
  end

  def self.universe_manifest_missing_or_changed?(options)
    return false unless options[:universe]

    marker = options[:managed_marker]
    return true unless File.file?(marker)

    data = JSON.parse(File.read(marker))
    metadata = options[:universe]
    expected_universe = metadata.slice(:targetos, :release, :arch, :foreman_id).transform_keys(&:to_s)
    expected_files = options[:managed_files].map { |path| path.basename.to_s }.sort
    expected_symlinks = options[:symlinks].to_h do |link, target|
      [link.basename.to_s, target.basename.to_s]
    end
    data['universe'] != expected_universe || data['files'].map { |file| file['path'] }.sort != expected_files || data['symlinks'] != expected_symlinks
  rescue JSON::ParserError, NoMethodError, TypeError
    true
  end

  def self.write_universe_manifest(options)
    metadata = options[:universe]
    files = (options[:managed_files] || options[:files].values).map do |path|
      stat = File.lstat(path)
      raise "Extracted boot file is not regular: #{path}" unless stat.file?

      {
        path: path.basename.to_s,
        size: stat.size,
        mtime: stat.mtime.to_i,
      }
    end
    symlinks = options[:symlinks].to_h do |link, target|
      raise "Extracted boot alias is not a symlink: #{link}" unless File.symlink?(link) && File.readlink(link) == target.basename.to_s

      [link.basename.to_s, target.basename.to_s]
    end
    created_directories = metadata[:directories_to_create].select { |path| File.directory?(path) }.map do |path|
      Pathname.new(path).relative_path_from(tftp_root).to_s
    end
    data = {
      version: 1,
      universe: metadata.slice(:targetos, :release, :arch, :foreman_id).transform_keys(&:to_s),
      files: files,
      symlinks: symlinks,
      created_directories: created_directories,
    }
    marker = ensure_tftp_path(options[:managed_marker], reject_final_symlink: true)
    temporary = Tempfile.new([".#{marker.basename}.", '.tmp'], marker.dirname.to_s)
    begin
      temporary.write(JSON.generate(data))
      temporary.flush
      temporary.fsync
      temporary.close
      File.rename(temporary.path, marker.to_s)
    ensure
      temporary.close!
    end
  end

  # Resolve the existing prefix without creating the TFTP root. This gives
  # locks the same physical path that tftp_path will use if the root is later
  # created during a concurrent extraction.
  def self.tftp_root_for_lock
    root = configured_tftp_root.expand_path.cleanpath
    missing = []
    until File.exist?(root)
      missing.unshift(root.basename.to_s)
      root = root.dirname
    end

    resolved = Pathname.new(File.realpath(root))
    missing.each { |part| resolved = resolved.join(part) }
    resolved.cleanpath
  end
end
