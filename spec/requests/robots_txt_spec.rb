require "rails_helper"

RSpec.describe "robots.txt", type: :request do
  def rules
    get "/robots.txt"
    response.body.lines.map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
  end

  it "is served as plain text" do
    get "/robots.txt"

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/plain")
  end

  it "keeps crawlers out of search results, filtered listings and carts" do
    expect(rules).to include(
      "Disallow: /items/search", "Disallow: /items/quick_search", "Disallow: /collections/*/search",
      "Disallow: /*?q[", "Disallow: /*?q1[", "Disallow: /*?*page=", "Disallow: /export_to_csv", "Disallow: /checkout"
    )
  end

  it "lets crawlers index collections and items" do
    expect(rules).not_to include("Disallow: /collections", "Disallow: /items", "Disallow: /items/")
  end

  it "shuts out Bytespider completely" do
    bytespider_group = rules.drop_while { |line| line != "User-agent: Bytespider" }
                            .take_while { |line| line != "User-agent: *" }

    expect(bytespider_group).to include("Disallow: /")
  end

  it "is never rate limited" do
    Rack::Attack.enabled = true
    Rack::Attack.reset!
    allow(Rack::Attack::Limits).to receive(:request_limit).and_return(1)

    3.times do
      get "/robots.txt", headers: { "User-Agent" => "Bytespider" }
      expect(response).to have_http_status(:ok)
    end
  ensure
    Rack::Attack.reset!
    Rack::Attack.enabled = false
  end
end
