# Heuristics for telling scripted traffic apart from people using the site.
#
# User-agent matching only catches honest crawlers. The scrapers behind the
# December 2026 traffic spike sent browser-like user agents. They don't keep
# cookies, though, so they never return the session cookie that every HTML page
# sets (through csrf_meta_tags). A request without that cookie is treated as a
# bot unless the visitor is signed in.
module BotDetection
  extend ActiveSupport::Concern

  BOT_USER_AGENT = /bot|crawl|spider|slurp|scrapy|python|curl|wget|httpclient|okhttp|go-http|java\/|headless|phantomjs|libwww|axios|node-fetch/i

  private

  def likely_bot_request?
    return false if user_signed_in?

    user_agent = request.user_agent.to_s
    return true if user_agent.blank? || user_agent.match?(BOT_USER_AGENT)

    !returning_visitor?
  end

  def returning_visitor?
    request.cookies.key?(Rails.application.config.session_options[:key])
  end
end
