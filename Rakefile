require 'rake'
require 'rake/testtask'
require 'fileutils'
require 'tmpdir'
require 'English'
require File.join(__dir__, 'extra/migrate_settings')

load 'tasks/jenkins.rake'
load 'tasks/pkg.rake'
load 'tasks/rubocop.rake'

desc 'Default: run unit tests.'
task :default => :test

desc 'Test the Foreman Proxy plugin.'
Rake::TestTask.new(:test) do |t|
  t.libs << '.'
  t.libs << 'lib'
  t.libs << 'test'
  t.test_files = FileList['test/**/*_test.rb']
  t.options = '--verbose'
  t.ruby_opts = ["-W1"]
end

desc 'Run Kea integration tests in the Kea test container.'
Rake::TestTask.new('test:kea_integration:run') do |t|
  t.libs << '.'
  t.libs << 'lib'
  t.libs << 'test'
  t.libs << 'modules'
  t.test_files = FileList['test/dhcp_kea/kea_live_integration.rb']
  t.options = '--verbose'
  t.ruby_opts = ['-W1']
end

desc 'Run Redfish BMC API integration tests against Sushy Tools.'
Rake::TestTask.new('test:redfish_integration:run') do |t|
  t.libs << '.'
  t.libs << 'lib'
  t.libs << 'test'
  t.libs << 'modules'
  t.test_files = FileList['test/bmc/redfish_live_integration.rb']
  t.options = '--verbose'
  t.ruby_opts = ['-W1']
end

def run_integration_with_container(service, container, test_task)
  start_script = File.join(__dir__, 'test', 'integration', service, 'start.sh')
  stop_script = File.join(__dir__, 'test', 'integration', service, 'stop.sh')
  started = false

  begin
    sh start_script
    started = true
    Rake::Task[test_task].invoke
  rescue StandardError
    begin
      sh 'podman', 'logs', container
    rescue StandardError
      # The start script may already have removed a container that failed to start.
    end
    raise
  ensure
    if started
      original_error = $ERROR_INFO
      begin
        sh stop_script
      rescue StandardError => e
        raise unless original_error

        warn "Could not stop #{container}: #{e.message}"
      end
    end
  end
end

desc 'Start Kea, run its integration tests, and stop the test container.'
task 'test:kea_integration' do
  container = ENV.fetch('KEA_TEST_CONTAINER', 'smart-proxy-kea-test')
  run_integration_with_container('kea', container, 'test:kea_integration:run')
end

# Runs share the default config directory, container name, and host port; do not run concurrently.
desc 'Start Sushy Tools, run Redfish BMC integration tests, and stop it.'
task 'test:redfish_integration' do
  container = ENV.fetch('REDFISH_SUSHY_TEST_CONTAINER', 'smart-proxy-redfish-sushy-test')
  run_integration_with_container('redfish', container, 'test:redfish_integration:run')
end

begin
  require 'rdoc/task'
rescue LoadError
  # No rdoc
else
  desc 'Generate documentation for the Foreman Proxy plugin.'
  Rake::RDocTask.new(:rdoc) do |rdoc|
    rdoc.rdoc_dir = 'rdoc'
    rdoc.title    = 'Proxy'
    rdoc.options << '--line-numbers' << '--inline-source'
    rdoc.rdoc_files.include('README.md')
    rdoc.rdoc_files.include('lib/**/*.rb')
  end
end

desc 'Migrate configuration settings.'
task :migrate_settings do
  app_dir = __dir__
  config_src_path = File.join(app_dir, "config", "settings.yml")
  modules_config_src_path = File.join(app_dir, "config", "settings.d")
  migrations_dir_path = File.join(app_dir, "extra", "migrations")
  migrations_state_file_path = File.join(app_dir, "config", "migration_state")
  FileUtils.touch(migrations_state_file_path)

  Dir.mktmpdir do |working_dir|
    ::Proxy::Migrator.new(
      working_dir, migrations_dir_path, config_src_path, modules_config_src_path,
      ::Proxy::Migrations.new(migrations_state_file_path).load_past_migrations!).migrate

    FileUtils.mv(File.join(app_dir, "config"), File.join(app_dir, "config_#{Time.now.strftime('%Y%m%d%H%M%S')}"))
    FileUtils.mv(File.join(working_dir, "result"), File.join(app_dir, "config"))
  end
end
