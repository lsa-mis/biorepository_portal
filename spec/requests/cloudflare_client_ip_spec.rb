require "rails_helper"

# Behind Cloudflare, the request reaches Puma via Cloudflare -> Caddy (localhost).
# The cloudflare-rails gem should then report the visitor's IP from CF-Connecting-IP,
# but only when the hop in front of our proxy really is a Cloudflare address.
RSpec.describe "Client IP behind Cloudflare" do
  let(:cloudflare_ip) { "173.245.48.1" } # inside Cloudflare's 173.245.48.0/20 range
  let(:visitor_ip)    { "203.0.113.7" }

  def ip_for(headers)
    env = Rack::MockRequest.env_for("/", { "REMOTE_ADDR" => "127.0.0.1" }.merge(headers))
    request = ActionDispatch::Request.new(env)
    ActionDispatch::RemoteIp.new(->(_) {}, false, Rails.application.config.action_dispatch.trusted_proxies).call(env)
    [request.remote_ip, request.ip]
  end

  it "uses CF-Connecting-IP when the request came through Cloudflare" do
    expect(ip_for("HTTP_X_FORWARDED_FOR" => cloudflare_ip, "HTTP_CF_CONNECTING_IP" => visitor_ip))
      .to eq([visitor_ip, visitor_ip])
  end

  it "ignores a spoofed CF-Connecting-IP from a client that bypassed Cloudflare" do
    expect(ip_for("HTTP_X_FORWARDED_FOR" => "198.51.100.9", "HTTP_CF_CONNECTING_IP" => visitor_ip))
      .to eq(["198.51.100.9", "198.51.100.9"])
  end
end
