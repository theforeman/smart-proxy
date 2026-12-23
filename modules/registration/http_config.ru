require 'registration/registration_api'

map '/register' do
  run Proxy::Registration::Api
end

map '/api/register' do
  run Proxy::Registration::VersionedApi
end
