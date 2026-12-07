require 'registration/registration_api'

# Host-facing registration path. Foreman generates proxy URLs with /register.
map '/register' do
  run Proxy::Registration::Api
end

# Optional alias kept for callers that already hit /api/register on the proxy.
map '/api/register' do
  run Proxy::Registration::Api
end
