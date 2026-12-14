require 'registration/registration_api'

# Pass both paths through to the same paths on Foreman.
# Generated registration commands keep using /register.
map '/register' do
  run Proxy::Registration::Api
end

map '/api/register' do
  run Proxy::Registration::Api
end
