require 'proxy/request'
require 'uri'

module Proxy::Registration
  class ProxyRequest < ::Proxy::HttpRequest::ForemanRequest
    def global_register(request)
      proxy_req = request_factory.create_get foreman_register_path,
                                             request_params(request),
                                             headers(request)

      send_request(proxy_req)
    end

    # we support two way of sending data - either a JSON or url encoded data
    def host_register(request)
      if request.content_type == 'application/x-www-form-urlencoded'
        # the request has a different content type, ForemanRequestFactory sets content type to json, unless
        # specified explicitly
        # also request.params contain the same data that is in request.body, just parsed to hash,
        # in case they are nested (e.g. host hash) we need this causes problem during CGI escaping
        # therefore we only add url, everything else should be in body in this type of request
        proxy_req = request_factory.create_post foreman_register_path,
                                                request.body.read,
                                                headers(request).merge("Content-Type" => request.content_type),
                                                { url: registration_callback_base_url(request) }
      else
        # the application/json request body contains the data - JSON as a string, query contains only the URL
        proxy_req = request_factory.create_post foreman_register_path,
                                                request.body.read,
                                                headers(request),
                                                request_params(request)
      end

      send_request(proxy_req)
    end

    private

    def request_params(request)
      params = request.params
      params[:url] = registration_callback_base_url(request)
      params
    end

    def foreman_register_path
      '/register'
    end

    def registration_callback_base_url(request)
      Proxy::Registration::Plugin.settings.registration_url ||
        callback_base_url_from_request(request)
    end

    # Strip this class's registration endpoint from the proxy URL.
    # Parse the URI first so query strings stay out of the callback base.
    def callback_base_url_from_request(request)
      request_uri = request.env['REQUEST_URI']
      return unless request_uri

      uri = URI.parse(request_uri)
      path = uri.path.to_s.delete_suffix('/')
      return unless path.end_with?(foreman_register_path)

      uri.path = path.delete_suffix(foreman_register_path)
      uri.query = nil
      uri.fragment = nil
      uri.to_s.delete_suffix('/')
    end

    def headers(request)
      Hash[request.env.select { |k, v| k =~ /^HTTP_/ && k !~ /^HTTP_(VERSION|HOST)$/ }.map { |k, v| [k[5..], v] }]
    rescue Exception => e
      logger.warn "Unable to extract request headers: #{e}"
      {}
    end
  end

  # Used by /api/register. Generated host commands stay on /register.
  class VersionedProxyRequest < ProxyRequest
    private

    def foreman_register_path
      '/api/register'
    end
  end
end
