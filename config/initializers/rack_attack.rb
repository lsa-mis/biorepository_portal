# Per-IP request limits, applied before a request reaches the app (no session,
# controller or database work for a throttled request).
#
# Why: in December 2026, bot traffic from Singapore and China rose from a few hundred
# requests to more than 160,000. Cloudflare (docs/cloudflare_setup.md) filters most of
# it at the edge; these limits also protect the app when traffic gets past Cloudflare
# or Cloudflare is not in front of the site.
#
# Who is limited: anonymous visitors only. Signed-in users and the health check are
# never throttled.
#
# Counters are kept in memory, not in solid_cache: solid_cache lives in Postgres, so
# every counted request would become a database write, which is the load we want to
# avoid. Each Puma worker keeps its own counters, so a client can make up to
# limit × WEB_CONCURRENCY requests before being throttled everywhere. That is accurate
# enough to stop scrapers. Counters reset when the app restarts.
#
# Tuning without a deploy (set in the app's environment and restart):
#   RACK_ATTACK_ENABLED=false             turn all of it off
#   RACK_ATTACK_SEARCH_LIMIT=30           search requests per IP per minute
#   RACK_ATTACK_REQUEST_LIMIT=300         all requests per IP per 5 minutes
#   RACK_ATTACK_AUTH_LIMIT=30             sign-in requests per IP per 5 minutes
class Rack::Attack
  module Limits
    SEARCH_PERIOD = 1.minute
    REQUEST_PERIOD = 5.minutes

    # Pages that run item searches: the most expensive pages for the database.
    SEARCH_PATHS = [
      %r{\A/items/?\z},                   # items#index
      %r{\A/items/(quick_)?search/?\z},   # items#search, items#quick_search
      %r{\A/collections/[^/]+/?\z},       # collections#show (lists the collection's items)
      %r{\A/collections/[^/]+/search/?\z},
      %r{\A/metrics(/|\z)}                # metrics#index, metrics#map_items
    ].freeze

    # The sign-in flow: the sign-in page, the start of SAML login and its callback.
    # The visitor is anonymous until the callback finishes, so these have their own
    # counter; otherwise a throttled visitor could not sign in to escape the limits.
    AUTH_PATHS = %r{\A/users/(sign_in|auth/saml|auth/saml/callback)(\.[^/.]+)?/?\z}

    # Never counted: health checks and static files.
    EXEMPT_PATHS = %r{\A/(up|assets/|favicon|robots\.txt|icon)}

    module_function

    def enabled?
      ENV.fetch("RACK_ATTACK_ENABLED", "true") != "false"
    end

    def search_limit = Integer(ENV.fetch("RACK_ATTACK_SEARCH_LIMIT", 30))
    def request_limit = Integer(ENV.fetch("RACK_ATTACK_REQUEST_LIMIT", 300))
    # One sign-in is about three requests (page, SAML start, callback).
    def auth_limit = Integer(ENV.fetch("RACK_ATTACK_AUTH_LIMIT", 30))

    def auth_path?(path)
      AUTH_PATHS.match?(path.squeeze("/"))
    end

    # The router accepts other spellings of the same route. Rack::Attack already passes
    # the path through the router's normalizer (repeated and trailing slashes); the
    # squeeze only keeps this method correct on its own. The format suffix
    # (/items/search.html, /metrics.json) is not normalized by anything else: without
    # removing it here, appending one would escape the search limit.
    def search_path?(path)
      normalized_path = path.squeeze("/").sub(%r{\.[^/.]+/?\z}, "")
      SEARCH_PATHS.any? { |pattern| pattern.match?(normalized_path) }
    end
  end

  Rack::Attack.enabled = Limits.enabled? && !Rails.env.test? # specs turn it on themselves
  Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new(size: 32.megabytes)

  # Devise keeps the signed-in user's id in the session cookie under this key.
  # Reading it decodes the cookie; it does not query the database.
  def self.signed_in?(req)
    session = req.env["rack.session"]
    session.respond_to?(:[]) && session["warden.user.user.key"].present?
  end

  # The client IP, from a validated proxy chain (Rack's request.ip): the socket peer,
  # unless that peer is a trusted proxy (local and private addresses, such as the web
  # server in front of Puma); only then X-Forwarded-For, read from the right, skipping
  # trusted proxies. cloudflare-rails extends this to trust one Cloudflare hop.
  #
  # Not Rails' request.remote_ip: it takes an address from X-Forwarded-For even when the
  # peer is not a proxy, so a client connecting directly could send a new address with
  # every request and get fresh counters.
  def self.client_ip(req)
    req.ip.to_s
  end

  ### Safelists (never blocked or throttled)

  safelist("exempt paths") { |req| Limits::EXEMPT_PATHS.match?(req.path) }
  safelist("signed-in users") { |req| signed_in?(req) }

  ### Blocklist

  # Browsers always send a User-Agent; requests without one are scripts.
  blocklist("no user agent") { |req| req.user_agent.to_s.strip.empty? }

  ### Throttles (per IP)

  throttle("search/ip", limit: ->(_req) { Limits.search_limit }, period: Limits::SEARCH_PERIOD) do |req|
    client_ip(req) if Limits.search_path?(req.path)
  end

  throttle("requests/ip", limit: ->(_req) { Limits.request_limit }, period: Limits::REQUEST_PERIOD) do |req|
    client_ip(req) unless Limits.auth_path?(req.path)
  end

  # Separate from requests/ip, so the "sign in" escape in the 429 message keeps working;
  # still limited, so bots can't hammer the sign-in endpoints instead.
  throttle("auth/ip", limit: ->(_req) { Limits.auth_limit }, period: Limits::REQUEST_PERIOD) do |req|
    client_ip(req) if Limits.auth_path?(req.path)
  end

  ### Responses

  # Pagination and filters load their results into a Turbo Frame. Turbo shows only the
  # frame with the requested id from a response ("Content missing" when there is none),
  # so the message is wrapped in that frame. The header comes from the client: escaped.
  self.throttled_responder = lambda do |request|
    match = request.env["rack.attack.match_data"] || {}
    retry_after = (match[:period] || 60).to_i
    wait = retry_after < 120 ? "a minute" : "#{retry_after / 60} minutes"
    sign_in = Rails.application.routes.url_helpers.new_user_session_path
    message = <<~HTML
      <div class="alert alert-warning" role="alert">
        <h2 class="h5">Too many requests</h2>
        <p class="mb-0">You have made too many requests in a short time. Please wait #{wait} and try again.
        <a href="#{sign_in}" data-turbo-frame="_top">Signed-in users</a> are not limited.</p>
      </div>
    HTML
    frame = request.get_header("HTTP_TURBO_FRAME").to_s
    message = %(<turbo-frame id="#{ERB::Util.html_escape(frame)}">#{message}</turbo-frame>) if frame.present?
    body = <<~HTML
      <!DOCTYPE html>
      <html lang="en"><head><meta charset="utf-8"><title>Too many requests</title></head>
      <body>#{message}</body></html>
    HTML
    [429, { "content-type" => "text/html; charset=utf-8", "retry-after" => retry_after.to_s }, [body]]
  end

  self.blocklisted_responder = lambda do |_request|
    [403, { "content-type" => "text/plain; charset=utf-8" }, ["Forbidden\n"]]
  end
end

# One log line per rejected request, to see who is limited and tune the numbers.
ActiveSupport::Notifications.subscribe(/\A(throttle|blocklist)\.rack_attack\z/) do |_name, _start, _finish, _id, payload|
  req = payload[:request]
  Rails.logger.warn(
    "[rack-attack] #{req.env['rack.attack.match_type']} #{req.env['rack.attack.matched']} " \
    "ip=#{Rack::Attack.client_ip(req)} path=#{req.path} ua=#{req.user_agent.to_s.truncate(120).inspect}"
  )
end
