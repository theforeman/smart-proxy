require 'registration/registration_api'

# Preferred path aligned with Foreman's /api/register.
map '/api/register' do
  run Proxy::Registration::Api
end

# Legacy path kept for compatibility while hosts/scripts migrate.
map '/register' do
  run Proxy::Registration::Api
end
