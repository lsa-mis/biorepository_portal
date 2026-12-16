require "rails_helper"

# Per-IP limits from config/initializers/rack_attack.rb. Rack::Attack is off in the test
# environment, so other request specs are never throttled; these examples turn it on
# with small limits and fresh counters.
RSpec.describe "Rack::Attack request limits", type: :request do
  let(:browser) { { "User-Agent" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 Safari/605.1.15" } }
  let(:search_limit) { 3 }
  let(:request_limit) { 6 }

  before do
    Rack::Attack.enabled = true
    Rack::Attack.reset!
    allow(Rack::Attack::Limits).to receive(:search_limit).and_return(search_limit)
    allow(Rack::Attack::Limits).to receive(:request_limit).and_return(request_limit)
  end

  after do
    Rack::Attack.reset!
    Rack::Attack.enabled = false
  end

  def search(ip: "203.0.113.10", headers: browser)
    get search_items_path, headers: headers, env: { "REMOTE_ADDR" => ip }
  end

  it "answers 429 once an IP exceeds the search limit" do
    search_limit.times do
      search
      expect(response).not_to have_http_status(:too_many_requests)
    end

    search
    expect(response).to have_http_status(:too_many_requests)
    expect(response.headers["retry-after"]).to eq("60")
    expect(response.body).to include("Too many requests")
  end

  it "shows the message inside the Turbo Frame that asked for the results" do
    search_limit.times { search }
    search(headers: browser.merge("Turbo-Frame" => "items_result_list"))

    expect(response).to have_http_status(:too_many_requests)
    frame = Nokogiri::HTML(response.body).at_css("turbo-frame#items_result_list")
    expect(frame).to be_present
    expect(frame.text).to include("Too many requests", "Please wait a minute")
    expect(frame.at_css("a[data-turbo-frame='_top']")["href"]).to eq(new_user_session_path)
  end

  it "escapes the frame id it echoes" do
    search_limit.times { search }
    search(headers: browser.merge("Turbo-Frame" => %("><script>alert(1)</script>)))

    expect(response.body).not_to include("<script>")
    expect(response.body).to include("&quot;&gt;&lt;script&gt;")
  end

  it "says how long to wait for the overall limit" do
    request_limit.times { get faqs_path, headers: browser, env: { "REMOTE_ADDR" => "203.0.113.10" } }
    get faqs_path, headers: browser, env: { "REMOTE_ADDR" => "203.0.113.10" }

    expect(response).to have_http_status(:too_many_requests)
    expect(response.body).to include("Please wait 5 minutes")
    expect(response.body).not_to include("<turbo-frame")
  end

  it "applies the search limit to every search page" do
    collection = FactoryBot.create(:collection)
    paths = [items_path, quick_search_items_path, collection_path(collection), metrics_path]

    paths.each { |path| get path, headers: browser, env: { "REMOTE_ADDR" => "203.0.113.10" } }

    expect(response).to have_http_status(:too_many_requests) # 4 search requests, limit 3
  end

  it "applies the search limit when a format suffix is appended" do
    collection = FactoryBot.create(:collection)
    paths = ["/items/search.html", "/collections/#{collection.id}/search.html", "/metrics.html", "/collections/#{collection.id}.json"]

    paths.each { |path| get path, headers: browser, env: { "REMOTE_ADDR" => "203.0.113.10" } }

    expect(response).to have_http_status(:too_many_requests) # 4 search requests, limit 3
  end

  it "applies the search limit when slashes are repeated" do
    collection = FactoryBot.create(:collection)
    paths = ["//items//search", "//metrics", "/collections//#{collection.id}", "//collections/#{collection.id}/search.html"]

    # The test client (get) cleans up the URL. Puma passes the path on as sent, so the
    # app is called directly with the raw path. Rack::Attack normalizes it before the
    # throttles run; this guards that behaviour.
    statuses = paths.map do |path|
      env = Rack::MockRequest.env_for("/", "REMOTE_ADDR" => "203.0.113.10", "HTTP_USER_AGENT" => browser["User-Agent"])
      env["PATH_INFO"] = path
      Rails.application.call(env).first
    end

    expect(statuses).to eq([200, 200, 200, 429]) # 4 search requests, limit 3
  end

  it "recognizes search paths with repeated slashes" do
    expect(Rack::Attack::Limits.search_path?("//items//search")).to be(true)
    expect(Rack::Attack::Limits.search_path?("/collections//1//search.json")).to be(true)
    expect(Rack::Attack::Limits.search_path?("//faqs")).to be(false)
  end

  it "recognizes search paths with and without a format suffix" do
    expect(Rack::Attack::Limits.search_path?("/items/search.html")).to be(true)
    expect(Rack::Attack::Limits.search_path?("/items/quick_search.json/")).to be(true)
    expect(Rack::Attack::Limits.search_path?("/collections/1.html")).to be(true)
    expect(Rack::Attack::Limits.search_path?("/metrics/map.json")).to be(true)
    expect(Rack::Attack::Limits.search_path?("/faqs.html")).to be(false)
    expect(Rack::Attack::Limits.search_path?("/items/42")).to be(false)
  end

  it "ignores X-Forwarded-For from a client that connects directly" do
    (search_limit + 1).times do |n|
      search(ip: "203.0.113.10", headers: browser.merge("X-Forwarded-For" => "198.51.100.#{n + 1}"))
    end

    expect(response).to have_http_status(:too_many_requests)
  end

  it "uses X-Forwarded-For from the web server in front of Puma" do
    (search_limit + 1).times do |n|
      search(ip: "127.0.0.1", headers: browser.merge("X-Forwarded-For" => "198.51.100.#{n + 1}"))
    end
    expect(response).not_to have_http_status(:too_many_requests) # four visitors

    (search_limit + 1).times { search(ip: "127.0.0.1", headers: browser.merge("X-Forwarded-For" => "198.51.100.200")) }
    expect(response).to have_http_status(:too_many_requests)
  end

  it "skips forged addresses to the left of the proxy that added the visitor" do
    (search_limit + 1).times do |n|
      search(ip: "127.0.0.1", headers: browser.merge("X-Forwarded-For" => "198.51.100.#{n + 1}, 203.0.113.50"))
    end

    expect(response).to have_http_status(:too_many_requests) # all from 203.0.113.50
  end

  it "counts each IP separately" do
    (search_limit + 1).times { search(ip: "203.0.113.10") }
    expect(response).to have_http_status(:too_many_requests)

    search(ip: "203.0.113.20")
    expect(response).not_to have_http_status(:too_many_requests)
  end

  it "limits all requests per IP, not only searches" do
    request_limit.times do
      get faqs_path, headers: browser, env: { "REMOTE_ADDR" => "203.0.113.10" }
      expect(response).to have_http_status(:ok)
    end

    get faqs_path, headers: browser, env: { "REMOTE_ADDR" => "203.0.113.10" }
    expect(response).to have_http_status(:too_many_requests)
  end

  describe "signing in" do
    let(:ip) { { "REMOTE_ADDR" => "203.0.113.10" } }
    let(:user) { FactoryBot.create(:user) }

    before { allow(LdapLookup).to receive(:is_member_of_group?).and_return(false) }

    def use_up_the_overall_limit
      (request_limit + 1).times { get faqs_path, headers: browser, env: ip }
      expect(response).to have_http_status(:too_many_requests)
    end

    # The SAML callback the way the browser sends it after U-M login (mock_login sends no User-Agent).
    def finish_saml_login
      OmniAuth.config.test_mode = true
      OmniAuth.config.mock_auth[:saml] = OmniAuth::AuthHash.new(provider: "saml", uid: "123456",
                                                                info: { email: user.email, name: user.display_name })
      post user_saml_omniauth_callback_path, headers: browser, env: ip
    end

    it "still works after the overall limit, and then the visitor is not limited" do
      use_up_the_overall_limit

      get new_user_session_path, headers: browser, env: ip
      expect(response).to have_http_status(:ok)

      finish_saml_login
      expect(response).to have_http_status(:redirect)

      get faqs_path, headers: browser, env: ip
      expect(response).to have_http_status(:ok)
    end

    it "has its own limit" do
      allow(Rack::Attack::Limits).to receive(:auth_limit).and_return(2)

      2.times do
        get new_user_session_path, headers: browser, env: ip
        expect(response).to have_http_status(:ok)
      end
      get new_user_session_path, headers: browser, env: ip
      expect(response).to have_http_status(:too_many_requests)
    end

    it "does not count towards the overall limit" do
      allow(Rack::Attack::Limits).to receive(:auth_limit).and_return(request_limit * 2)

      request_limit.times { get new_user_session_path, headers: browser, env: ip }
      get faqs_path, headers: browser, env: ip

      expect(response).to have_http_status(:ok)
    end

    it "recognizes the sign-in paths only" do
      %w[/users/sign_in /users/sign_in.html /users/auth/saml /users/auth/saml/callback //users/sign_in/].each do |path|
        expect(Rack::Attack::Limits.auth_path?(path)).to be(true), path
      end
      %w[/users/sign_up /users/5/edit /users/auth/saml/spslo /items/search].each do |path|
        expect(Rack::Attack::Limits.auth_path?(path)).to be(false), path
      end
    end
  end

  it "never limits signed-in users" do
    allow(LdapLookup).to receive(:is_member_of_group?).and_return(false)
    # mock_login's callback request sends no User-Agent, so sign in with limits paused.
    Rack::Attack.enabled = false
    mock_login(FactoryBot.create(:user))
    Rack::Attack.enabled = true

    (request_limit + 2).times do
      get search_items_path, headers: browser
      expect(response).not_to have_http_status(:too_many_requests)
    end
  end

  it "blocks requests without a User-Agent" do
    search(headers: {})

    expect(response).to have_http_status(:forbidden)
  end

  it "never limits or blocks the health check" do
    (request_limit + 2).times do
      get rails_health_check_path, env: { "REMOTE_ADDR" => "203.0.113.10" } # no User-Agent
      expect(response).to have_http_status(:ok)
    end
  end
end
